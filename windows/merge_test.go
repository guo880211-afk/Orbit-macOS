package main

import (
	"testing"
	"time"
)

func TestDistinctRows(t *testing.T) {
	signals := snapshot{
		cloud: map[string]observation{
			botName: {Count: 1, Known: true}, buildName: {Known: true},
		},
		panels: map[string]observation{botName: {Count: 1, Known: true}},
		grok:   []meter{{"共享", "周", "78%", now.Add(time.Hour)}},
	}
	b := signals.merge(row{Name: buildName}, now)
	a := signals.merge(row{Name: botName, Count: 1}, now)
	if b.Count != 0 || a.Count != 1 || a.weekly(now) != "78%" || a.weekly(now) != b.weekly(now) {
		t.Fatal(a, b)
	}
	if signals.merge(row{Name: buddyName}, now).weekly(now) != "—" {
		t.Fatal("quota leak")
	}
	if signals.merge(row{Name: botName}, now.Add(time.Hour)).weekly(now) != "—" {
		t.Fatal("expired")
	}
	if (snapshot{}).merge(row{Name: botName}, now).Uncertain == false {
		t.Fatal("unavailable is not idle")
	}
}
func TestPoolLabels(t *testing.T) {
	s := snapshot{agy: []meter{{"Gemini", "周", "72%", time.Time{}}, {"Gemini", "5h", "23%", time.Time{}}, {"Claude/GPT", "周", "0%", time.Time{}}}}
	a := s.merge(row{Name: agyName}, now)
	if a.weekly(now) != "72% / 0%" || len(a.lines(now)) != 3 {
		t.Fatal(a)
	}
}
