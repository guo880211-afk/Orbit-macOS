package main

import (
	"bytes"
	"context"
	_ "embed"
	"encoding/json"
	"fmt"
	"io"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
	"syscall"
	"time"
	"unsafe"
)

//go:embed sidebar.ps1
var sidebarScript string

type bounded struct{ bytes.Buffer }

func (b *bounded) Write(p []byte) (int, error) {
	if len(p) > 2<<20-b.Len() {
		return 0, io.ErrShortBuffer
	}
	return b.Buffer.Write(p)
}
func run(ctx context.Context, path string, input []byte, args ...string) ([]byte, bool) {
	cmd := exec.CommandContext(ctx, path, args...)
	cmd.Dir = filepath.Dir(path)
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true}
	cmd.WaitDelay = time.Second
	if input != nil {
		cmd.Stdin = bytes.NewReader(input)
	}
	var out bounded
	cmd.Stdout = &out
	if cmd.Run() != nil || ctx.Err() != nil {
		return nil, false
	}
	return out.Bytes(), true
}
func powerShell() string {
	buf := make([]uint16, 512)
	n, _, _ := kernel.NewProc("GetSystemDirectoryW").Call(uintptr(unsafe.Pointer(&buf[0])), uintptr(len(buf)))
	if n == 0 || n >= uintptr(len(buf)) {
		return ""
	}
	return filepath.Join(syscall.UTF16ToString(buf), "WindowsPowerShell", "v1.0", "powershell.exe")
}
func readPanel(ctx context.Context, name string, c client) observation {
	var ids []uint32
	for pid := range c.pids {
		ids = append(ids, pid)
	}
	sort.Slice(ids, func(i, j int) bool { return c.pids[ids[i]].Before(c.pids[ids[j]]) })
	input, _ := json.Marshal(struct {
		Name, Path string
		PIDs       []uint32
	}{name, c.path, ids[:min(24, len(ids))]})
	data, ok := run(ctx, powerShell(), append(input, '\n'), "-NoProfile", "-NonInteractive", "-Command", sidebarScript)
	if !ok {
		return observation{}
	}
	return parseSidebar(bytes.TrimPrefix(data, []byte{0xef, 0xbb, 0xbf}), time.Now())
}

type result struct {
	observation
	Build, Bot int
	Hint       string
}

func probe(ctx context.Context, key string, g grant) result {
	tool := "grok"
	if key == "agy" {
		tool = "agy"
	}
	f, hash := fingerprint(g.Path, tool)
	if f == nil {
		return result{Hint: "工具不可用，请重新接入"}
	}
	defer f.Close()
	if g.Hash != hash {
		return result{Hint: "工具已更新，请断开后重新接入"}
	}
	fail := result{Hint: "查询失败，请检查 CLI 版本与登录"}
	if key == "cloud" {
		b, ok := run(ctx, g.Path, nil, "cloud", "list", "--status", "running", "--format", "json", "--limit", "64")
		if !ok {
			return fail
		}
		build, bot, valid := cloudJobs(b)
		if !valid {
			return fail
		}
		return result{observation: observation{Known: true}, Build: build, Bot: bot}
	}
	data, ok := run(ctx, g.Path, nil, "usage", "--json")
	if !ok {
		return fail
	}
	now := time.Now()
	var meters []meter
	if key == "agy" {
		meters = agyUsage(data, now)
	} else {
		meters = grokUsage(data, now)
	}
	if len(meters) == 0 {
		return fail
	}
	return result{observation: observation{Known: true, Meters: meters}}
}

type request struct {
	key         string
	pending     chan result
	cancel      context.CancelFunc
	last        result
	stamp, next time.Time
	panelMeters []meter
	observed    time.Time
}
type polling map[string]*request

func (p polling) stop(key string) {
	if r := p[key]; r != nil && r.cancel != nil {
		r.cancel()
	}
	delete(p, key)
}
func (p polling) clear() {
	for key := range p {
		p.stop(key)
	}
}

