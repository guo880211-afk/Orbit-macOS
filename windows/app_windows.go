package main

import (
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"syscall"
	"time"
	"unsafe"
)

// Only accept a host in this Windows session. Query creation time without
// requesting memory, command line or control access.
func includeHost(start *time.Time, pid uint32) {
	sessionID := kernel.NewProc("ProcessIdToSessionId")
	var own, other uint32
	if ok, _, _ := sessionID.Call(uintptr(os.Getpid()), uintptr(unsafe.Pointer(&own))); ok == 0 {
		return
	}
	if ok, _, _ := sessionID.Call(uintptr(pid), uintptr(unsafe.Pointer(&other))); ok == 0 || own != other {
		return
	}
	const queryLimitedInformation = 0x1000
	h, err := syscall.OpenProcess(queryLimitedInformation, false, pid)
	if err != nil {
		return
	}
	defer syscall.CloseHandle(h)
	var creation, exit, kernelTime, userTime syscall.Filetime
	if syscall.GetProcessTimes(h, &creation, &exit, &kernelTime, &userTime) != nil {
		return
	}
	t := time.Unix(0, creation.Nanoseconds())
	if start.IsZero() || t.Before(*start) {
		*start = t
	}
}
func clients() hosts {
	var h hosts
	snapshot, err := syscall.CreateToolhelp32Snapshot(syscall.TH32CS_SNAPPROCESS, 0)
	if err != nil {
		return h
	}
	defer syscall.CloseHandle(snapshot)
	var p syscall.ProcessEntry32
	p.Size = uint32(unsafe.Sizeof(p))
	for e := syscall.Process32First(snapshot, &p); e == nil; e = syscall.Process32Next(snapshot, &p) {
		switch strings.ToLower(syscall.UTF16ToString(p.ExeFile[:])) {
		case "codex.exe", "codex-x86_64-pc-windows-msvc.exe":
			includeHost(&h.codex, p.ProcessID)
		case "antigravity.exe", "antigravity ide.exe":
			includeHost(&h.desktop, p.ProcessID)
		case "agy.exe":
			includeHost(&h.cli, p.ProcessID)
		}
	}
	return h
}
func demoRows(now time.Time) []row {
	return []row{
		{Name: "Codex", Count: 1, Week: quota{now, now.Add(48 * time.Hour), 72}, Context: "71%"},
		{Name: "Antigravity"},
	}
}
func monitor(hwnd uintptr, demo bool) {
	if demo {
		updates <- demoRows(time.Now())
		post.Call(hwnd, refresh, 0, 0)
		return
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return
	}
	base := os.Getenv("CODEX_HOME")
	if !filepath.IsAbs(base) {
		base = filepath.Join(home, ".codex")
	}
	var state cache
	for {
		rows := state.read(filepath.Join(base, "sessions"), filepath.Join(home, ".gemini"), clients(), time.Now())
		updates <- rows
		post.Call(hwnd, refresh, 0, 0)
		time.Sleep(4 * time.Second)
	}
}

var (
	user             = syscall.NewLazyDLL("user32.dll")
	shell            = syscall.NewLazyDLL("shell32.dll")
	kernel           = syscall.NewLazyDLL("kernel32.dll")
	post             = user.NewProc("PostMessageW")
	updates          = make(chan []row, 1)
	rows             []row
	compact, details bool
	scale            = 96
	width, height    int
	icon, taskbar    uintptr
)

const (
	refresh = 0x8001
	tray    = 0x8002
)

type rect struct{ Left, Top, Right, Bottom int32 }
type point struct{ X, Y int32 }
type message struct {
	Window  uintptr
	Msg     uint32
	W, L    uintptr
	Time    uint32
	Pt      point
	Private uint32
}
type class struct {
	Style                              uint32
	Proc                               uintptr
	ClassExtra, WindowExtra            int32
	Instance, Icon, Cursor, Background uintptr
	Menu, Name                         *uint16
}
type notification struct {
	Size               uint32
	Window             uintptr
	ID, Flags, Message uint32
	Icon               uintptr
	Tip                [128]uint16
	State, Mask        uint32
	Info               [256]uint16
	Version            uint32
	Title              [64]uint16
	InfoFlags          uint32
	Guid               [16]byte
	Balloon            uintptr
}

