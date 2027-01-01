package main

import (
	"fmt"
	"math"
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
			x := 45 + i*130
			if r.Count > 0 {
				c.dot(x, 17)
			}
			label := r.Name
			if r.Name == "Codex" {
				label += "  " + r.Week.label(now)
			}
			c.text(x+14, 0, 112, 42, 14, 600, white, label, false)
		}
		return
	}
	c.text(44, 0, 180, 46, 16, 600, white, "星轨 Orbit", false)
	c.text(243, 0, 32, 46, 18, 400, dim, "—", false)
	c.text(285, 0, 30, 46, 16, 400, dim, "↗", false)
	if len(rows) == 0 {
		c.text(18, 45, 288, 40, 14, 400, dim, "等待 Codex 或 Antigravity 启动", false)
	}
	reset := "暂无周额度记录"
	for i, r := range rows {
		y := 46 + i*42
		if r.Count > 0 {
			c.dot(16, y+16)
		}
		c.text(32, y, 112, 40, 15, 600, white, r.Name, false)
		status := "空闲"
		col := uintptr(dim)
		if r.Count > 0 {
			status = fmt.Sprintf("%d 项执行中", r.Count)
			col = white
		}
		c.text(146, y, 85, 40, 13, 400, col, status, false)
		if r.Name == "Codex" {
			c.text(225, y, 80, 40, 14, 600, accent, "周 "+r.Week.label(now), true)
			if r.Week.label(now) != "—" {
				reset = "周重置  " + r.Week.Reset.Local().Format("01/02 15:04")
			}
		}
	}
	if details {
		y := 46 + max(1, len(rows))*42
		ctx := "—"
		for _, r := range rows {
			if r.Context != "" {
				ctx = r.Context
			}
		}
		c.text(18, y, 185, 26, 13, 500, accent, reset, false)
		c.text(205, y, 100, 26, 13, 500, white, "CTX  "+ctx, true)
		c.text(18, y+24, 290, 22, 12, 400, dim, "Codex  ·  最近活跃任务的上下文剩余", false)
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
