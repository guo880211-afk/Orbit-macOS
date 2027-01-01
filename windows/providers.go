package main

import (
	"bytes"
	"encoding/json"
	"io"
	"math"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"time"
)

const (
	buildName = "Grok Build"
	botName   = "Grok Bot"
	buddyName = "WorkBuddy"
	agyName   = "Antigravity"
)

type meter struct {
	Model, Period, Value string
	Reset                time.Time
}

func percent(v float64) string { return strconv.FormatFloat(math.Round(v*10)/10, 'f', -1, 64) + "%" }
func fresh(items []meter, now time.Time) (out []meter) {
	for _, m := range items {
		if m.Reset.IsZero() || m.Reset.After(now) {
			out = append(out, m)
		}
	}
	return
}
func agyUsage(data []byte, now time.Time) (out []meter) {
	var res struct {
		Status  string
		Command struct {
			Name string
			Data struct {
				Groups []struct {
					Name    string
					Buckets []struct {
						Window   string
						Fraction json.RawMessage `json:"remaining_fraction"`
						Reset    string          `json:"reset_time"`
					}
				}
			}
		}
	}
	if json.Unmarshal(data, &res) != nil || res.Status != "SUCCESS" || res.Command.Name != "usage" {
		return
	}
	for _, pair := range [][2]string{{"Gemini Models", "Gemini"}, {"Claude and GPT models", "Claude/GPT"}} {
		for _, grp := range res.Command.Data.Groups {
			if grp.Name != pair[0] {
				continue
			}
			for _, period := range [][2]string{{"weekly", "周"}, {"5h", "5h"}} {
				for _, b := range grp.Buckets {
					if b.Window != period[0] {
						continue
					}
					m := meter{Model: pair[1], Period: period[1]}
					if b.Reset != "" {
						stamp, err := time.Parse(time.RFC3339Nano, b.Reset)
						if err != nil || !stamp.After(now) {
							continue
						}
						m.Reset = stamp
					}
					var f *float64
					if json.Unmarshal(b.Fraction, &f) == nil && f != nil && *f >= 0 && *f <= 1 {
						m.Value = percent(*f * 100)
					}
					if m.Value != "" || !m.Reset.IsZero() {
						out = append(out, m)
					}
					break
				}
			}
			break
		}
	}
	return
}
func grokUsage(data []byte, now time.Time) []meter {
	var r struct {
		Status, Period, ResetsAt string
		UsedPercent              *float64
	}
	if json.Unmarshal(data, &r) != nil || r.Status != "ok" || r.Period != "weekly" || r.UsedPercent == nil || *r.UsedPercent < 0 || *r.UsedPercent > 100 {
		return nil
	}
	t, err := time.Parse(time.RFC3339Nano, r.ResetsAt)
	if err != nil || !t.After(now) {
		return nil
	}
	return []meter{{"共享", "周", percent(100 - *r.UsedPercent), t}}
}
func cloudJobs(data []byte) (build, bot int, valid bool) {
	seen := map[string]bool{}
	for line := range bytes.Lines(data) {
		if len(bytes.TrimSpace(line)) == 0 {
			continue
		}
		var j struct {
			BcID, Status, Source string
			IsKilled, IsArchived *bool
		}
		if json.Unmarshal(line, &j) != nil || j.BcID == "" || len(j.BcID) >= 256 || j.Status == "" || j.Source == "" || j.IsKilled == nil || j.IsArchived == nil {
			return 0, 0, false
		}
		if !strings.EqualFold(j.Status, "RUNNING") || *j.IsKilled || *j.IsArchived || seen[j.BcID] {
			continue
		}
		switch strings.ToUpper(j.Source) {
		case "GROK_BOT", "MAIN_BOT":
			bot++
		case "GLASS", "EDITOR", "CLI", "WEBSITE", "IOS_APP", "ANDROID_APP":
			build++
		default:
			continue
		}
		seen[j.BcID] = true
	}
	return build, bot, true
}

type processes map[uint32]time.Time

