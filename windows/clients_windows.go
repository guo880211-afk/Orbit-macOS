package main

import (
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"time"
	"unsafe"
)

type client struct {
	path  string
	since time.Time
	pids  processes
}
type inventory struct {
	hosts
	apps                     map[string]client
	buildWorkers, botWorkers processes
}

var targets = []string{botName, buddyName, "Claude", "Cursor", "Gemini"}
var executables = map[string]string{
	"grok build.exe": buildName, "grokbuild.exe": buildName, "grok-build.exe": buildName,
	"grok bot.exe": botName, "grokbot.exe": botName, "grok-bot.exe": botName,
	"workbuddy.exe": buddyName, "workbuddy ai.exe": buddyName, "codebuddy.exe": buddyName, "cbc.exe": buddyName,
	"claude.exe": "Claude", "cursor.exe": "Cursor", "gemini.exe": "Gemini",
	"codex.exe": "Codex", "codex-x86_64-pc-windows-msvc.exe": "Codex",
	"antigravity.exe": agyName, "antigravity ide.exe": agyName, "agy.exe": agyName,
}

func imagePath(pid uint32) string {
	h, e := syscall.OpenProcess(0x1000, false, pid)
	if e != nil {
		return ""
	}
	defer syscall.CloseHandle(h)
	buf := make([]uint16, 4096)
	n := uint32(len(buf))
	ok, _, _ := kernel.NewProc("QueryFullProcessImageNameW").Call(uintptr(h), 0, uintptr(unsafe.Pointer(&buf[0])), uintptr(unsafe.Pointer(&n)))
	if ok == 0 {
		return ""
	}
	return syscall.UTF16ToString(buf[:n])
}
func clients() inventory {
	inv := inventory{apps: map[string]client{}, buildWorkers: processes{}, botWorkers: processes{}}
	snapshot, err := syscall.CreateToolhelp32Snapshot(syscall.TH32CS_SNAPPROCESS, 0)
	if err != nil {
		return inv
	}
	defer syscall.CloseHandle(snapshot)
	var p syscall.ProcessEntry32
	p.Size = uint32(unsafe.Sizeof(p))
	parents := map[uint32]uint32{}
	helpers := processes{}
	paths := map[uint32]string{}
	for e := syscall.Process32First(snapshot, &p); e == nil; e = syscall.Process32Next(snapshot, &p) {
		exe := strings.ToLower(syscall.UTF16ToString(p.ExeFile[:]))
		name := executables[exe]
		if name == "" && exe != "grok-agents.exe" && exe != "grok bot helper.exe" {
			continue
		}
		if p.ParentProcessID == uint32(os.Getpid()) && (exe == "agy.exe" || exe == "grok-agents.exe") {
			continue
		}
		var t time.Time
		includeHost(&t, p.ProcessID)
		if t.IsZero() {
			continue
		}
		path := imagePath(p.ProcessID)
		if !localPath(path) {
			continue
		}
		if exe == "grok-agents.exe" {
			inv.buildWorkers[p.ProcessID] = t
			continue
		}
		if exe == "cursor.exe" && strings.Contains(strings.ToLower(path), `\grok build\`) {
			name = buildName
		}
		if name == botName || exe == "grok bot helper.exe" {
			parents[p.ProcessID] = p.ParentProcessID
			helpers[p.ProcessID] = t
			paths[p.ProcessID] = path
			if name == "" {
				continue
			}
		}
		if name == "Codex" {
			earliest(&inv.codex, t)
		}
		if name == agyName {
			if exe == "agy.exe" {
				earliest(&inv.cli, t)
			} else {
				earliest(&inv.desktop, t)
			}
		}
		c := inv.apps[name]
		if c.pids == nil {
			c.pids = processes{}
		}
		if c.path != "" && !strings.EqualFold(c.path, path) {
			// Do not mix two different installations in one UI Automation request.
			if c.since.Before(t) {
				continue
			}
			c = client{pids: processes{}}
		}
		c.path = path
		c.pids[p.ProcessID] = t
		earliest(&c.since, t)
		inv.apps[name] = c
	}
	bot := inv.apps[botName]
	for pid, t := range helpers {
		if _, ok := bot.pids[parents[pid]]; ok && strings.EqualFold(filepath.Dir(paths[pid]), filepath.Dir(bot.path)) {
			inv.botWorkers[pid] = t
		}
	}
	return inv
}
func earliest(dst *time.Time, t time.Time) {
	if dst.IsZero() || dst.After(t) {
		*dst = t
	}
}
func (i inventory) local(home string, now time.Time, base []row) []row {
	for n, r := range base {
		base[n].IconPath = i.apps[r.Name].path
	}
	for _, name := range []string{buildName, botName, buddyName, "Claude", "Cursor", "Gemini"} {
		app, ok := i.apps[name]
		if !ok {
			continue
		}
		r := row{Name: name, IconPath: app.path}
		switch name {
		case buildName:
			if !app.since.IsZero() {
				r.Count = localGrok(home, false, i.buildWorkers, now)
			}
		case botName:
			r.Count = localGrok(home, true, i.botWorkers, now)
		case buddyName:
			r.Count = projects(home, []string{".workbuddy", ".codebuddy"}, app.since, now)
		case "Claude":
			r.Count = projects(home, []string{".claude"}, app.since, now)
		}
		base = append(base, r)
	}
	return base
}