func wide(s string) *uint16 { p, _ := syscall.UTF16PtrFromString(s); return p }

//go:uintptrescapes
func u(name string, args ...uintptr) uintptr { r, _, _ := user.NewProc(name).Call(args...); return r }
func px(n int) int                           { return (n*scale + 48) / 96 }
func notify(hwnd, action uintptr) bool {
	n := &notification{Window: hwnd, ID: 1, Flags: 7, Message: tray, Icon: icon}
	n.Size = uint32(unsafe.Sizeof(*n))
	tip := "星轨 Orbit"
	for _, r := range rows {
		if r.Count > 0 {
			tip += fmt.Sprintf("  ·  %s × %d", r.Name, r.Count)
		}
	}
	str, _ := syscall.UTF16FromString(tip)
	copy(n.Tip[:], str)
	result, _, _ := shell.NewProc("Shell_NotifyIconW").Call(action, uintptr(unsafe.Pointer(n)))
	runtime.KeepAlive(n)
	return result != 0
}
func bounds() rect {
	r := new(rect)
	u("SystemParametersInfoW", 48, 0, uintptr(unsafe.Pointer(r)), 0)
	return *r
}
func layout(hwnd uintptr, initial bool) {
	w, h := 324, 54+max(1, len(rows))*42
	if details {
		h += 56
	}
	if compact {
		w = 52 + max(1, len(rows))*130
		h = 42
	}
	width, height = px(w), px(h)
	rc := new(rect)
	u("GetWindowRect", hwnd, uintptr(unsafe.Pointer(rc)))
	area := bounds()
	x, y := int(rc.Left), int(rc.Top)
	if initial {
		x = int(area.Right) - width - px(24)
		y = int(area.Top) + px(36)
	}
	if x >= int(area.Left) && x < int(area.Right) {
		x = max(int(area.Left), min(x, int(area.Right)-width))
	}
	if y >= int(area.Top) && y < int(area.Bottom) {
		y = max(int(area.Top), min(y, int(area.Bottom)-height))
	}
	u("SetWindowPos", hwnd, ^uintptr(0), uintptr(x), uintptr(y), uintptr(width), uintptr(height), 0x10)
	region := g("CreateRoundRectRgn", 0, 0, uintptr(width+1), uintptr(height+1), uintptr(px(26)), uintptr(px(26)))
	if u("SetWindowRgn", hwnd, region, 1) == 0 {
		g("DeleteObject", region)
	}
	u("InvalidateRect", hwnd, 0, 0)
}
func menu(hwnd uintptr) {
	m := u("CreatePopupMenu")
	defer u("DestroyMenu", m)
	for i, text := range []string{"展开星轨", "收为小条", "隐藏到托盘", "退出星轨"} {
		u("AppendMenuW", m, 0, uintptr(i+1), uintptr(unsafe.Pointer(wide(text))))
	}
	p := new(point)
	u("GetCursorPos", uintptr(unsafe.Pointer(p)))
	u("SetForegroundWindow", hwnd)
	cmd := u("TrackPopupMenu", m, 0x102, uintptr(p.X), uintptr(p.Y), 0, hwnd, 0)
	switch cmd {
	case 1, 2:
		compact = cmd == 2
		layout(hwnd, false)
		u("ShowWindow", hwnd, 5)
	case 3:
		if notify(hwnd, 1) {
			u("ShowWindow", hwnd, 0)
		}
	case 4:
		u("DestroyWindow", hwnd)
	}
}
func windowProc(hwnd, msg, w, l uintptr) uintptr {
	switch msg {
	case 2: // WM_DESTROY
		notify(hwnd, 2)
		u("PostQuitMessage", 0)
	case 15:
		paint(hwnd)
	case 20:
		return 1
	case 0x113:
		for _, r := range rows {
			if r.Count > 0 {
				u("InvalidateRect", hwnd, 0, 0)
				break
			}
		}
	case 0x201:
		x, y := int(int16(l)), int(int16(l>>16))
		switch {
		case compact && x >= px(42):
			compact = false
			layout(hwnd, false)
		case !compact && y < px(48) && x >= px(278):
			compact = true
			layout(hwnd, false)
		case !compact && y < px(48) && x >= px(238):
			if notify(hwnd, 1) {
				u("ShowWindow", hwnd, 0)
			}
		case !compact && y >= px(48) && len(rows) > 0 && rows[0].Name == "Codex":
			details = !details
			layout(hwnd, false)
		default:
			u("ReleaseCapture")
			u("SendMessageW", hwnd, 0xA1, 2, 0)
		}
	case 0x205:
		menu(hwnd)
	case tray:
		if l == 0x202 {
			compact = false
			layout(hwnd, false)
			u("ShowWindow", hwnd, 5)
			u("SetForegroundWindow", hwnd)
		}
		if l == 0x205 {
			menu(hwnd)
		}
	case refresh:
		select {
		case rows = <-updates:
			if len(rows) == 0 || rows[0].Name != "Codex" {
				details = false
			}
			layout(hwnd, false)
			notify(hwnd, 1)
		default:
		}
	default:
		if taskbar != 0 && msg == taskbar {
			notify(hwnd, 0)
			return 0
		}
		return u("DefWindowProcW", hwnd, msg, w, l)
	}
	return 0
}
func main() {
	runtime.LockOSThread()
	u("SetProcessDPIAware")
	if dpi := user.NewProc("GetDpiForSystem"); dpi.Find() == nil {
		v, _, _ := dpi.Call()
		if v > 0 {
			scale = int(v)
		}
	}
	demo := len(os.Args) > 1 && os.Args[1] == "--demo"
	name := "Orbit.Status.Windows"
	title := "星轨 Orbit"
	if demo {
		name += ".Demo"
		title += " · 演示"
	}
	if h := u("FindWindowW", uintptr(unsafe.Pointer(wide(name))), 0); h != 0 {
		post.Call(h, tray, 0, 0x202)
		return
	}
	instance, _, _ := kernel.NewProc("GetModuleHandleW").Call(0)
	icon = u("LoadIconW", instance, 1)
	if icon == 0 {
		icon = u("LoadIconW", 0, 32512)
	}
	taskbar = u("RegisterWindowMessageW", uintptr(unsafe.Pointer(wide("TaskbarCreated"))))
	wc := &class{Proc: syscall.NewCallback(windowProc), Instance: instance, Icon: icon, Cursor: u("LoadCursorW", 0, 32512), Name: wide(name)}
	if u("RegisterClassW", uintptr(unsafe.Pointer(wc))) == 0 {
		panic("RegisterClass")
	}
	hwnd := u("CreateWindowExW", 8, uintptr(unsafe.Pointer(wc.Name)), uintptr(unsafe.Pointer(wide(title))), 0x80000000, 0, 0, 1, 1, 0, 0, instance, 0)
	if hwnd == 0 {
		panic("CreateWindow")
	}
	layout(hwnd, true)
	notify(hwnd, 0)
	u("ShowWindow", hwnd, 4)
	u("SetTimer", hwnd, 1, 120, 0)
	go monitor(hwnd, demo)
	m := new(message)
	for int32(u("GetMessageW", uintptr(unsafe.Pointer(m)), 0, 0, 0)) > 0 {
		u("TranslateMessage", uintptr(unsafe.Pointer(m)))
		u("DispatchMessageW", uintptr(unsafe.Pointer(m)))
	}
	runtime.KeepAlive(wc)
}