func heartbeat(data []byte, bot bool, pids processes, now time.Time) int {
	var h struct {
		PID                        uint32
		WallMs, ServingAt          float64
		Stopping                   *bool
		ActiveTurns, InflightCount int
	}
	if json.Unmarshal(data, &h) != nil || pids[h.PID].IsZero() {
		return 0
	}
	ts, n, age := h.WallMs, h.ActiveTurns, 15*time.Second
	if bot {
		ts, n, age = h.ServingAt, min(1, h.InflightCount), 30*time.Second
	} else if h.Stopping == nil || *h.Stopping {
		return 0
	}
	at := time.UnixMilli(int64(ts))
	if at.Before(pids[h.PID]) || at.After(now) || now.Sub(at) > age || n < 1 || n > 128 {
		return 0
	}
	return n
}
func localGrok(home string, bot bool, pids processes, now time.Time) int {
	if len(pids) == 0 {
		return 0
	}
	file := ".grok/agent-host-daemon/lifecycle/heartbeat.json"
	age := 15 * time.Second
	if bot {
		file = ".grokbot/local-exec-daemon.json"
		age = 30 * time.Second
	}
	root, err := os.OpenRoot(home)
	if err != nil {
		return 0
	}
	defer root.Close()
	info, err := root.Lstat(file)
	if err != nil || !info.Mode().IsRegular() || info.Size() > 65536 || now.Sub(info.ModTime()) > age {
		return 0
	}
	f, err := root.Open(file)
	if err != nil {
		return 0
	}
	defer f.Close()
	b, err := io.ReadAll(io.LimitReader(f, 65537))
	if err != nil || len(b) > 65536 {
		return 0
	}
	return heartbeat(b, bot, pids, now)
}
func projectActive(data []byte, start, now time.Time) bool {
	lines := bytes.Split(bytes.TrimSpace(data), []byte{'\n'})
	for i := len(lines) - 1; i >= 0; i-- {
		var r struct {
			Type, Role, Status  string
			Timestamp           time.Time
			IsSidechain, IsMeta bool
			Message             struct {
				Stop string `json:"stop_reason"`
			}
		}
		if json.Unmarshal(lines[i], &r) != nil {
			return false
		}
		switch r.Type {
		case "file-history-snapshot", "summary", "last-prompt", "queue-operation", "token_count":
			continue
		}
		if r.IsSidechain || r.IsMeta || r.Message.Stop != "" || r.Timestamp.Before(start) || r.Timestamp.After(now) || now.Sub(r.Timestamp) > time.Minute {
			return false
		}
		switch r.Status {
		case "running", "streaming", "in_progress":
			return true
		case "":
			return r.Type == "progress"
		}
		return false
	}
	return false
}
func projects(home string, folders []string, start, now time.Time) int {
	seen := map[string]bool{}
	root, err := os.OpenRoot(home)
	if err != nil {
		return 0
	}
	defer root.Close()
	list := func(dir string, limit int) []os.DirEntry {
		f, e := root.Open(dir)
		if e != nil {
			return nil
		}
		defer f.Close()
		files, _ := f.ReadDir(limit)
		return files
	}
	for _, folder := range folders {
		base := filepath.Join(folder, "projects")
		var candidates []entry
		for _, d := range list(base, 64) {
			if !d.IsDir() || strings.HasPrefix(d.Name(), ".") {
				continue
			}
			dir := filepath.Join(base, d.Name())
			for _, f := range list(dir, 256) {
				n := f.Name()
				if !strings.HasSuffix(n, ".jsonl") || strings.HasPrefix(n, ".") || strings.HasPrefix(n, "agent-") {
					continue
				}
				path := filepath.Join(dir, n)
				if info, e := root.Lstat(path); e == nil && info.Mode().IsRegular() && now.Sub(info.ModTime()) <= time.Minute {
					candidates = append(candidates, entry{path, info})
				}
			}
		}
		sort.Slice(candidates, func(i, j int) bool { return candidates[i].info.ModTime().After(candidates[j].info.ModTime()) })
		for _, v := range candidates[:min(8, len(candidates))] {
			f, e := root.Open(v.name)
			if e != nil {
				continue
			}
			offset := max(0, v.info.Size()-65536)
			b, e := io.ReadAll(io.NewSectionReader(f, offset, 65536))
			f.Close()
			if offset > 0 {
				_, b, _ = bytes.Cut(b, []byte{'\n'})
			}
			if e == nil && projectActive(b, start, now) {
				seen[filepath.Base(v.name)] = true
			}
		}
	}
	return len(seen)
}
