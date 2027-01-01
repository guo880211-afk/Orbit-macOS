package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestPools(t *testing.T) {
	data := `{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Claude and GPT models","buckets":[{"window":"weekly","remaining_fraction":0}]},{"name":"Gemini Models","buckets":[{"window":"weekly","remaining_fraction":0.72,"reset_time":"2028-02-01T08:00:00Z"},{"window":"5h","remaining_fraction":0.18,"reset_time":"2028-01-31T12:00:00Z"}]}]}}}`
	a := agyUsage([]byte(data), now)
	if len(a) != 3 || a[0].Value != "72%" || a[1].Value != "18%" || a[2].Value != "0%" || a[0].Reset.Equal(a[1].Reset) {
		t.Fatal(a)
	}
	if len(agyUsage([]byte(strings.Replace(data, "SUCCESS", "ERROR", 1)), now)) != 0 {
		t.Fatal("invalid envelope")
	}
	g := grokUsage([]byte(`{"status":"ok","period":"weekly","usedPercent":12.5,"resetsAt":"2028-01-01T00:00:00.000Z"}`), now)
	if len(g) != 1 || g[0].Value != "87.5%" || len(fresh(g, now.AddDate(2, 0, 0))) != 0 {
		t.Fatal(g)
	}
}
func TestCloud(t *testing.T) {
	job := `{"bcId":"1","source":"GLASS","status":"RUNNING","isKilled":false,"isArchived":false}`
	bot := strings.Replace(strings.Replace(job, "GLASS", "MAIN_BOT", 1), "1", "2", 1)
	for _, src := range []string{"UNKNOWN", "SAND_CODING_SUBAGENT", "AUTOMATIONS"} {
		a, b, ok := cloudJobs([]byte(strings.Join([]string{job, job, bot, strings.Replace(job, "GLASS", src, 1)}, "\n")))
		if !ok || a != 1 || b != 1 {
			t.Fatal(a, b, ok)
		}
	}
	for _, bad := range []string{strings.Replace(job, "false", "true", 1), strings.Replace(job, "GLASS", "UNKNOWN", 1), strings.Replace(job, "RUNNING", "WAITING_FOR_USER", 1), job + "\n{"} {
		a, b, _ := cloudJobs([]byte(bad))
		if a+b != 0 {
			t.Fatal("invalid activity")
		}
	}
}
func TestHeartbeat(t *testing.T) {
	p := map[uint32]time.Time{23: now.Add(-time.Minute)}
	d := `{"pid":23,"wallMs":1800000000000,"activeTurns":2,"stopping":false}`
	if heartbeat([]byte(d), false, p, now) != 2 || heartbeat([]byte(d), false, p, now.Add(16*time.Second)) != 0 || heartbeat([]byte(d), false, nil, now) != 0 || heartbeat([]byte(strings.Replace(d, "false", "true", 1)), false, p, now) != 0 {
		t.Fatal("build")
	}
	if heartbeat([]byte(`{"pid":23,"servingAt":1800000000000,"inflightCount":4}`), true, p, now) != 1 {
		t.Fatal("bot")
	}
}
func TestLocalProjects(t *testing.T) {
	line := `{"timestamp":"2027-01-15T08:00:00Z","type":"assistant","status":"running"}`
	if !projectActive([]byte(line), now.Add(-time.Minute), now) {
		t.Fatal(now)
	}
	for _, end := range []string{`{"type":"assistant","message":{"stop_reason":"end_turn"}}`, `{"type":"user","status":"waiting"}`, `{"isSidechain":true,"status":"running"}`} {
		if projectActive([]byte(line+"\n"+end), now.Add(-time.Minute), now) {
			t.Fatal("ended")
		}
	}
}

func TestHomeSignals(t *testing.T) {
	home := t.TempDir()
	write := func(name, body string) {
		p := filepath.Join(home, name)
		if err := os.MkdirAll(filepath.Dir(p), 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(p, []byte(body), 0600); err != nil {
			t.Fatal(err)
		}
		if err := os.Chtimes(p, now, now); err != nil {
			t.Fatal(err)
		}
	}
	write(".grok/agent-host-daemon/lifecycle/heartbeat.json", `{"pid":33,"activeTurns":2,"stopping":false,"wallMs":1800000000000}`)
	if localGrok(home, false, processes{33: now.Add(-time.Minute)}, now) != 2 {
		t.Fatal("local Build data")
	}
	line := `{"timestamp":"2027-01-15T08:00:00Z","type":"assistant","status":"running"}`
	for _, name := range []string{".workbuddy/projects/demo/task.jsonl", ".codebuddy/projects/demo/task.jsonl", ".workbuddy/projects/demo/agent-side.jsonl", ".workbuddy/projects/demo/subagents/extra.jsonl"} {
		write(name, line)
	}
	if projects(home, []string{".workbuddy", ".codebuddy"}, now.Add(-time.Minute), now) != 1 {
		t.Fatal("mirrored local tasks")
	}
}
