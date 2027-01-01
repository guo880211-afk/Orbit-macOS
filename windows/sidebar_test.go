package main

import (
	"testing"
	"time"
)

func TestSidebar(t *testing.T) {
	s := parseSidebar([]byte(`{"badges":[{"Key":"b","State":"进行中"},{"Key":"b","State":"进行中"},{"Key":"w","State":"待确认"},{"Key":"f","State":"已完成"}],"usage":["本周剩余 63.7%，重置于 2028-02-01 16:00","5h limit · 12% used · resets 2028-02-01T02:00:00Z","积分余额：1,280.5"]}`), now)
	if !s.Known || s.Count != 1 || len(s.Meters) != 3 || s.Meters[0].Value != "63.7%" || s.Meters[1].Value != "88%" || s.Meters[2].Value != "1280.5 积分" || s.Meters[1].Reset.Hour() != 2 {
		t.Fatal(s)
	}
	conflict := parseSidebar([]byte(`{"badges":[{"key":"one","state":"working"},{"key":"one","state":"idle"}]}`), now)
	if conflict.Known || conflict.Count != 0 {
		t.Fatal(conflict)
	}
	for _, bad := range []string{"每周额度 88%", "周剩余 105%", "周剩余 -1%", "周剩余 80%，重置时间 2020-01-01 00:00", "仅工作中"} {
		if _, ok := parseMeter(bad, now); ok {
			t.Fatal(bad)
		}
	}
	for _, s := range []string{"每周额度 重置时间 2028-02-01 16:00", "周额度：剩余 43%，重置时间 2028年2月1日 08:30", "weekly 61% used • resets at 2028-01-31 11:00"} {
		if m, ok := parseMeter(s, now); !ok || !m.Reset.After(now.Add(time.Hour)) {
			t.Fatal(s, m)
		}
	}
}
