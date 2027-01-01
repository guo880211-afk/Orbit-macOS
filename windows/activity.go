package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"math"
	"time"
)

type quota struct {
	At, Reset time.Time
	Left      float64
}

func (q quota) label(now time.Time) string {
	if !q.Reset.After(now) || q.At.IsZero() {
		return "—"
	}
	return fmt.Sprintf("%d%%", int(math.Round(q.Left)))
}

type sample struct {
	Running bool
	Last    time.Time
	Context string
	Week    quota
}

func (s sample) active(now time.Time, live bool) bool {
	age := now.Sub(s.Last)
	return live && s.Running && age >= 0 && age <= 90*time.Second
}

type limit struct {
	Used    *float64 `json:"used_percent"`
	Minutes int      `json:"window_minutes"`
	Reset   int64    `json:"resets_at"`
}
type event struct {
	Type      string
	Timestamp time.Time
	Payload   struct {
		Type   string
		Source json.RawMessage
		Turn   string `json:"turn_id"`
		Name   string
		Info   struct {
			Window int64 `json:"model_context_window"`
			Last   struct {
				Total *int64 `json:"total_tokens"`
			} `json:"last_token_usage"`
		}
		Limits struct {
			ID                 string `json:"limit_id"`
			Primary, Secondary limit
		} `json:"rate_limits"`
	}
}

func codex(data []byte, now time.Time) sample {
	var s sample
	var turn string
	var waiting, known bool
	var latest time.Time
	for line := range bytes.Lines(data) {
		var e event
		if json.Unmarshal(line, &e) != nil {
			continue
		}
		p := e.Payload
		if e.Type == "session_meta" {
			var src string
			if json.Unmarshal(p.Source, &src) != nil {
				return sample{}
			}
			switch src {
			case "vscode", "cli", "exec", "appServer", "app_server":
				known = true
			default:
				return sample{}
			}
			continue
		}
		if !known || e.Timestamp.IsZero() || e.Timestamp.After(now) || e.Timestamp.Before(latest) {
			continue
		}
		if e.Type == "response_item" && p.Type == "function_call" && p.Name == "request_user_input" && s.Running {
			waiting = true
			s.Running = false
			latest = e.Timestamp
		}
		if e.Type != "event_msg" {
			continue
		}
		if p.Type == "token_count" {
			if u, w := p.Info.Last.Total, p.Info.Window; u != nil && w > 0 && *u >= 0 {
				s.Context = fmt.Sprintf("%.0f%%", math.Max(0, 100-100*float64(*u)/float64(w)))
			}
			if p.Limits.ID == "" || p.Limits.ID == "codex" {
				for _, l := range []limit{p.Limits.Primary, p.Limits.Secondary} {
					if l.Minutes == 10080 && l.Used != nil && *l.Used >= 0 && *l.Used <= 100 && l.Reset > 0 && !e.Timestamp.Before(s.Week.At) {
						s.Week = quota{e.Timestamp, time.Unix(l.Reset, 0), 100 - *l.Used}
					}
				}
			}
			continue
		}
		if p.Type != "task_started" && p.Type != "turn_started" && p.Turn != "" && turn != "" && turn != p.Turn {
			continue
		}
		latest = e.Timestamp
		switch p.Type {
		case "task_started", "turn_started":
			turn = p.Turn
			s.Running = true
			waiting = false
			s.Last = e.Timestamp
		case "task_complete", "task_completed", "turn_complete", "turn_completed", "turn_aborted", "task_failed", "shutdown_complete", "task_aborted", "turn_failed", "error":
			s.Running = false
			waiting = false
		case "request_user_input", "waiting_for_input", "exec_approval_request", "apply_patch_approval_request", "approval_request":
			waiting = waiting || s.Running
			s.Running = false
		case "user_input_response", "approval_response":
			if waiting {
				waiting = false
				s.Running = true
				s.Last = e.Timestamp
			}
		case "exec_command_begin", "mcp_tool_call_begin", "patch_apply_begin", "item_completed", "agent_message", "agent_reasoning", "exec_command_end", "mcp_tool_call_end":
			if s.Running {
				s.Last = e.Timestamp
			}
		}
	}
	return s
}

// A final planner message without a tool call ends the task. Usage rows
// cannot refresh a previous task's age, even if they changed the file time.
func antigravity(data []byte, modified time.Time) sample {
	var s sample
	for line := range bytes.Lines(data) {
		var e struct {
			Type, Status string
			Calls        []json.RawMessage `json:"tool_calls"`
			Timestamp    string
		}
		if json.Unmarshal(line, &e) != nil {
			s.Running = false
			continue
		}
		switch e.Type {
		case "TOKEN_COUNT", "TOKEN_USAGE", "USAGE_UPDATE":
			if s.Last.Equal(modified) {
				s.Running = false
			}
			continue
		case "PLANNER_RESPONSE":
			s.Running = e.Status == "RUNNING" || e.Status == "IN_PROGRESS" || (e.Status == "DONE" && len(e.Calls) > 0)
		case "TOOL_CALL", "TOOL_EXECUTION":
			s.Running = e.Status == "RUNNING" || e.Status == "IN_PROGRESS"
		default:
			s.Running = false
		}
		s.Last = modified
		if stamp, err := time.Parse(time.RFC3339Nano, e.Timestamp); err == nil {
			s.Last = stamp
		}
	}
	return s
}
