package main

import (
	"context"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"syscall"
	"testing"
	"time"
	"unsafe"
)

// Exercise the actual Windows child-process interface without user accounts.
func TestMain(m *testing.M) {
	name := strings.ToLower(filepath.Base(os.Args[0]))
	if name == "grok.exe" || name == "agy.exe" {
		switch strings.Join(os.Args[1:], " ") {
		case "usage --json":
			if name == "grok.exe" {
				fmt.Println(`{"status":"ok","period":"weekly","usedPercent":25,"resetsAt":"2099-03-01T03:00:00Z"}`)
			} else {
				fmt.Println(`{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"window":"5h","remaining_fraction":0.23}]}]}}}`)
			}
		case "cloud list --status running --format json --limit 64":
			fmt.Println(`{"bcId":"job","source":"GROK_BOT","status":"RUNNING","isKilled":false,"isArchived":false}`)
		default:
			os.Exit(3)
		}
		return
	}
	os.Exit(m.Run())
}
func TestPinnedTools(t *testing.T) {
	for _, tool := range []string{"grok", "agy"} {
		path := filepath.Join(t.TempDir(), tool+".exe")
		src, e := os.Open(os.Args[0])
		if e != nil {
			t.Fatal(e)
		}
		dst, e := os.Create(path)
		if e != nil {
			t.Fatal(e)
		}
		_, e = io.Copy(dst, src)
		dst.Close()
		src.Close()
		if e != nil {
			t.Fatal(e)
		}
		f, h := fingerprint(path, tool)
		if f == nil {
			t.Fatal("fixture path")
		}
		f.Close()
		selected := grant{path, h}
		ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
		defer cancel()
		result := probe(ctx, tool, selected)
		if !result.Known || len(result.Meters) != 1 {
			t.Fatal(result)
		}
		if tool == "grok" {
			cloud := probe(ctx, "cloud", selected)
			if cloud.Bot != 1 || cloud.Build != 0 {
				t.Fatal(cloud)
			}
		}
		selected.Hash = "changed"
		if probe(ctx, tool, selected).Known {
			t.Fatal("changed binary trusted")
		}
	}
}
func TestScopedApp(t *testing.T) {
	if unsafe.Sizeof(picker{}) != 152 {
		t.Fatal("invalid picker layout", unsafe.Sizeof(picker{}))
	}
	// A separate, synthetic WinForms app has a Bot list, a quota panel and
	// an unrelated button outside either scope. No desktop enumeration.
	ctx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
	defer cancel()
	script := `Add-Type -AssemblyName System.Windows.Forms
 $f=New-Object Windows.Forms.Form
 $f.Text='Orbit fixture'
 $f.Width=480
 $f.Height=400
 $group=New-Object Windows.Forms.GroupBox
 $group.Text='Bot List'
 $group.AccessibleName='Bot List'
 $group.SetBounds(10,10,400,80)
 $b=New-Object Windows.Forms.Button
 $b.Text='A, Working'
 $b.SetBounds(20,25,200,32)
 $group.Controls.Add($b)
 $f.Controls.Add($group)
 $decoy=New-Object Windows.Forms.Button
 $decoy.Text='Other, Working'
 $decoy.SetBounds(10,110,200,30)
 $f.Controls.Add($decoy)
 $panel=New-Object Windows.Forms.GroupBox
 $panel.Text='Usage limits'
 $panel.AccessibleName='Usage limits'
 $panel.SetBounds(10,170,400,100)
 $text=New-Object Windows.Forms.Label
 $text.Text='weekly 61% used'
 $text.SetBounds(15,25,200,30)
 $panel.Controls.Add($text)
 $f.Controls.Add($panel)
 [Windows.Forms.Application]::Run($f)`
	cmd := exec.CommandContext(ctx, powerShell(), "-NoProfile", "-NonInteractive", "-Command", script)
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true}
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	defer func() { cancel(); cmd.Wait() }()
	pid := uint32(cmd.Process.Pid)
	var hwnd uintptr
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	for i := 0; i < 100; i++ {
		hwnd = u("FindWindowW", 0, uintptr(unsafe.Pointer(wide("Orbit fixture"))))
		if hwnd != 0 {
			break
		}
		time.Sleep(100 * time.Millisecond)
	}
	if hwnd == 0 {
		t.Fatal("fixture window not created")
	}
	time.Sleep(time.Second)
	c := client{path: imagePath(pid), pids: processes{pid: time.Now()}}
	for _, name := range []string{botName, buddyName} {
		got := readPanel(ctx, name, c)
		if name == botName && (got.Count != 1 || len(got.Meters) != 0) {
			t.Fatalf("expected only Bot list, got %+v", got)
		}
		if name == buddyName && (got.Count != 0 || len(got.Meters) != 1 || got.Meters[0].Value != "39%") {
			t.Fatalf("expected only usage panel, got %+v", got)
		}
	}
	c.path += ".other"
	if got := readPanel(ctx, botName, c); got.Count != 0 || got.Known {
		t.Fatal("different executable path accepted")
	}
}
