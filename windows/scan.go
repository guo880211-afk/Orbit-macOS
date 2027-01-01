package main

import (
	"bytes"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

type hosts struct{ codex, desktop, cli time.Time }
type row struct {
	Meters    []meter
	Uncertain bool
	Hint      string
	IconPath  string
	Name      string
	Count     int
	Week      quota
	Context   string
	Latest    time.Time
}
type record struct {
	size     int64
	modified time.Time
	value    sample
}
type cache map[string]record
type entry struct {
	name string
	info os.FileInfo
}

func entries(root *os.Root, ag bool, now time.Time) []entry {
	var files []entry
	add := func(path string) {
		if i, err := root.Lstat(path); err == nil && i.Mode().IsRegular() {
			files = append(files, entry{path, i})
		}
	}
	list := func(dir string) []os.DirEntry {
		f, err := root.Open(dir)
		if err != nil {
			return nil
		}
		defer f.Close()
		items, _ := f.ReadDir(-1)
		return items
	}
	if ag {
		for _, d := range list(".") {
			if d.IsDir() {
				add(filepath.Join(d.Name(), ".system_generated", "logs", "transcript.jsonl"))
			}
		}
	} else {
		for i := -1; i < 8; i++ {
			dir := now.AddDate(0, 0, -i).Format("2006/01/02")
			for _, d := range list(dir) {
				if strings.HasSuffix(d.Name(), ".jsonl") {
					add(filepath.Join(dir, d.Name()))
				}
			}
		}
	}
	sort.Slice(files, func(i, j int) bool { return files[i].info.ModTime().After(files[j].info.ModTime()) })
	return files[:min(32, len(files))]
}

// Keep metadata even when the beginning of the current turn no longer
// fits in the tail. Never use an unpaired activity update as a start.
func readLog(f *os.File, size int64, ag bool) []byte {
	const tail = 512 << 10
	if size <= tail {
		b, _ := io.ReadAll(io.LimitReader(f, tail))
		return b
	}
	var data []byte
	if !ag {
		head, _ := io.ReadAll(io.LimitReader(f, 256<<10))
		if i := bytes.IndexByte(head, '\n'); i >= 0 {
			data = head[:i+1]
		}
	}
	end, _ := io.ReadAll(io.NewSectionReader(f, size-tail, tail))
	if i := bytes.IndexByte(end, '\n'); i >= 0 {
		data = append(data, end[i+1:]...)
	}
	return data
}

func (c *cache) read(sessions, gemini string, h hosts, now time.Time) []row {
	next := make(cache)
	var rows []row
	scan := func(dir string, ag bool, started time.Time, r *row) {
		if dir == "" || strings.HasPrefix(dir, `\\`) {
			return
		}
		root, err := os.OpenRoot(dir)
		if err != nil {
			return
		}
		defer root.Close()
		for _, f := range entries(root, ag, now) {
			key := filepath.Join(dir, f.name)
			v, found := (*c)[key]
			if !found || v.size != f.info.Size() || !v.modified.Equal(f.info.ModTime()) {
				handle, err := root.Open(f.name)
				if err != nil {
					continue
				}
				b := readLog(handle, f.info.Size(), ag)
				handle.Close()
				v = record{size: f.info.Size(), modified: f.info.ModTime()}
				if ag {
					v.value = antigravity(b, v.modified)
				} else {
					v.value = codex(b, now)
				}
			}
			next[key] = v
			s := v.value
			if s.Week.At.After(r.Week.At) {
				r.Week = s.Week
			}
			if s.active(now, !s.Last.Before(started)) {
				r.Count++
				if s.Last.After(r.Latest) {
					r.Latest = s.Last
					r.Context = s.Context
				}
			}
		}
	}
	if !h.codex.IsZero() {
		r := row{Name: "Codex"}
		scan(sessions, false, h.codex, &r)
		rows = append(rows, r)
	}
	if !h.desktop.IsZero() || !h.cli.IsZero() {
		r := row{Name: "Antigravity"}
		if gemini != "" {
			if !h.desktop.IsZero() {
				scan(filepath.Join(gemini, "antigravity", "brain"), true, h.desktop, &r)
			}
			if !h.cli.IsZero() {
				scan(filepath.Join(gemini, "antigravity-cli", "brain"), true, h.cli, &r)
			}
		}
		rows = append(rows, r)
	}
	*c = next
	return rows
}
