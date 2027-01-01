package main

import (
	"encoding/json"
	"regexp"
	"strconv"
	"strings"
	"time"
)

type observation struct {
	Known  bool
	Count  int
	Meters []meter
}

var (
	resetPattern   = regexp.MustCompile(`(?:重置|reset)[^0-9]{0,14}([0-9]{4}-[0-9]{1,2}-[0-9]{1,2}[t ]\d\d?:\d\d(?::\d\d(?:\.\d+)?)?(?:z|[+-]\d\d:\d\d)?)`)
	percentPattern = regexp.MustCompile(`([-+]?\d+(?:\.\d+)?)\s*%`)
	creditPattern  = regexp.MustCompile(`(?:积分余额|剩余积分|credits? remaining|credit balance)[\s:：]*([0-9,]+(?:\.\d+)?)`)
	dates          = strings.NewReplacer("年", "-", "月", "-", "日", "", "/", "-", "％", "%")
)

func contains(s string, terms ...string) bool {
	for _, v := range terms {
		if strings.Contains(s, v) {
			return true
		}
	}
	return false
}
func parseMeter(text string, now time.Time) (meter, bool) {
	var m meter
	if len(text) > 480 {
		return m, false
	}
	s := dates.Replace(strings.ToLower(text))
	if contains(s, "重置", "reset") {
		hit := resetPattern.FindStringSubmatch(s)
		if hit == nil {
			return m, false
		}
		for _, layout := range []string{time.RFC3339Nano, "2006-1-2 15:04:05", "2006-1-2 15:04"} {
			if t, e := time.ParseInLocation(layout, strings.ToUpper(hit[1]), time.Local); e == nil {
				m.Reset = t
				break
			}
		}
		if !m.Reset.After(now) {
			return m, false
		}
	}
	if c := creditPattern.FindStringSubmatch(s); c != nil {
		v, err := strconv.ParseFloat(strings.ReplaceAll(c[1], ",", ""), 64)
		if err != nil {
			return m, false
		}
		m.Period = "积分"
		m.Value = strconv.FormatFloat(v, 'f', -1, 64) + " 积分"
		return m, true
	}
	switch {
	case contains(s, "周", "week"):
		m.Period = "周"
	case contains(s, "5h", "5 h", "5小时", "5 小时", "5-hour"):
		m.Period = "5h"
	case contains(s, "本月", "每月", "monthly"):
		m.Period = "月"
	case contains(s, "今日", "每天", "每日", "daily"):
		m.Period = "日"
	default:
		return m, false
	}
	matches := percentPattern.FindAllStringSubmatch(s, 2)
	if len(matches) == 0 {
		return m, !m.Reset.IsZero()
	}
	if len(matches) != 1 {
		return m, false
	}
	value, err := strconv.ParseFloat(matches[0][1], 64)
	used, left := contains(s, "已用", "已使用", "used"), contains(s, "剩余", "可用", "remaining", "left")
	if err != nil || value < 0 || value > 100 || used == left {
		return m, false
	}
	if used {
		value = 100 - value
	}
	m.Value = percent(value)
	return m, true
}
func parseSidebar(data []byte, now time.Time) observation {
	var in struct {
		Badges []struct{ Key, State string }
		Usage  []string
	}
	var out observation
	if json.Unmarshal(data, &in) != nil {
		return out
	}
	seen := map[string]bool{}
	unknown := false
	for _, item := range in.Badges {
		running := false
		switch strings.ToLower(strings.TrimSpace(item.State)) {
		case "working", "running", "planning", "in progress", "工作中", "进行中", "规划中", "运行中", "执行中":
			running = true
		case "idle", "waiting", "queued", "done", "completed", "failed", "archived", "pending", "waiting for input", "paused", "needs attention", "blocked", "stopped", "cancelled", "canceled", "空闲", "待批准", "等待确认", "待确认", "待处理", "已完成", "已完成未读", "已暂停", "排队中", "已取消", "已停止", "失败", "已归档":
		default:
			unknown = true
			continue
		}
		if item.Key == "" {
			unknown = true
			continue
		}
		if old, ok := seen[item.Key]; ok && old != running {
			unknown = true
			seen[item.Key] = false
			continue
		}
		seen[item.Key] = running
	}
	for _, active := range seen {
		if active {
			out.Count++
		}
	}
	out.Known = len(seen) > 0 && !unknown
	unique := map[string]meter{}
	conflict := map[string]bool{}
	for _, v := range in.Usage {
		if m, ok := parseMeter(v, now); ok {
			if old, exists := unique[m.Period]; exists && old != m {
				conflict[m.Period] = true
			}
			unique[m.Period] = m
		}
	}
	for _, period := range []string{"周", "5h", "日", "月", "积分"} {
		if m, ok := unique[period]; ok && !conflict[period] {
			out.Meters = append(out.Meters, m)
		}
	}
	return out
}
