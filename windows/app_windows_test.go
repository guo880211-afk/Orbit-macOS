package main

import (
	"os"
	"runtime"
	"syscall"
	"testing"
	"time"
	"unsafe"
)

func TestWindowsPanel(t *testing.T) {
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	instance, _, _ := kernel.NewProc("GetModuleHandleW").Call(0)
	wc := &class{Proc: syscall.NewCallback(windowProc), Instance: instance, Name: wide("OrbitUITest")}
	if u("RegisterClassW", uintptr(unsafe.Pointer(wc))) == 0 {
		t.Fatal("class")
	}
	hwnd := u("CreateWindowExW", 0, uintptr(unsafe.Pointer(wc.Name)), uintptr(unsafe.Pointer(wide("Orbit test"))), 0x80000000, 0, 0, 1, 1, 0, 0, instance, 0)
	if hwnd == 0 {
		t.Fatal("creation")
	}
	defer u("DestroyWindow", hwnd)
	updates <- demoRows(time.Now())
	u("SendMessageW", hwnd, refresh, 0, 0)
	if len(rows) != 5 || height != 264 {
		t.Fatal("demo")
	}
	click := func(x, y int) { u("SendMessageW", hwnd, 0x201, 1, uintptr(x+y*65536)) }
	click(80, 60)
	if !details || height != 320 {
		t.Fatal("expand quota")
	}
	click(290, 20)
	if !compact || height != 42 {
		t.Fatal("collapse")
	}
	click(60, 20)
	if compact || !details || height != 320 {
		t.Fatal("restore")
	}
	click(80, 100)
	if selected != agyName || !details || height != 368 {
		t.Fatal("independent 5h and weekly groups", selected, height)
	}
	click(80, 185)
	if selected != botName || !details || height != 296 {
		t.Fatal("Bot details", selected, height)
	}
	dc := u("GetDC", hwnd)
	defer u("ReleaseDC", hwnd, dc)
	mem := g("CreateCompatibleDC", dc)
	defer g("DeleteDC", mem)
	bmp := g("CreateCompatibleBitmap", dc, uintptr(width), uintptr(height))
	defer g("DeleteObject", bmp)
	old := g("SelectObject", mem, bmp)
	defer g("SelectObject", mem, old)
	draw(canvas(mem), time.Now())
	if g("GetPixel", mem, 20, 66) == bg || g("GetPixel", mem, 20, 108) != bg {
		t.Fatal("active vs idle dot")
	}
	runtime.KeepAlive(wc)
}

func TestHostTime(t *testing.T) {
	var ts time.Time
	includeHost(&ts, uint32(os.Getpid()))
	if ts.IsZero() || ts.After(time.Now()) {
		t.Fatal("missing process start time")
	}
}