// Each source has one asynchronous request. A replacement drops the old
// channel, so a late result cannot revive a disconnected app.
func (p polling) get(name, key string, now time.Time, ttl, interval, timeout time.Duration, fetch func(context.Context) result) result {
	r := p[name]
	if r == nil || r.key != key || now.Before(r.stamp) {
		p.stop(name)
		r = &request{key: key}
		p[name] = r
	}
	select {
	case v := <-r.pending:
		r.cancel()
		r.pending = nil
		r.last = v
		r.stamp = now
		delay := interval
		if name == "cloud" && v.Build+v.Bot > 0 {
			delay = 10 * time.Second
		}
		if v.Hint != "" {
			delay = 90 * time.Second
		}
		r.next = now.Add(delay)
		for _, m := range v.Meters {
			if m.Reset.After(now) && m.Reset.Before(r.next) {
				r.next = m.Reset.Add(time.Second)
			}
		}
	default:
	}
	if r.pending == nil && !now.Before(r.next) {
		ch := make(chan result, 1)
		r.pending = ch
		ctx, cancel := context.WithTimeout(context.Background(), timeout)
		r.cancel = cancel
		go func() { defer cancel(); ch <- fetch(ctx) }()
	}
	if r.stamp.IsZero() || now.Sub(r.stamp) > ttl {
		return result{Hint: "正在刷新…"}
	}
	return r.last
}
func (p polling) collect(i inventory, prefs settings, now time.Time) snapshot {
	s := snapshot{cloud: map[string]observation{}, panels: map[string]observation{}, hints: map[string]string{}}
	for _, key := range []string{"agy", "grok", "cloud"} {
		tool := key
		if key == "cloud" {
			tool = "grok"
		}
		g := prefs[tool]
		if g.Path == "" {
			p.stop(key)
			if key == "agy" {
				s.hints[agyName] = "右键接入 agy.exe 查询额度"
			}
			if key == "grok" {
				s.hints[buildName] = "右键接入 grok.exe 查询云任务与额度"
				s.hints[botName] = "右键接入 grok.exe 或开启 Bot 侧栏"
			}
			continue
		}
		ttl, delay := 6*time.Minute, 5*time.Minute
		if key == "cloud" {
			ttl = 40 * time.Second
			delay = 25 * time.Second
		}
		v := p.get(key, g.Hash, now, ttl, delay, 30*time.Second, func(ctx context.Context) result { return probe(ctx, key, g) })
		switch key {
		case "agy":
			s.agy = v.Meters
			s.hints[agyName] = v.Hint
		case "grok":
			s.grok = v.Meters
			s.hints[buildName] = v.Hint
			s.hints[botName] = v.Hint
		case "cloud":
			s.cloud[buildName] = observation{Known: v.Known, Count: v.Build}
			s.cloud[botName] = observation{Known: v.Known, Count: v.Bot}
			if v.Hint != "" && s.hints[buildName] == "" {
				s.hints[buildName] = "云任务暂未确认"
				s.hints[botName] = "云任务暂未确认"
			}
		}
	}
	for _, name := range targets {
		c := i.apps[name]
		g := prefs[name]
		if c.path == "" || !strings.EqualFold(g.Path, c.path) {
			p.stop(name)
			if name != botName {
				s.hints[name] = "右键开启此应用的列表与用量"
			}
			if g.Path != "" {
				s.hints[name] = "路径已变更，请断开后重新开启"
			}
			continue
		}
		key := fmt.Sprint(c.path, c.since.UnixNano())
		side := p.get(name, key, now, 14*time.Second, 5*time.Second, 8*time.Second, func(ctx context.Context) result {
			return result{observation: readPanel(ctx, name, c)}
		})
		r := p[name]
		if len(side.Meters) > 0 {
			r.panelMeters = side.Meters
			r.observed = r.stamp
		} else if now.Sub(r.observed) >= 0 && now.Sub(r.observed) < 5*time.Minute {
			side.Meters = fresh(r.panelMeters, now)
			if len(side.Meters) > 0 {
				s.hints[name] = "上次读数  " + r.observed.Local().Format("15:04")
			}
		}
		s.panels[name] = side.observation
		if !side.Known && !s.cloud[name].Known {
			if len(side.Meters) == 0 {
				s.hints[name] = "列表未确认，请展开任务列表"
			}
		}
	}
	return s
}
