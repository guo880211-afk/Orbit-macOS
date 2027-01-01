package main

import (
	"fmt"
	"math"
	"strings"
	"syscall"
	"time"
	"unsafe"
)

var gdi = syscall.NewLazyDLL("gdi32.dll")

//go:uintptrescapes
func g(name string, args ...uintptr) uintptr { r, _, _ := gdi.NewProc(name).Call(args...); return r }

type paintStruct struct {
	DC                 uintptr
	Erase              int32
	Area               rect
	Restore, IncUpdate int32
	Reserved           [32]byte
}
type canvas uintptr

const (
	bg     = 0x24201E
	white  = 0xFAF7F5
	dim    = 0xB8B1A9
	accent = 0xFFCE96
)

func (c canvas) text(x, y, w, h, size, weight int, color uintptr, s string, right bool) {
	font := g("CreateFontW", uintptr(-px(size)), 0, 0, 0, uintptr(weight), 0, 0, 0, 1, 0, 0, 5, 0, uintptr(unsafe.Pointer(wide("Microsoft YaHei UI"))))
	dc := uintptr(c)
	old := g("SelectObject", dc, font)
	g("SetTextColor", dc, color)
	r := &rect{int32(px(x)), int32(px(y)), int32(px(x + w)), int32(px(y + h))}
	flags := uintptr(0x8024 | 0x800)
	if right {
		flags |= 2
	}
	u("DrawTextW", dc, uintptr(unsafe.Pointer(wide(s))), ^uintptr(0), uintptr(unsafe.Pointer(r)), flags)
	g("SelectObject", dc, old)
	g("DeleteObject", font)
}
func (c canvas) dot(x, y int) {
	dc := uintptr(c)
	pulse := int(32 + 32*math.Sin(float64(time.Now().UnixMilli()%2000)*math.Pi/1000))
	b := g("CreateSolidBrush", uintptr(0x8bbb39+(pulse<<8)))
	ob := g("SelectObject", dc, b)
	op := g("SelectObject", dc, g("GetStockObject", 8))
	g("Ellipse", dc, uintptr(px(x)), uintptr(px(y)), uintptr(px(x+8)), uintptr(px(y+8)))
	g("SelectObject", dc, op)
	g("SelectObject", dc, ob)
	g("DeleteObject", b)
}

var logos = map[string]uintptr{}

func releaseIcons() {
	for path, handle := range logos {
		if handle != 0 {
			u("DestroyIcon", handle)
		}
		delete(logos, path)
	}
}
func updateIcons() {
	keep := map[string]bool{}
	for _, r := range rows {
		path := r.IconPath
		if path == "" {
			continue
		}
		keep[path] = true
		if _, ok := logos[path]; ok {
			continue
		}
		var small uintptr
		shell.NewProc("ExtractIconExW").Call(uintptr(unsafe.Pointer(wide(path))), 0, 0, uintptr(unsafe.Pointer(&small)), 1)
		logos[path] = small
	}
	for path, v := range logos {
		if !keep[path] {
			if v != 0 {
				u("DestroyIcon", v)
			}
			delete(logos, path)
		}
	}
}
func (c canvas) logo(r row, x, y int) {
	if h := logos[r.IconPath]; h != 0 {
		u("DrawIconEx", uintptr(c), uintptr(px(x)), uintptr(px(y)), h, uintptr(px(18)), uintptr(px(18)), 0, 0, 3)
		return
	}
	short := map[string]string{"Codex": "C", agyName: "A", botName: "Bot", buildName: "GB", buddyName: "W"}
	label := short[r.Name]
	if label == "" {
		label = string([]rune(r.Name)[0])
	}
	c.text(x, y, 24, 18, 12, 600, accent, label, false)
}
func draw(c canvas, now time.Time) {
	dc := uintptr(c)
	b := g("CreateSolidBrush", bg)
	u("FillRect", dc, uintptr(unsafe.Pointer(&rect{0, 0, int32(width), int32(height)})), b)
	g("DeleteObject", b)
	g("SetBkMode", dc, 1)
	y := 10
	if !compact {
		y = 12
	}
	u("DrawIconEx", dc, uintptr(px(13)), uintptr(px(y)), icon, uintptr(px(22)), uintptr(px(22)), 0, 0, 3)
	if compact {
		if len(rows) == 0 {
			c.text(48, 0, 122, 42, 13, 400, dim, "等待客户端", false)
		}
		for i, r := range rows {
			x := 43 + i*106
			c.logo(r, x, 12)
			if r.Count > 0 {
				c.dot(x+16, 8)
			}
			label := strings.ReplaceAll(r.weekly(now), " / ", "/")
			c.text(x+25, 0, 80, 42, 13, 600, white, label, false)
		}
		return
	}
	c.text(44, 0, 180, 46, 16, 600, white, "星轨 Orbit", false)
	c.text(243, 0, 32, 46, 18, 400, dim, "—", false)
	c.text(285, 0, 30, 46, 16, 400, dim, "↗", false)
	if len(rows) == 0 {
		c.text(18, 45, 288, 40, 14, 400, dim, "等待 AI 客户端启动 · 右键接入额度", false)
	}
	for i, r := range rows {
		y := 46 + i*42
		if r.Count > 0 {
			c.dot(16, y+16)
		}
		c.logo(r, 29, y+11)
		c.text(53, y, 99, 40, 14, 600, white, r.Name, false)
		status := "空闲"
		col := uintptr(dim)
		if r.Uncertain {
			status = "未确认"
		}
		if r.Count > 0 {
			status = fmt.Sprintf("%d 项执行中", r.Count)
			col = white
		}
		c.text(151, y, 75, 40, 12, 400, col, status, false)
		label := "周 " + r.weekly(now)
		if strings.Contains(label, "/") {
			label = strings.ReplaceAll(label, " / ", "/")
		}
		c.text(223, y, 87, 40, 13, 600, accent, label, true)
	}
	if details {
		y := 46 + len(rows)*42
		for idx, line := range selectedRow().lines(now) {
			c.text(14, y+24*idx, 296, 24, 13, 400, accent, line, false)
		}
	}
}
func paint(hwnd uintptr) {
	ps := new(paintStruct)
	dc := u("BeginPaint", hwnd, uintptr(unsafe.Pointer(ps)))
	defer u("EndPaint", hwnd, uintptr(unsafe.Pointer(ps)))
	mem := g("CreateCompatibleDC", dc)
	defer g("DeleteDC", mem)
	bmp := g("CreateCompatibleBitmap", dc, uintptr(width), uintptr(height))
	defer g("DeleteObject", bmp)
	prev := g("SelectObject", mem, bmp)
	draw(canvas(mem), time.Now())
	g("BitBlt", dc, 0, 0, uintptr(width), uintptr(height), mem, 0, 0, 0xCC0020)
	g("SelectObject", mem, prev)
}
