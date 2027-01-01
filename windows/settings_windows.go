package main

import (
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"unsafe"
)

type grant struct{ Path, Hash string }
type settings map[string]grant

var config = struct {
	sync.Mutex
	grants settings
	gen    uint64
}{grants: settings{}}
var wake = make(chan struct{}, 1)

func localPath(path string) bool {
	if !filepath.IsAbs(path) || len(filepath.VolumeName(path)) != 2 || filepath.Clean(path) != path {
		return false
	}
	drive, _, _ := kernel.NewProc("GetDriveTypeW").Call(uintptr(unsafe.Pointer(wide(filepath.VolumeName(path) + `\`))))
	return drive == 3
}
func configPath() string {
	base := os.Getenv("LOCALAPPDATA")
	if !localPath(base) {
		return ""
	}
	return filepath.Join(base, "Orbit", "connections.json")
}
func loadSettings() {
	p := configPath()
	if p == "" {
		return
	}
	data, e := os.ReadFile(p)
	var saved settings
	if e == nil && json.Unmarshal(data, &saved) == nil && saved != nil {
		config.grants = saved
	}
}
func current() (settings, uint64) {
	config.Lock()
	defer config.Unlock()
	out := settings{}
	for k, v := range config.grants {
		out[k] = v
	}
	return out, config.gen
}
func change(name string, item grant) bool {
	config.Lock()
	defer config.Unlock()
	if name != "" {
		next := settings{}
		for k, v := range config.grants {
			next[k] = v
		}
		if item.Path == "" {
			delete(next, name)
		} else {
			next[name] = item
		}
		data, _ := json.Marshal(next)
		p := configPath()
		if p == "" || os.MkdirAll(filepath.Dir(p), 0700) != nil {
			return false
		}
		f, e := os.CreateTemp(filepath.Dir(p), ".connections-*")
		if e != nil {
			return false
		}
		_, e = f.Write(data)
		closed := f.Close()
		if e != nil || closed != nil || os.Rename(f.Name(), p) != nil {
			os.Remove(f.Name())
			return false
		}
		config.grants = next
	}
	config.gen++
	select {
	case wake <- struct{}{}:
	default:
	}
	return true
}
func fingerprint(path, tool string) (*os.File, string) {
	if !localPath(path) || !strings.EqualFold(filepath.Base(path), tool+".exe") {
		return nil, ""
	}
	i, e := os.Lstat(path)
	if e != nil || !i.Mode().IsRegular() || i.Size() <= 0 || i.Size() > 512<<20 {
		return nil, ""
	}
	f, e := os.Open(path)
	if e != nil {
		return nil, ""
	}
	hash := sha256.New()
	if n, e := io.Copy(hash, io.LimitReader(f, 512<<20+1)); e != nil || n != i.Size() {
		f.Close()
		return nil, ""
	}
	return f, fmt.Sprintf("%x", hash.Sum(nil))
}

// OPENFILENAMEW on Windows x64.
type picker struct {
	Size                           uint32
	Owner, Instance                uintptr
	Filter, Custom                 *uint16
	MaxCustom, Index               uint32
	File                           *uint16
	MaxFile                        uint32
	FileTitle                      *uint16
	MaxTitle                       uint32
	Initial, Title                 *uint16
	Flags                          uint32
	Offset, ExtOffset              uint16
	DefaultExt                     *uint16
	Data, Hook, Template, Reserved uintptr
	Reserved32, FlagsEx            uint32
}

func dialog(hwnd uintptr, s string, confirm bool) bool {
	flags := uintptr(0x40)
	if confirm {
		flags = 0x124
	}
	return u("MessageBoxW", hwnd, uintptr(unsafe.Pointer(wide(s))), uintptr(unsafe.Pointer(wide("星轨 Orbit"))), flags) == 6
}
func selectTool(hwnd uintptr, name string) grant {
	buf := make([]uint16, 4096)
	file := &picker{Owner: hwnd, File: &buf[0], MaxFile: uint32(len(buf)), Title: wide("选择已登录的官方 " + name + ".exe"), Flags: 0x80000 | 0x1000 | 0x800 | 8}
	file.Size = uint32(unsafe.Sizeof(*file))
	ok, _, _ := syscall.NewLazyDLL("comdlg32.dll").NewProc("GetOpenFileNameW").Call(uintptr(unsafe.Pointer(file)))
	if ok == 0 {
		return grant{}
	}
	path := syscall.UTF16ToString(buf)
	f, digest := fingerprint(path, name)
	if f == nil {
		dialog(hwnd, "请选择本机固定磁盘上的 "+name+".exe 官方程序。", false)
		return grant{}
	}
	f.Close()
	what := "查询额度"
	if name == "grok" {
		what = "查询共用额度及运行中的云任务"
	}
	if !dialog(hwnd, "允许通过所选程序"+what+"？将使用该工具已登录的账号联网。请核实来源，星轨只校验文件变更。\n\n"+path+"\nSHA-256  "+digest, true) {
		return grant{}
	}
	return grant{path, digest}
}

var menuKeys = []string{"agy", "grok", botName, buddyName, "Claude", "Cursor", "Gemini"}

func connections(menu uintptr) {
	prefs, _ := current()
	u("AppendMenuW", menu, 0x800, 0, 0)
	for i, name := range menuKeys {
		label := "开启 " + name + " 列表与用量"
		if name == botName {
			label = "开启 Grok Bot 侧栏"
		}
		if name == "agy" {
			label = "接入反重力额度 · agy.exe…"
		}
		if name == "grok" {
			label = "接入 Grok 额度与云任务 · grok.exe…"
		}
		if prefs[name].Path != "" {
			label = "断开 " + name
		}
		u("AppendMenuW", menu, 0, uintptr(10+i), uintptr(unsafe.Pointer(wide(label))))
	}
	u("AppendMenuW", menu, 0, 20, uintptr(unsafe.Pointer(wide("立即刷新"))))
}
func configure(hwnd, cmd uintptr) {
	if cmd == 20 {
		change("", grant{})
		return
	}
	if cmd < 10 || cmd >= 10+uintptr(len(menuKeys)) {
		return
	}
	name := menuKeys[cmd-10]
	prefs, _ := current()
	var value grant
	if prefs[name].Path == "" {
		if name == "agy" || name == "grok" {
			value = selectTool(hwnd, name)
			if value.Path == "" {
				return
			}
		} else {
			c := clients().apps[name]
			if c.path == "" {
				dialog(hwnd, "请先启动 "+name+"，再选择此项。", false)
				return
			}
			if !dialog(hwnd, "允许星轨只读 "+name+" 可见的任务列表和用量面板？仅限此路径。可随时从本菜单断开。\n\n"+c.path, true) {
				return
			}
			value.Path = c.path
		}
	}
	if !change(name, value) {
		dialog(hwnd, "无法保存连接设置，原设置仍然有效。", false)
	}
}
