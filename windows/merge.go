package main

import (
	"strings"
	"time"
)

type snapshot struct {
	cloud, panels map[string]observation
	agy, grok     []meter
	hints         map[string]string
}

// A local tool invocation, a list badge and a cloud record can describe
// the same task. Do not add their counts or infer work from quota changes.
func (s snapshot) merge(r row, now time.Time) row {
	cloud, side := s.cloud[r.Name], s.panels[r.Name]
	r.Count = max(r.Count, cloud.Count, side.Count)
	r.Hint = s.hints[r.Name]
	switch r.Name {
	case "Codex":
		return r
	case agyName:
		r.Meters = fresh(s.agy, now)
	case botName, buildName:
		r.Meters = fresh(s.grok, now)
		r.Uncertain = !cloud.Known && !side.Known
	default:
		r.Meters = fresh(side.Meters, now)
		r.Uncertain = !side.Known
	}
	return r
}
func (r row) weekly(now time.Time) string {
	if r.Name == "Codex" {
		return r.Week.label(now)
	}
	var parts []string
	for _, m := range fresh(r.Meters, now) {
		if m.Period == "周" {
			v := m.Value
			if v == "" {
				v = "—"
			}
			parts = append(parts, v)
		}
	}
	if len(parts) == 0 {
		return "—"
	}
	return strings.Join(parts, " / ")
}
func (r row) lines(now time.Time) []string {
	if r.Name == "Codex" {
		reset := "暂无周额度记录"
		ctx := r.Context
		if ctx == "" {
			ctx = "—"
		}
		if r.weekly(now) != "—" {
			reset = "周重置  " + r.Week.Reset.Local().Format("01/02 15:04")
		}
		return []string{reset, "最近活跃任务的上下文剩余    CTX  " + ctx}
	}
	var lines []string
	for _, m := range fresh(r.Meters, now) {
		v := m.Value
		if v == "" {
			v = "—"
		}
		label := strings.TrimSpace(m.Model + " " + m.Period)
		if m.Period == "积分" && m.Value != "" {
			label = ""
		}
		line := strings.TrimSpace(label + "  " + v)
		if !m.Reset.IsZero() {
			line += "    重置 " + m.Reset.Local().Format("01/02 15:04")
		}
		lines = append(lines, line)
	}
	if r.Hint != "" {
		lines = append(lines, r.Hint)
	}
	if len(lines) == 0 {
		lines = append(lines, "暂无可用额度数据")
	}
	return lines
}
