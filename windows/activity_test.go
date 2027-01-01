package main

import (
	"fmt"
	"strings"
	"testing"
	"time"
)

var now = time.Unix(1800000000, 0).UTC()

func session(source string, events ...string) []byte {
	var s strings.Builder
	fmt.Fprintf(&s, "{\"type\":\"session_meta\",\"payload\":{\"source\":%s}}\n", source)
	for _, e := range events {
		fmt.Fprintf(&s, "{\"timestamp\":%q,\"type\":\"event_msg\",\"payload\":{\"type\":%q}}\n", now.Format(time.RFC3339), e)
	}
	return []byte(s.String())
}
func TestActivity(t *testing.T) {
	for _, tc := range []struct {
		name   string
		events []string
		want   bool
	}{
		{"active", []string{"task_started"}, true},
		{"helper", []string{"token_count", "item_completed"}, false},
		{"complete", []string{"task_started", "task_complete", "token_count", "exec_command_begin"}, false},
		{"cancelled", []string{"task_started", "turn_aborted", "agent_message"}, false},
		{"waiting", []string{"task_started", "exec_approval_request", "token_count"}, false},
		{"resumed", []string{"task_started", "request_user_input", "user_input_response"}, true},
		{"failed", []string{"task_started", "task_failed", "approval_response"}, false},
		{"next turn", []string{"task_started", "task_complete", "turn_started"}, true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			x := codex(session("\"vscode\"", tc.events...), now)
			if x.active(now, true) != tc.want {
				t.Fatal("unexpected activity")
			}
			if x.active(now, false) || x.active(now.Add(3*time.Minute), true) {
				t.Fatal("dead or stale host")
			}
		})
	}
	if codex(session("{\"subagent\":{}}", "task_started"), now).active(now, true) {
		t.Fatal("nested source")
	}
}
