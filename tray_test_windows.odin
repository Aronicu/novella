#+build windows
package main

import "core:testing"
import win "core:sys/windows"

read_icon_pixel :: proc(icon: win.HICON, x: int, y: int) -> (pixel: u32, ok: bool) {
	ii := win.ICONINFOEXW{
		cbSize = win.DWORD(size_of(win.ICONINFOEXW)),
	}
	if !win.GetIconInfoExW(icon, &ii) {
		return 0, false
	}
	defer {
		if ii.hbmColor != nil {
			_ = win.DeleteObject(win.HGDIOBJ(ii.hbmColor))
		}
		if ii.hbmMask != nil {
			_ = win.DeleteObject(win.HGDIOBJ(ii.hbmMask))
		}
	}
	if ii.hbmColor == nil {
		return 0, false
	}

	bm: win.BITMAP
	if win.GetObjectW(win.HANDLE(ii.hbmColor), win.INT(size_of(win.BITMAP)), &bm) == 0 {
		return 0, false
	}
	w := int(bm.bmWidth)
	h := int(bm.bmHeight)
	if x < 0 || x >= w || y < 0 || y >= h {
		return 0, false
	}

	hdc := win.GetDC(nil)
	if hdc == nil {
		return 0, false
	}
	defer win.ReleaseDC(nil, hdc)

	pixels := make([]u32, w * h, context.temp_allocator)
	bi := win.BITMAPINFO{
		bmiHeader = win.BITMAPINFOHEADER{
			biSize        = win.DWORD(size_of(win.BITMAPINFOHEADER)),
			biWidth       = win.LONG(w),
			biHeight      = -win.LONG(h),
			biPlanes      = 1,
			biBitCount    = 32,
			biCompression = win.BI_RGB,
		},
	}
	if win.GetDIBits(hdc, ii.hbmColor, 0, win.UINT(h), raw_data(pixels), &bi, win.DIB_RGB_COLORS) != win.INT(h) {
		return 0, false
	}
	return pixels[y * w + x], true
}

@(test)
test_tray_status_indicator_icons :: proc(t: ^testing.T) {
	base_raw := win.LoadImageW(nil, win.utf8_to_wstring("static\\icon.ico", context.temp_allocator), win.IMAGE_ICON, 16, 16, win.LR_LOADFROMFILE)
	testing.expect(t, base_raw != nil)
	if base_raw == nil {
		return
	}
	base_icon := win.HICON(base_raw)
	defer _ = win.DestroyIcon(base_icon)

	online_icon, owns_online := create_badged_tray_icon(base_icon, TRAY_DOT_ONLINE_R, TRAY_DOT_ONLINE_G, TRAY_DOT_ONLINE_B)
	testing.expect(t, owns_online)
	testing.expect(t, online_icon != nil)
	defer if owns_online && online_icon != nil {
		_ = win.DestroyIcon(online_icon)
	}

	offline_icon, owns_offline := create_badged_tray_icon(base_icon, TRAY_DOT_OFFLINE_R, TRAY_DOT_OFFLINE_G, TRAY_DOT_OFFLINE_B)
	testing.expect(t, owns_offline)
	testing.expect(t, offline_icon != nil)
	defer if owns_offline && offline_icon != nil {
		_ = win.DestroyIcon(offline_icon)
	}

	px_online, ok_online := read_icon_pixel(online_icon, 12, 12)
	testing.expect(t, ok_online)
	testing.expect_value(t, u8((px_online >> 16) & 0xFF), u8(TRAY_DOT_ONLINE_R))
	testing.expect_value(t, u8((px_online >> 8) & 0xFF), u8(TRAY_DOT_ONLINE_G))
	testing.expect_value(t, u8(px_online & 0xFF), u8(TRAY_DOT_ONLINE_B))

	px_offline, ok_offline := read_icon_pixel(offline_icon, 12, 12)
	testing.expect(t, ok_offline)
	testing.expect_value(t, u8((px_offline >> 16) & 0xFF), u8(TRAY_DOT_OFFLINE_R))
	testing.expect_value(t, u8((px_offline >> 8) & 0xFF), u8(TRAY_DOT_OFFLINE_G))
	testing.expect_value(t, u8(px_offline & 0xFF), u8(TRAY_DOT_OFFLINE_B))

	px_base_tl, ok_base_tl := read_icon_pixel(base_icon, 1, 1)
	px_online_tl, ok_online_tl := read_icon_pixel(online_icon, 1, 1)
	testing.expect(t, ok_base_tl && ok_online_tl)
	testing.expect_value(t, px_online_tl, px_base_tl)
}

@(test)
test_tray_current_icon_selection :: proc(t: ^testing.T) {
	icon_base := win.HICON(uintptr(100))
	icon_online := win.HICON(uintptr(200))
	icon_offline := win.HICON(uintptr(300))

	state := Tray_State{
		icon_small        = icon_base,
		tray_icon_online  = icon_online,
		tray_icon_offline = icon_offline,
		status            = .Stopped,
	}
	testing.expect_value(t, tray_current_icon(&state), icon_offline)

	state.status = .Starting
	testing.expect_value(t, tray_current_icon(&state), icon_offline)

	state.status = .Retrying
	testing.expect_value(t, tray_current_icon(&state), icon_offline)

	state.status = .Running
	testing.expect_value(t, tray_current_icon(&state), icon_online)
}
