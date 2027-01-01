package main

import (
	"fmt"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestScan(t *testing.T) {
	root := t.TempDir()
	dir := filepath.Join(root, now.Format("2006/01/02"))
	if err := os.MkdirAll(dir, 0700); err != nil {
		t.Fatal(err)
	}
	file := filepath.Join(dir, "rollout-x.jsonl")
	data := session("\"cli\"", "turn_started")
	data = append(data, []byte(fmt.Sprintf(`{"timestamp":%q,"type":"event_msg","payload":{"type":"token_count","info":{"model_context_window":200000,"last_token_usage":{"total_tokens":50000}},"rate_limits":{"primary":{"used_percent":90,"window_minutes":300,"resets_at":1800000030},"secondary":{"used_percent":28,"window_minutes":10080,"resets_at":1800003600}}}}
`, now.Format(time.RFC3339)))...)
	if err := os.WriteFile(file, data, 0600); err != nil {
		t.Fatal(err)
	}
	var c cache
	r := c.read(root, "", hosts{codex: now.Add(-time.Minute)}, now)
	if len(r) != 1 || r[0].Count != 1 || r[0].Week.label(now) != "72%" || r[0].Context != "75%" {
		t.Fatalf("%+v", r)
	}
	if c.read(root, "", hosts{codex: now.Add(30 * time.Second)}, now.Add(time.Minute))[0].Count != 0 {
		t.Fatal("client restarted after last activity")
	}
	if r[0].Week.label(now.Add(time.Hour)) != "—" {
		t.Fatal("expired")
	}
	if len(c.read(root, "", hosts{}, now)) != 0 {
		t.Fatal("stopped client")
	}
	if err := os.WriteFile(file, session("\"cli\"", "turn_started", "turn_complete"), 0600); err != nil {
		t.Fatal(err)
	}
	if c.read(root, "", hosts{codex: now.Add(-time.Minute)}, now)[0].Count != 0 {
		t.Fatal("stale cache")
	}
}
func TestAntigravity(t *testing.T) {
	for _, tc := range []struct {
		line string
		want bool
	}{
		{`{"type":"PLANNER_RESPONSE","status":"DONE","tool_calls":[{}]}`, true},
		{`{"type":"PLANNER_RESPONSE","status":"DONE","tool_calls":[]}`, false},
		{`{"type":"TOOL_CALL","status":"WAITING"}`, false},
		{`{"type":"USER_INPUT","status":"DONE"}`, false},
		{`{"type":"TOKEN_COUNT"}`, false},
	} {
		s := antigravity([]byte(tc.line), now)
		if s.active(now, true) != tc.want || s.active(now, false) || s.active(now.Add(2*time.Minute), true) {
			t.Fatal(tc.line)
		}
	}
}
