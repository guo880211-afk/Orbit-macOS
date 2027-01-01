package main

import (
	"bytes"
	"context"
	"encoding/json"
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
	ctx, cancel := context.WithTimeout(context.Background(), 80*time.Second)
	defer cancel()
	script := `$ErrorActionPreference = 'Stop'
 Add-Type -AssemblyName System.Windows.Forms
 $f=New-Object Windows.Forms.Form
 $f.Text='Orbit fixture'
 $f.Width=480
 $f.Height=510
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
 $list=New-Object Windows.Forms.GroupBox
 $list.Text='Tasks'
 $list.AccessibleName='Tasks'
 $list.SetBounds(10,280,400,130)
 $row=New-Object Windows.Forms.Button
 $row.Name='task-row'
 $row.Text='Build report'
 $row.SetBounds(10,25,320,75)
 $badge=New-Object Windows.Forms.Label
 $badge.Name='status-icon'
 $badge.Text='Task status: Planning'
 $badge.AccessibleName='Task status: Planning'
 $badge.SetBounds(5,5,250,36)
 $row.Controls.Add($badge)
 $list.Controls.Add($row)
 $noise=New-Object Windows.Forms.Button
 $noise.Text='Working'
 $noise.SetBounds(10,102,180,24)
 $list.Controls.Add($noise)
 $f.Controls.Add($list)
 [Windows.Forms.Application]::Run($f)`
	cmd := exec.CommandContext(ctx, powerShell(), "-NoProfile", "-NonInteractive", "-Command", script)
	var diagnostic bytes.Buffer
	cmd.Stderr = &diagnostic
	cmd.SysProcAttr = &syscall.SysProcAttr{CreationFlags: 0x08000000} // no console, keep the fixture form visible
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	defer func() {
		cancel()
		cmd.Wait()
		if t.Failed() {
			t.Logf("fixture setup %s", diagnostic.String())
		}
	}()
	pid := uint32(cmd.Process.Pid)
	var hwnd uintptr
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	for i := 0; i < 300; i++ {
		hwnd = u("FindWindowW", 0, uintptr(unsafe.Pointer(wide("Orbit fixture"))))
		if hwnd != 0 {
			var owner uint32
			u("GetWindowThreadProcessId", hwnd, uintptr(unsafe.Pointer(&owner)))
			if owner != pid {
				t.Fatal("unexpected test process")
			}
			if u("IsWindowVisible", hwnd) == 0 {
				u("ShowWindow", hwnd, 5)
			}
			break
		}
		time.Sleep(100 * time.Millisecond)
	}
	if hwnd == 0 || u("IsWindowVisible", hwnd) == 0 {
		t.Fatal("fixture window not created")
	}
	time.Sleep(time.Second)
	c := client{path: imagePath(pid), pids: processes{pid: time.Now()}}
	for _, name := range []string{botName, buddyName} {
		got := readPanel(ctx, name, c)
		if name == botName && (got.Count != 1 || len(got.Meters) != 0) {
			traceFixture(t, ctx, c.path, pid, name)
			t.Fatalf("expected only Bot list, got %+v", got)
		}
		if name == buddyName && (got.Count != 1 || len(got.Meters) != 1 || got.Meters[0].Value != "39%") {
			traceFixture(t, ctx, c.path, pid, name)
			t.Fatalf("expected a planning badge and usage panel, got %+v", got)
		}
	}
	u("ShowWindow", hwnd, 0)
	if got := readPanel(ctx, botName, c); got.Count != 0 || got.Known {
		t.Fatal("hidden window counted")
	}
	u("ShowWindow", hwnd, 5)
	c.path += ".other"
	if got := readPanel(ctx, botName, c); got.Count != 0 || got.Known {
		t.Fatal("different executable path accepted")
	}
}

func TestNoDiscoveryFromSharedSubscription(t *testing.T) {
	inv := inventory{apps: map[string]client{botName: {path: "bot", since: now}}}
	displayed := inv.local(t.TempDir(), now, nil)
	if len(displayed) != 1 || displayed[0].Name != botName {
		t.Fatal(displayed)
	}
}
func TestCancelClearsObservations(t *testing.T) {
	p := polling{}
	ctx, cancel := context.WithCancel(context.Background())
	p[botName] = &request{cancel: cancel, last: result{observation: observation{Known: true, Count: 1}}}
	got := p.collect(inventory{}, settings{}, now)
	if ctx.Err() == nil || len(p) != 0 || got.panels[botName].Count != 0 {
		t.Fatal("disconnect kept cached task")
	}
}

// Only called for the test-owned process. Trace control kinds and flags,
// never names, paths, or contents of actual client windows.
func traceFixture(t *testing.T, ctx context.Context, path string, pid uint32, name string) {
	body, _ := json.Marshal(map[string]any{"Path": path, "PIDs": []uint32{pid}, "Name": name})
	code := strings.NewReplacer(
		"if ($p.Path", "Write-Host 'fixture-process' ($p.Path -eq $target.Path) $p.MainWindowHandle; if ($p.Path",
		"if ($root.Current", "Write-Host 'fixture-root' $root.Current.ProcessId $p.Id $root.Current.IsOffscreen; if ($root.Current",
		"$v = $node.Current", "$v = $node.Current; Write-Host 'fixture-control' $v.ControlType.ProgrammaticName $v.ProcessId $v.IsOffscreen $zone $v.ClassName $v.AutomationId",
	).Replace(sidebarScript)
	cmd := exec.CommandContext(ctx, powerShell(), "-NoProfile", "-NonInteractive", "-Command", code)
	cmd.Stdin = bytes.NewReader(append(body, '\n'))
	data, err := cmd.CombinedOutput()
	t.Logf("fixture trace %v %s", err, data)
}
