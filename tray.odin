package main

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"
import "core:thread"
import "core:time"
import win "core:sys/windows"

TRAY_WINDOW_CLASS :: "NovellaTrayWindowClass"
TRAY_MUTEX_NAME :: "Local\\NovellaTraySingleInstance"
TRAY_ACTIVATE_MSG_NAME :: "NovellaTrayActivate"
TRAY_ICON_ID :: 1
APP_ICON_ID :: 1

WM_TRAY_ICON :: win.WM_APP + 1
WM_SERVER_EVENT :: win.WM_APP + 2
WM_STANDALONE_SCAN_DONE :: win.WM_APP + 3

TIMER_CRASH_RETRY :: 1

MAX_CRASH_RETRIES :: 3
CRASH_RETRY_DELAY_MS :: 1500
STABLE_UPTIME_SECS :: 15
STOP_TIMEOUT_MS :: 3000

NIIF_INFO :: 0x00000001
NIIF_WARNING :: 0x00000002
NIIF_ERROR :: 0x00000003

TRAY_DOT_ONLINE_R :: 38
TRAY_DOT_ONLINE_G :: 154
TRAY_DOT_ONLINE_B :: 255
TRAY_DOT_OFFLINE_R :: 249
TRAY_DOT_OFFLINE_G :: 115
TRAY_DOT_OFFLINE_B :: 22

JOB_OBJECT_EXTENDED_LIMIT_INFO_CLASS :: 9
JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE :: 0x00002000

IDM_STATUS :: 1001
IDM_OPEN_WEBSITE :: 1002
IDM_OPEN_LIBRARY :: 1003
IDM_SCAN_LIBRARY :: 1004
IDM_START_SERVER :: 1005
IDM_STOP_SERVER :: 1006
IDM_RESTART_SERVER :: 1007
IDM_PROPERTIES :: 1008
IDM_OPEN_LOG :: 1009
IDM_QUIT :: 1010

JOBOBJECT_BASIC_LIMIT_INFORMATION :: struct {
	PerProcessUserTimeLimit: win.LARGE_INTEGER,
	PerJobUserTimeLimit:     win.LARGE_INTEGER,
	LimitFlags:              win.DWORD,
	MinimumWorkingSetSize:   win.SIZE_T,
	MaximumWorkingSetSize:   win.SIZE_T,
	ActiveProcessLimit:      win.DWORD,
	Affinity:                win.ULONG_PTR,
	PriorityClass:           win.DWORD,
	SchedulingClass:         win.DWORD,
}

IO_COUNTERS :: struct {
	ReadOperationCount:  u64,
	WriteOperationCount: u64,
	OtherOperationCount: u64,
	ReadTransferCount:   u64,
	WriteTransferCount:  u64,
	OtherTransferCount:  u64,
}

JOBOBJECT_EXTENDED_LIMIT_INFORMATION :: struct {
	BasicLimitInformation: JOBOBJECT_BASIC_LIMIT_INFORMATION,
	IoInfo:                IO_COUNTERS,
	ProcessMemoryLimit:    win.SIZE_T,
	JobMemoryLimit:        win.SIZE_T,
	PeakProcessMemoryUsed: win.SIZE_T,
	PeakJobMemoryUsed:     win.SIZE_T,
}

foreign import kernel32_extra "system:Kernel32.lib"

@(default_calling_convention = "system")
foreign kernel32_extra {
	CreateMutexW :: proc(lpMutexAttributes: win.LPSECURITY_ATTRIBUTES, bInitialOwner: win.BOOL, lpName: win.LPCWSTR) -> win.HANDLE ---
	CreateJobObjectW :: proc(lpJobAttributes: win.LPSECURITY_ATTRIBUTES, lpName: win.LPCWSTR) -> win.HANDLE ---
	SetInformationJobObject :: proc(hJob: win.HANDLE, JobObjectInformationClass: win.DWORD, lpJobObjectInformation: win.LPVOID, cbJobObjectInformationLength: win.DWORD) -> win.BOOL ---
	AssignProcessToJobObject :: proc(hJob: win.HANDLE, hProcess: win.HANDLE) -> win.BOOL ---
}

Server_Status :: enum {
	Stopped,
	Starting,
	Running,
	Retrying,
}

Server_Event_Kind :: enum {
	Ready,
	Error_Line,
	Scan_Ok,
	Scan_Err,
	Exited,
}

Server_Event :: struct {
	generation: u64,
	kind:       Server_Event_Kind,
	message:    string,
	exit_code:  u32,
}

Server_Monitor_Args :: struct {
	hwnd:       win.HWND,
	generation: u64,
	stdout_rd:  win.HANDLE,
	process:    win.HANDLE,
}

Standalone_Scan_Args :: struct {
	hwnd:     win.HWND,
	exe_path: string,
	exe_dir:  string,
	job:      win.HANDLE,
}

Standalone_Scan_Result :: struct {
	ok:      bool,
	message: string,
}

Tray_State :: struct {
	hinstance:           win.HINSTANCE,
	hwnd:                win.HWND,
	props_hwnd:          win.HWND,
	icon:                   win.HICON,
	icon_small:             win.HICON,
	owns_icon:              bool,
	owns_icon_small:        bool,
	tray_icon_online:       win.HICON,
	tray_icon_offline:      win.HICON,
	owns_tray_icon_online:  bool,
	owns_tray_icon_offline: bool,
	tray_icon_is_online:    bool,
	job:                 win.HANDLE,
	wm_taskbar_created:  win.UINT,
	wm_activate:         win.UINT,
	exe_path:            string,
	exe_dir:             string,
	cfg_path:            string,
	log_path:            string,
	cfg:                 Config,
	status:              Server_Status,
	generation:          u64,
	child_process:       win.HANDLE,
	child_stdin_wr:      win.HANDLE,
	intentional_stop:    bool,
	quitting:            bool,
	scan_in_progress:    bool,
	crash_retries:       int,
	ready_at:            time.Time,
	has_ready_at:        bool,
	last_error:          string,
}

g_tray_state: ^Tray_State

copy_utf16_fixed :: proc(dst: []win.WCHAR, src: string) {
	if len(dst) == 0 {
		return
	}
	for i in 0 ..< len(dst) {
		dst[i] = 0
	}
	w := win.utf8_to_utf16(src, context.temp_allocator)
	n := min(len(w), len(dst) - 1)
	for i in 0 ..< n {
		dst[i] = w[i]
	}
	dst[n] = 0
}

create_kill_on_close_job :: proc() -> win.HANDLE {
	job := CreateJobObjectW(nil, nil)
	if job == nil {
		return nil
	}
	info := JOBOBJECT_EXTENDED_LIMIT_INFORMATION{}
	info.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
	if !SetInformationJobObject(job, JOB_OBJECT_EXTENDED_LIMIT_INFO_CLASS, &info, win.DWORD(size_of(info))) {
		win.CloseHandle(job)
		return nil
	}
	return job
}

tray_tooltip_text :: proc(state: ^Tray_State) -> string {
	switch state.status {
	case .Running:
		return fmt.tprintf("Novella - Running (port %d)", state.cfg.port)
	case .Starting:
		return fmt.tprintf("Novella - Starting (port %d)...", state.cfg.port)
	case .Retrying:
		return fmt.tprintf("Novella - Restarting (%d/%d)...", state.crash_retries, MAX_CRASH_RETRIES)
	case .Stopped:
		return "Novella - Stopped"
	}
	return "Novella"
}

load_app_icon :: proc(hinstance: win.HINSTANCE, exe_dir: string, cx: win.INT, cy: win.INT) -> (icon: win.HICON, owned: bool) {
	res := win.LoadImageW(hinstance, cast(win.LPCWSTR)win.MAKEINTRESOURCEW(APP_ICON_ID), win.IMAGE_ICON, cx, cy, win.LR_DEFAULTCOLOR)
	if res != nil {
		return win.HICON(res), true
	}
	ico_path := fmt.tprintf("%s\\static\\icon.ico", exe_dir)
	disk := win.LoadImageW(nil, win.utf8_to_wstring(ico_path, context.temp_allocator), win.IMAGE_ICON, cx, cy, win.LR_LOADFROMFILE)
	if disk != nil {
		return win.HICON(disk), true
	}
	return win.LoadIconW(nil, cast(win.LPCWSTR)win._IDI_APPLICATION), false
}

blend_channel :: proc(dst: f64, src: f64, alpha: f64) -> f64 {
	return dst * (1.0 - alpha) + src * alpha
}

composite_dot_pixel :: proc(pixel: u32, dist: f64, outer_r: f64, inner_r: f64, dot_r: u8, dot_g: u8, dot_b: u8) -> u32 {
	ring_cov := clamp(outer_r + 0.5 - dist, 0.0, 1.0)
	if ring_cov <= 0.0 {
		return pixel
	}

	dst_b := f64(pixel & 0xFF) / 255.0
	dst_g := f64((pixel >> 8) & 0xFF) / 255.0
	dst_r := f64((pixel >> 16) & 0xFF) / 255.0
	dst_a := f64((pixel >> 24) & 0xFF) / 255.0

	dot_cov := clamp(inner_r + 0.5 - dist, 0.0, 1.0)

	ring_r := 14.0 / 255.0
	ring_g := 16.0 / 255.0
	ring_b := 26.0 / 255.0

	fg_r := blend_channel(ring_r, f64(dot_r) / 255.0, dot_cov)
	fg_g := blend_channel(ring_g, f64(dot_g) / 255.0, dot_cov)
	fg_b := blend_channel(ring_b, f64(dot_b) / 255.0, dot_cov)

	out_a := ring_cov + dst_a * (1.0 - ring_cov)
	if out_a <= 0.0 {
		return 0
	}

	out_r := (fg_r * ring_cov + dst_r * dst_a * (1.0 - ring_cov)) / out_a
	out_g := (fg_g * ring_cov + dst_g * dst_a * (1.0 - ring_cov)) / out_a
	out_b := (fg_b * ring_cov + dst_b * dst_a * (1.0 - ring_cov)) / out_a

	rb := u32(clamp(out_r * 255.0 + 0.5, 0.0, 255.0))
	gb := u32(clamp(out_g * 255.0 + 0.5, 0.0, 255.0))
	bb := u32(clamp(out_b * 255.0 + 0.5, 0.0, 255.0))
	ab := u32(clamp(out_a * 255.0 + 0.5, 0.0, 255.0))
	return (ab << 24) | (rb << 16) | (gb << 8) | bb
}

create_badged_tray_icon :: proc(base_icon: win.HICON, dot_r: u8, dot_g: u8, dot_b: u8) -> (icon: win.HICON, owned: bool) {
	if base_icon == nil {
		return nil, false
	}

	ii := win.ICONINFOEXW{
		cbSize = win.DWORD(size_of(win.ICONINFOEXW)),
	}
	if !win.GetIconInfoExW(base_icon, &ii) {
		return nil, false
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
		return nil, false
	}

	bm: win.BITMAP
	if win.GetObjectW(win.HANDLE(ii.hbmColor), win.INT(size_of(win.BITMAP)), &bm) == 0 {
		return nil, false
	}
	w := int(bm.bmWidth)
	h := int(bm.bmHeight)
	if w <= 0 || h <= 0 {
		return nil, false
	}

	hdc := win.GetDC(nil)
	if hdc == nil {
		return nil, false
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
		return nil, false
	}

	has_alpha := false
	for px in pixels {
		if (px >> 24) != 0 {
			has_alpha = true
			break
		}
	}
	if !has_alpha && ii.hbmMask != nil {
		mask_pixels := make([]u32, w * h, context.temp_allocator)
		if win.GetDIBits(hdc, ii.hbmMask, 0, win.UINT(h), raw_data(mask_pixels), &bi, win.DIB_RGB_COLORS) == win.INT(h) {
			for i in 0 ..< len(pixels) {
				if (mask_pixels[i] & 0x00FFFFFF) == 0 {
					pixels[i] |= 0xFF000000
				} else {
					pixels[i] = 0
				}
			}
		}
	}

	scale := f64(min(w, h)) / 16.0
	cx := f64(w) - 4.0 * scale
	cy := f64(h) - 4.0 * scale
	outer_r := 3.8 * scale
	inner_r := 2.7 * scale

	for y in 0 ..< h {
		dy := (f64(y) + 0.5) - cy
		for x in 0 ..< w {
			dx := (f64(x) + 0.5) - cx
			dist := math.sqrt(dx * dx + dy * dy)
			idx := y * w + x
			pixels[idx] = composite_dot_pixel(pixels[idx], dist, outer_r, inner_r, dot_r, dot_g, dot_b)
		}
	}

	b5 := win.BITMAPV5HEADER{
		bV5Size        = win.DWORD(size_of(win.BITMAPV5HEADER)),
		bV5Width       = win.LONG(w),
		bV5Height      = -win.LONG(h),
		bV5Planes      = 1,
		bV5BitCount    = 32,
		bV5Compression = win.BI_BITFIELDS,
		bV5RedMask     = 0x00FF0000,
		bV5GreenMask   = 0x0000FF00,
		bV5BlueMask    = 0x000000FF,
		bV5AlphaMask   = 0xFF000000,
	}
	dib_bits: win.PVOID
	color_bmp := win.CreateDIBSection(hdc, cast(^win.BITMAPINFO)&b5, win.DIB_RGB_COLORS, &dib_bits, nil, 0)
	if color_bmp == nil || dib_bits == nil {
		if color_bmp != nil {
			_ = win.DeleteObject(win.HGDIOBJ(color_bmp))
		}
		return nil, false
	}
	defer _ = win.DeleteObject(win.HGDIOBJ(color_bmp))

	dst_pixels := ([^]u32)(dib_bits)[:w * h]
	copy(dst_pixels, pixels)

	mask_stride := ((w + 15) / 16) * 2
	mask_bytes := make([]u8, mask_stride * h, context.temp_allocator)
	for y in 0 ..< h {
		for x in 0 ..< w {
			if (pixels[y * w + x] >> 24) == 0 {
				mask_bytes[y * mask_stride + (x >> 3)] |= u8(0x80 >> u32(x & 7))
			}
		}
	}
	mask_bmp := win.CreateBitmap(win.INT(w), win.INT(h), 1, 1, raw_data(mask_bytes))
	if mask_bmp == nil {
		return nil, false
	}
	defer _ = win.DeleteObject(win.HGDIOBJ(mask_bmp))

	out_ii := win.ICONINFO{
		fIcon    = win.TRUE,
		hbmMask  = mask_bmp,
		hbmColor = color_bmp,
	}
	out_icon := win.CreateIconIndirect(&out_ii)
	if out_icon == nil {
		return nil, false
	}
	return out_icon, true
}

tray_current_icon :: proc(state: ^Tray_State) -> win.HICON {
	if state.status == .Running {
		if state.tray_icon_online != nil {
			return state.tray_icon_online
		}
	} else {
		if state.tray_icon_offline != nil {
			return state.tray_icon_offline
		}
	}
	return state.icon_small if state.icon_small != nil else state.icon
}

tray_add_icon :: proc(state: ^Tray_State) {
	state.tray_icon_is_online = state.status == .Running
	nid := win.NOTIFYICONDATAW{
		cbSize           = win.DWORD(size_of(win.NOTIFYICONDATAW)),
		hWnd             = state.hwnd,
		uID              = TRAY_ICON_ID,
		uFlags           = win.NIF_MESSAGE | win.NIF_ICON | win.NIF_TIP,
		uCallbackMessage = WM_TRAY_ICON,
		hIcon            = tray_current_icon(state),
	}
	copy_utf16_fixed(nid.szTip[:], tray_tooltip_text(state))
	_ = win.Shell_NotifyIconW(win.NIM_ADD, &nid)
}

tray_update_status :: proc(state: ^Tray_State) {
	is_online := state.status == .Running
	flags := win.UINT(win.NIF_TIP)
	nid := win.NOTIFYICONDATAW{
		cbSize = win.DWORD(size_of(win.NOTIFYICONDATAW)),
		hWnd   = state.hwnd,
		uID    = TRAY_ICON_ID,
	}
	if is_online != state.tray_icon_is_online {
		state.tray_icon_is_online = is_online
		flags |= win.NIF_ICON
		nid.hIcon = tray_current_icon(state)
	}
	nid.uFlags = flags
	copy_utf16_fixed(nid.szTip[:], tray_tooltip_text(state))
	_ = win.Shell_NotifyIconW(win.NIM_MODIFY, &nid)
}

tray_remove_icon :: proc(state: ^Tray_State) {
	nid := win.NOTIFYICONDATAW{
		cbSize = win.DWORD(size_of(win.NOTIFYICONDATAW)),
		hWnd   = state.hwnd,
		uID    = TRAY_ICON_ID,
	}
	_ = win.Shell_NotifyIconW(win.NIM_DELETE, &nid)
}

tray_show_balloon :: proc(state: ^Tray_State, title: string, message: string, flags: win.DWORD = NIIF_INFO) {
	nid := win.NOTIFYICONDATAW{
		cbSize      = win.DWORD(size_of(win.NOTIFYICONDATAW)),
		hWnd        = state.hwnd,
		uID         = TRAY_ICON_ID,
		uFlags      = win.NIF_INFO,
		dwInfoFlags = flags,
	}
	copy_utf16_fixed(nid.szInfoTitle[:], title)
	copy_utf16_fixed(nid.szInfo[:], message)
	_ = win.Shell_NotifyIconW(win.NIM_MODIFY, &nid)
}

post_server_event :: proc(hwnd: win.HWND, gen: u64, kind: Server_Event_Kind, message := "", exit_code: u32 = 0) {
	ev := new(Server_Event)
	ev.generation = gen
	ev.kind = kind
	if len(message) > 0 {
		ev.message = strings.clone(message)
	}
	ev.exit_code = exit_code
	if !win.PostMessageW(hwnd, WM_SERVER_EVENT, 0, win.LPARAM(uintptr(ev))) {
		delete(ev.message)
		free(ev)
	}
}

server_monitor_thread_proc :: proc(args: ^Server_Monitor_Args) {
	defer {
		if args.stdout_rd != nil && args.stdout_rd != win.INVALID_HANDLE_VALUE {
			win.CloseHandle(args.stdout_rd)
		}
		if args.process != nil && args.process != win.INVALID_HANDLE_VALUE {
			win.CloseHandle(args.process)
		}
		free(args)
	}

	line_buf := strings.builder_make()
	defer strings.builder_destroy(&line_buf)

	buf: [512]byte
	for {
		bytes_read: win.DWORD = 0
		ok := win.ReadFile(args.stdout_rd, &buf[0], win.DWORD(len(buf)), &bytes_read, nil)
		if !ok || bytes_read == 0 {
			break
		}
		for i in 0 ..< int(bytes_read) {
			b := buf[i]
			if b == '\r' {
				continue
			}
			if b == '\n' {
				line := strings.trim_space(strings.to_string(line_buf))
				if line == "READY" {
					post_server_event(args.hwnd, args.generation, .Ready)
				} else if strings.has_prefix(line, "ERR ") {
					post_server_event(args.hwnd, args.generation, .Error_Line, strings.trim_space(line[4:]))
				} else if strings.has_prefix(line, "SCAN_OK ") {
					post_server_event(args.hwnd, args.generation, .Scan_Ok, strings.trim_space(line[8:]))
				} else if strings.has_prefix(line, "SCAN_ERR ") {
					post_server_event(args.hwnd, args.generation, .Scan_Err, strings.trim_space(line[9:]))
				}
				strings.builder_reset(&line_buf)
			} else {
				strings.write_byte(&line_buf, b)
			}
		}
	}

	exit_code: win.DWORD = 0
	if args.process != nil && args.process != win.INVALID_HANDLE_VALUE {
		_ = win.WaitForSingleObject(args.process, win.INFINITE)
		_ = win.GetExitCodeProcess(args.process, &exit_code)
	}
	post_server_event(args.hwnd, args.generation, .Exited, "", u32(exit_code))
}

set_last_error :: proc(state: ^Tray_State, msg: string) {
	delete(state.last_error)
	if len(msg) > 0 {
		state.last_error = strings.clone(msg)
	} else {
		state.last_error = ""
	}
}

cleanup_server_handles :: proc(state: ^Tray_State) {
	if state.child_stdin_wr != nil && state.child_stdin_wr != win.INVALID_HANDLE_VALUE {
		win.CloseHandle(state.child_stdin_wr)
		state.child_stdin_wr = nil
	}
	if state.child_process != nil && state.child_process != win.INVALID_HANDLE_VALUE {
		win.CloseHandle(state.child_process)
		state.child_process = nil
	}
}

start_server_child :: proc(state: ^Tray_State, reset_retries := true) -> bool {
	_ = win.KillTimer(state.hwnd, TIMER_CRASH_RETRY)
	if state.child_process != nil {
		return true
	}

	if reset_retries {
		state.crash_retries = 0
	}
	state.intentional_stop = false
	state.has_ready_at = false
	set_last_error(state, "")

	sa := win.SECURITY_ATTRIBUTES{
		nLength        = win.DWORD(size_of(win.SECURITY_ATTRIBUTES)),
		bInheritHandle = win.TRUE,
	}

	stdin_rd, stdin_wr: win.HANDLE
	if !win.CreatePipe(&stdin_rd, &stdin_wr, &sa, 0) {
		set_last_error(state, "Failed to create server control pipe.")
		state.status = .Stopped
		tray_update_status(state)
		return false
	}
	_ = win.SetHandleInformation(stdin_wr, win.HANDLE_FLAG_INHERIT, 0)

	stdout_rd, stdout_wr: win.HANDLE
	if !win.CreatePipe(&stdout_rd, &stdout_wr, &sa, 0) {
		win.CloseHandle(stdin_rd)
		win.CloseHandle(stdin_wr)
		set_last_error(state, "Failed to create server output pipe.")
		state.status = .Stopped
		tray_update_status(state)
		return false
	}
	_ = win.SetHandleInformation(stdout_rd, win.HANDLE_FLAG_INHERIT, 0)

	cmd_str := fmt.tprintf(`"%s" --server`, state.exe_path)
	cmd_utf16 := win.utf8_to_utf16(cmd_str, context.temp_allocator)
	cmd_buf := make([]u16, len(cmd_utf16) + 1, context.temp_allocator)
	copy(cmd_buf, cmd_utf16)
	cmd_buf[len(cmd_utf16)] = 0

	cwd_w := win.utf8_to_wstring(state.exe_dir, context.temp_allocator)

	si := win.STARTUPINFOW{
		cb         = win.DWORD(size_of(win.STARTUPINFOW)),
		dwFlags    = win.STARTF_USESTDHANDLES,
		hStdInput  = stdin_rd,
		hStdOutput = stdout_wr,
		hStdError  = stdout_wr,
	}
	pi := win.PROCESS_INFORMATION{}

	created := win.CreateProcessW(
		nil,
		win.wstring(raw_data(cmd_buf)),
		nil,
		nil,
		win.TRUE,
		win.CREATE_NO_WINDOW,
		nil,
		cwd_w,
		&si,
		&pi,
	)

	win.CloseHandle(stdin_rd)
	win.CloseHandle(stdout_wr)

	if !created {
		win.CloseHandle(stdin_wr)
		win.CloseHandle(stdout_rd)
		set_last_error(state, "Failed to launch server process.")
		state.status = .Stopped
		tray_update_status(state)
		tray_show_balloon(state, "Novella", "Failed to start server process.", NIIF_ERROR)
		return false
	}

	win.CloseHandle(pi.hThread)

	if state.job != nil {
		_ = AssignProcessToJobObject(state.job, pi.hProcess)
	}

	proc_dup: win.HANDLE
	cur_proc := win.GetCurrentProcess()
	if !win.DuplicateHandle(cur_proc, pi.hProcess, cur_proc, &proc_dup, 0, win.FALSE, win.DUPLICATE_SAME_ACCESS) {
		proc_dup = nil
	}

	state.generation += 1
	state.child_process = pi.hProcess
	state.child_stdin_wr = stdin_wr
	state.status = .Starting
	tray_update_status(state)

	args := new(Server_Monitor_Args)
	args.hwnd = state.hwnd
	args.generation = state.generation
	args.stdout_rd = stdout_rd
	args.process = proc_dup

	_ = thread.create_and_start_with_poly_data(args, server_monitor_thread_proc, self_cleanup = true)
	return true
}

stop_server_child :: proc(state: ^Tray_State) {
	_ = win.KillTimer(state.hwnd, TIMER_CRASH_RETRY)
	state.intentional_stop = true
	state.generation += 1
	state.scan_in_progress = false
	state.has_ready_at = false

	if state.child_stdin_wr != nil && state.child_stdin_wr != win.INVALID_HANDLE_VALUE {
		msg := "STOP\n"
		data := transmute([]byte)msg
		written: win.DWORD = 0
		_ = win.WriteFile(state.child_stdin_wr, raw_data(data), win.DWORD(len(data)), &written, nil)
		win.CloseHandle(state.child_stdin_wr)
		state.child_stdin_wr = nil
	}

	if state.child_process != nil && state.child_process != win.INVALID_HANDLE_VALUE {
		wait_res := win.WaitForSingleObject(state.child_process, STOP_TIMEOUT_MS)
		if wait_res != win.WAIT_OBJECT_0 {
			_ = win.TerminateProcess(state.child_process, 1)
			_ = win.WaitForSingleObject(state.child_process, 1000)
		}
		win.CloseHandle(state.child_process)
		state.child_process = nil
	}

	state.status = .Stopped
	tray_update_status(state)
}

restart_server_child :: proc(state: ^Tray_State) {
	stop_server_child(state)
	_ = start_server_child(state, true)
}

standalone_scan_thread_proc :: proc(args: ^Standalone_Scan_Args) {
	defer {
		delete(args.exe_path)
		delete(args.exe_dir)
		free(args)
	}

	res := new(Standalone_Scan_Result)
	res.ok = false
	res.message = strings.clone("Library scan failed.")

	sa := win.SECURITY_ATTRIBUTES{
		nLength        = win.DWORD(size_of(win.SECURITY_ATTRIBUTES)),
		bInheritHandle = win.TRUE,
	}

	stdout_rd, stdout_wr: win.HANDLE
	if !win.CreatePipe(&stdout_rd, &stdout_wr, &sa, 0) {
		_ = win.PostMessageW(args.hwnd, WM_STANDALONE_SCAN_DONE, 0, win.LPARAM(uintptr(res)))
		return
	}
	_ = win.SetHandleInformation(stdout_rd, win.HANDLE_FLAG_INHERIT, 0)

	cmd_str := fmt.tprintf(`"%s" --scan`, args.exe_path)
	cmd_utf16 := win.utf8_to_utf16(cmd_str, context.temp_allocator)
	cmd_buf := make([]u16, len(cmd_utf16) + 1, context.temp_allocator)
	copy(cmd_buf, cmd_utf16)
	cmd_buf[len(cmd_utf16)] = 0

	cwd_w := win.utf8_to_wstring(args.exe_dir, context.temp_allocator)

	si := win.STARTUPINFOW{
		cb         = win.DWORD(size_of(win.STARTUPINFOW)),
		dwFlags    = win.STARTF_USESTDHANDLES,
		hStdOutput = stdout_wr,
		hStdError  = stdout_wr,
	}
	pi := win.PROCESS_INFORMATION{}

	created := win.CreateProcessW(
		nil,
		win.wstring(raw_data(cmd_buf)),
		nil,
		nil,
		win.TRUE,
		win.CREATE_NO_WINDOW,
		nil,
		cwd_w,
		&si,
		&pi,
	)

	win.CloseHandle(stdout_wr)

	if !created {
		win.CloseHandle(stdout_rd)
		_ = win.PostMessageW(args.hwnd, WM_STANDALONE_SCAN_DONE, 0, win.LPARAM(uintptr(res)))
		return
	}

	win.CloseHandle(pi.hThread)
	if args.job != nil {
		_ = AssignProcessToJobObject(args.job, pi.hProcess)
	}

	out_sb := strings.builder_make()
	defer strings.builder_destroy(&out_sb)

	buf: [256]byte
	for {
		bytes_read: win.DWORD = 0
		ok := win.ReadFile(stdout_rd, &buf[0], win.DWORD(len(buf)), &bytes_read, nil)
		if !ok || bytes_read == 0 {
			break
		}
		strings.write_bytes(&out_sb, buf[:bytes_read])
	}

	win.CloseHandle(stdout_rd)
	_ = win.WaitForSingleObject(pi.hProcess, win.INFINITE)
	win.CloseHandle(pi.hProcess)

	it := strings.to_string(out_sb)
	for raw_line in strings.split_lines_iterator(&it) {
		line := strings.trim_space(raw_line)
		if strings.has_prefix(line, "SCAN_OK ") {
			delete(res.message)
			res.ok = true
			res.message = fmt.aprintf("Library scan complete: %s volume(s) added.", strings.trim_space(line[8:]))
			break
		}
		if strings.has_prefix(line, "SCAN_ERR ") {
			delete(res.message)
			res.ok = false
			res.message = fmt.aprintf("Library scan failed: %s", strings.trim_space(line[9:]))
			break
		}
	}

	if !win.PostMessageW(args.hwnd, WM_STANDALONE_SCAN_DONE, 0, win.LPARAM(uintptr(res))) {
		delete(res.message)
		free(res)
	}
}

trigger_library_scan :: proc(state: ^Tray_State) {
	if state.scan_in_progress {
		return
	}
	state.scan_in_progress = true

	if state.status == .Running && state.child_stdin_wr != nil && state.child_stdin_wr != win.INVALID_HANDLE_VALUE {
		msg := "SCAN\n"
		data := transmute([]byte)msg
		written: win.DWORD = 0
		ok := win.WriteFile(state.child_stdin_wr, raw_data(data), win.DWORD(len(data)), &written, nil)
		if !ok {
			state.scan_in_progress = false
			tray_show_balloon(state, "Novella", "Failed to send scan request to server.", NIIF_ERROR)
		}
		return
	}

	args := new(Standalone_Scan_Args)
	args.hwnd = state.hwnd
	args.exe_path = strings.clone(state.exe_path)
	args.exe_dir = strings.clone(state.exe_dir)
	args.job = state.job

	t := thread.create_and_start_with_poly_data(args, standalone_scan_thread_proc, self_cleanup = true)
	if t == nil {
		state.scan_in_progress = false
		delete(args.exe_path)
		delete(args.exe_dir)
		free(args)
	}
}

open_website :: proc(state: ^Tray_State) {
	if state.status != .Running {
		return
	}
	url := fmt.tprintf("http://localhost:%d", state.cfg.port)
	_ = win.ShellExecuteW(
		nil,
		win.utf8_to_wstring("open", context.temp_allocator),
		win.utf8_to_wstring(url, context.temp_allocator),
		nil,
		nil,
		win.SW_SHOWNORMAL,
	)
}

open_library_folder :: proc(state: ^Tray_State) {
	lib_dir := resolve_path_from_base(state.exe_dir, state.cfg.library_dir, context.temp_allocator)
	_ = os.make_directory_all(lib_dir)
	_ = win.ShellExecuteW(
		nil,
		nil,
		win.utf8_to_wstring(lib_dir, context.temp_allocator),
		nil,
		nil,
		win.SW_SHOWNORMAL,
	)
}

open_log_file :: proc(state: ^Tray_State) {
	if !os.exists(state.log_path) {
		f, err := os.open(state.log_path, os.O_WRONLY | os.O_CREATE | os.O_APPEND)
		if err == nil {
			os.close(f)
		}
	}
	_ = win.ShellExecuteW(
		nil,
		win.utf8_to_wstring("open", context.temp_allocator),
		win.utf8_to_wstring(state.log_path, context.temp_allocator),
		nil,
		nil,
		win.SW_SHOWNORMAL,
	)
}

handle_server_event :: proc(state: ^Tray_State, ev: ^Server_Event) {
	defer {
		delete(ev.message)
		free(ev)
	}

	if ev.generation != state.generation {
		return
	}

	switch ev.kind {
	case .Ready:
		state.status = .Running
		state.ready_at = time.now()
		state.has_ready_at = true
		set_last_error(state, "")
		tray_update_status(state)
	case .Error_Line:
		set_last_error(state, ev.message)
	case .Scan_Ok:
		state.scan_in_progress = false
		msg := fmt.tprintf("Library scan complete: %s volume(s) added.", ev.message)
		tray_show_balloon(state, "Novella", msg, NIIF_INFO)
	case .Scan_Err:
		state.scan_in_progress = false
		msg := fmt.tprintf("Library scan failed: %s", ev.message)
		tray_show_balloon(state, "Novella", msg, NIIF_ERROR)
	case .Exited:
		state.scan_in_progress = false
		cleanup_server_handles(state)

		if state.intentional_stop || state.quitting {
			state.status = .Stopped
			tray_update_status(state)
			return
		}

		if state.has_ready_at && time.since(state.ready_at) >= STABLE_UPTIME_SECS * time.Second {
			state.crash_retries = 0
		}
		state.has_ready_at = false

		if state.crash_retries < MAX_CRASH_RETRIES {
			state.crash_retries += 1
			state.status = .Retrying
			tray_update_status(state)
			_ = win.SetTimer(state.hwnd, TIMER_CRASH_RETRY, CRASH_RETRY_DELAY_MS, nil)
			return
		}

		state.status = .Stopped
		tray_update_status(state)
		err_msg := state.last_error
		if len(err_msg) == 0 {
			err_msg = fmt.tprintf("Server exited unexpectedly (code %d). Check novella.log.", ev.exit_code)
		} else {
			err_msg = fmt.tprintf("%s (Check novella.log)", err_msg)
		}
		tray_show_balloon(state, "Novella Server Error", err_msg, NIIF_ERROR)
	}
}

handle_standalone_scan_done :: proc(state: ^Tray_State, res: ^Standalone_Scan_Result) {
	defer {
		delete(res.message)
		free(res)
	}
	state.scan_in_progress = false
	flags: win.DWORD = NIIF_INFO if res.ok else NIIF_ERROR
	tray_show_balloon(state, "Novella", res.message, flags)
}

show_tray_context_menu :: proc(state: ^Tray_State) {
	menu := win.CreatePopupMenu()
	if menu == nil {
		return
	}
	defer win.DestroyMenu(menu)

	status_label := "Server: Stopped"
	switch state.status {
	case .Running:
		status_label = fmt.tprintf("Server: Running (port %d)", state.cfg.port)
	case .Starting:
		status_label = fmt.tprintf("Server: Starting (port %d)...", state.cfg.port)
	case .Retrying:
		status_label = fmt.tprintf("Server: Restarting (%d/%d)...", state.crash_retries, MAX_CRASH_RETRIES)
	case .Stopped:
		status_label = "Server: Stopped"
	}

	_ = win.AppendMenuW(menu, win.MF_STRING | win.MF_GRAYED, IDM_STATUS, win.utf8_to_wstring(status_label, context.temp_allocator))
	_ = win.AppendMenuW(menu, win.MF_SEPARATOR, 0, nil)

	open_web_flags: win.UINT = win.MF_STRING if state.status == .Running else (win.MF_STRING | win.MF_GRAYED)
	_ = win.AppendMenuW(menu, open_web_flags, IDM_OPEN_WEBSITE, win.utf8_to_wstring("Open Website", context.temp_allocator))
	_ = win.AppendMenuW(menu, win.MF_STRING, IDM_OPEN_LIBRARY, win.utf8_to_wstring("Open Library Folder", context.temp_allocator))

	scan_label := "Scanning Library..." if state.scan_in_progress else "Scan Library"
	scan_flags: win.UINT = (win.MF_STRING | win.MF_GRAYED) if state.scan_in_progress else win.MF_STRING
	_ = win.AppendMenuW(menu, scan_flags, IDM_SCAN_LIBRARY, win.utf8_to_wstring(scan_label, context.temp_allocator))

	_ = win.AppendMenuW(menu, win.MF_SEPARATOR, 0, nil)

	if state.status == .Stopped {
		_ = win.AppendMenuW(menu, win.MF_STRING, IDM_START_SERVER, win.utf8_to_wstring("Start Server", context.temp_allocator))
		_ = win.AppendMenuW(menu, win.MF_STRING | win.MF_GRAYED, IDM_RESTART_SERVER, win.utf8_to_wstring("Restart Server", context.temp_allocator))
	} else {
		_ = win.AppendMenuW(menu, win.MF_STRING, IDM_STOP_SERVER, win.utf8_to_wstring("Stop Server", context.temp_allocator))
		_ = win.AppendMenuW(menu, win.MF_STRING, IDM_RESTART_SERVER, win.utf8_to_wstring("Restart Server", context.temp_allocator))
	}

	_ = win.AppendMenuW(menu, win.MF_SEPARATOR, 0, nil)
	_ = win.AppendMenuW(menu, win.MF_STRING, IDM_PROPERTIES, win.utf8_to_wstring("Properties...", context.temp_allocator))
	_ = win.AppendMenuW(menu, win.MF_STRING, IDM_OPEN_LOG, win.utf8_to_wstring("Open Log File", context.temp_allocator))
	_ = win.AppendMenuW(menu, win.MF_SEPARATOR, 0, nil)
	_ = win.AppendMenuW(menu, win.MF_STRING, IDM_QUIT, win.utf8_to_wstring("Quit", context.temp_allocator))

	pt: win.POINT
	_ = win.GetCursorPos(&pt)
	_ = win.SetForegroundWindow(state.hwnd)
	_ = win.TrackPopupMenu(menu, win.TPM_RIGHTBUTTON | win.TPM_BOTTOMALIGN | win.TPM_LEFTALIGN, pt.x, pt.y, 0, state.hwnd, nil)
	_ = win.PostMessageW(state.hwnd, win.WM_NULL, 0, 0)
}

tray_apply_new_config :: proc(state: ^Tray_State, new_cfg: Config) {
	changed := !server_config_equal(state.cfg, new_cfg)
	destroy_config(&state.cfg)
	state.cfg = clone_config(new_cfg)
	tray_update_status(state)
	if changed && state.status != .Stopped {
		restart_server_child(state)
	}
}

tray_wnd_proc :: proc "system" (hwnd: win.HWND, msg: win.UINT, wparam: win.WPARAM, lparam: win.LPARAM) -> win.LRESULT {
	context = runtime.default_context()

	state := g_tray_state
	if state == nil {
		return win.DefWindowProcW(hwnd, msg, wparam, lparam)
	}

	if msg == state.wm_taskbar_created && state.wm_taskbar_created != 0 {
		tray_add_icon(state)
		return 0
	}

	if msg == state.wm_activate && state.wm_activate != 0 {
		if state.status == .Running {
			tray_show_balloon(state, "Novella", fmt.tprintf("Novella is already running on port %d.", state.cfg.port), NIIF_INFO)
		} else {
			tray_show_balloon(state, "Novella", "Novella is already running in the system tray.", NIIF_INFO)
		}
		return 0
	}

	switch msg {
	case WM_TRAY_ICON:
		ev := win.UINT(lparam & 0xFFFF)
		switch ev {
		case win.WM_LBUTTONDBLCLK:
			open_website(state)
		case win.WM_RBUTTONUP, win.WM_CONTEXTMENU:
			show_tray_context_menu(state)
		}
		return 0

	case WM_SERVER_EVENT:
		ev := (^Server_Event)(uintptr(lparam))
		if ev != nil {
			handle_server_event(state, ev)
		}
		return 0

	case WM_STANDALONE_SCAN_DONE:
		res := (^Standalone_Scan_Result)(uintptr(lparam))
		if res != nil {
			handle_standalone_scan_done(state, res)
		}
		return 0

	case win.WM_TIMER:
		if wparam == TIMER_CRASH_RETRY {
			_ = win.KillTimer(hwnd, TIMER_CRASH_RETRY)
			if !state.intentional_stop && !state.quitting && state.child_process == nil {
				_ = start_server_child(state, false)
			}
		}
		return 0

	case win.WM_COMMAND:
		cmd := win.LOWORD(win.DWORD(wparam))
		switch cmd {
		case IDM_OPEN_WEBSITE:
			open_website(state)
		case IDM_OPEN_LIBRARY:
			open_library_folder(state)
		case IDM_SCAN_LIBRARY:
			trigger_library_scan(state)
		case IDM_START_SERVER:
			_ = start_server_child(state, true)
		case IDM_STOP_SERVER:
			stop_server_child(state)
		case IDM_RESTART_SERVER:
			restart_server_child(state)
		case IDM_PROPERTIES:
			open_properties_dialog(state)
		case IDM_OPEN_LOG:
			open_log_file(state)
		case IDM_QUIT:
			state.quitting = true
			if state.props_hwnd != nil && win.IsWindow(state.props_hwnd) {
				_ = win.DestroyWindow(state.props_hwnd)
			}
			stop_server_child(state)
			tray_remove_icon(state)
			_ = win.DestroyWindow(hwnd)
		}
		return 0

	case win.WM_QUERYENDSESSION:
		return 1

	case win.WM_ENDSESSION:
		if wparam != 0 {
			state.quitting = true
			stop_server_child(state)
			tray_remove_icon(state)
		}
		return 0

	case win.WM_CLOSE:
		state.quitting = true
		if state.props_hwnd != nil && win.IsWindow(state.props_hwnd) {
			_ = win.DestroyWindow(state.props_hwnd)
		}
		stop_server_child(state)
		tray_remove_icon(state)
		_ = win.DestroyWindow(hwnd)
		return 0

	case win.WM_DESTROY:
		win.PostQuitMessage(0)
		return 0
	}

	return win.DefWindowProcW(hwnd, msg, wparam, lparam)
}

run_tray_app :: proc() {
	_ = win.CoInitializeEx(nil, .APARTMENTTHREADED)
	defer win.CoUninitialize()

	class_name_w := win.utf8_to_wstring(TRAY_WINDOW_CLASS)
	defer delete(class_name_w)
	activate_msg := win.RegisterWindowMessageW(win.utf8_to_wstring(TRAY_ACTIVATE_MSG_NAME, context.temp_allocator))

	mutex_handle := CreateMutexW(nil, win.FALSE, win.utf8_to_wstring(TRAY_MUTEX_NAME, context.temp_allocator))
	if mutex_handle != nil {
		if win.GetLastError() == win.ERROR_ALREADY_EXISTS {
			existing := win.FindWindowW(class_name_w, nil)
			if existing != nil && activate_msg != 0 {
				_ = win.PostMessageW(existing, activate_msg, 0, 0)
			}
			win.CloseHandle(mutex_handle)
			return
		}
	}
	defer if mutex_handle != nil {
		win.CloseHandle(mutex_handle)
	}

	exe_path, has_exe := get_exe_path()
	if !has_exe {
		return
	}
	defer delete(exe_path)

	exe_dir, has_dir := get_exe_dir()
	if !has_dir {
		exe_dir = strings.clone(".")
	}
	defer delete(exe_dir)
	_ = os.change_directory(exe_dir)

	cfg_path := config_file_path(exe_dir)
	defer delete(cfg_path)
	log_path := log_file_path(exe_dir)
	defer delete(log_path)

	cfg, loaded := load_config(cfg_path)
	if !loaded {
		_ = save_config(cfg_path, cfg)
	}

	hinstance := win.HINSTANCE(win.GetModuleHandleW(nil))
	app_icon, owns_icon := load_app_icon(hinstance, exe_dir, win.GetSystemMetrics(win.SM_CXICON), win.GetSystemMetrics(win.SM_CYICON))
	app_icon_small, owns_icon_small := load_app_icon(hinstance, exe_dir, win.GetSystemMetrics(win.SM_CXSMICON), win.GetSystemMetrics(win.SM_CYSMICON))

	wc := win.WNDCLASSEXW{
		cbSize        = win.UINT(size_of(win.WNDCLASSEXW)),
		lpfnWndProc   = tray_wnd_proc,
		hInstance     = hinstance,
		hIcon         = app_icon,
		hIconSm       = app_icon_small,
		lpszClassName = class_name_w,
	}
	if win.RegisterClassExW(&wc) == 0 {
		if owns_icon && app_icon != nil {
			_ = win.DestroyIcon(app_icon)
		}
		if owns_icon_small && app_icon_small != nil {
			_ = win.DestroyIcon(app_icon_small)
		}
		destroy_config(&cfg)
		return
	}

	base_tray_icon := app_icon_small if app_icon_small != nil else app_icon
	tray_icon_online, owns_tray_online := create_badged_tray_icon(base_tray_icon, TRAY_DOT_ONLINE_R, TRAY_DOT_ONLINE_G, TRAY_DOT_ONLINE_B)
	if tray_icon_online == nil {
		tray_icon_online = base_tray_icon
		owns_tray_online = false
	}
	tray_icon_offline, owns_tray_offline := create_badged_tray_icon(base_tray_icon, TRAY_DOT_OFFLINE_R, TRAY_DOT_OFFLINE_G, TRAY_DOT_OFFLINE_B)
	if tray_icon_offline == nil {
		tray_icon_offline = base_tray_icon
		owns_tray_offline = false
	}

	state := Tray_State{
		hinstance              = hinstance,
		icon                   = app_icon,
		icon_small             = app_icon_small,
		owns_icon              = owns_icon,
		owns_icon_small        = owns_icon_small,
		tray_icon_online       = tray_icon_online,
		tray_icon_offline      = tray_icon_offline,
		owns_tray_icon_online  = owns_tray_online,
		owns_tray_icon_offline = owns_tray_offline,
		job                    = create_kill_on_close_job(),
		wm_taskbar_created     = win.RegisterWindowMessageW(win.utf8_to_wstring("TaskbarCreated", context.temp_allocator)),
		wm_activate            = activate_msg,
		exe_path               = exe_path,
		exe_dir                = exe_dir,
		cfg_path               = cfg_path,
		log_path               = log_path,
		cfg                    = cfg,
		status                 = .Stopped,
	}
	g_tray_state = &state
	defer {
		stop_server_child(&state)
		tray_remove_icon(&state)
		if state.job != nil {
			win.CloseHandle(state.job)
		}
		if state.owns_tray_icon_online && state.tray_icon_online != nil {
			_ = win.DestroyIcon(state.tray_icon_online)
		}
		if state.owns_tray_icon_offline && state.tray_icon_offline != nil {
			_ = win.DestroyIcon(state.tray_icon_offline)
		}
		if state.owns_icon && state.icon != nil {
			_ = win.DestroyIcon(state.icon)
		}
		if state.owns_icon_small && state.icon_small != nil {
			_ = win.DestroyIcon(state.icon_small)
		}
		delete(state.last_error)
		destroy_config(&state.cfg)
		g_tray_state = nil
	}

	hwnd := win.CreateWindowExW(
		0,
		class_name_w,
		win.utf8_to_wstring("Novella", context.temp_allocator),
		0,
		0,
		0,
		0,
		0,
		nil,
		nil,
		hinstance,
		nil,
	)
	if hwnd == nil {
		return
	}
	state.hwnd = hwnd

	tray_add_icon(&state)
	_ = start_server_child(&state, true)

	msg: win.MSG
	for win.GetMessageW(&msg, nil, 0, 0) > 0 {
		if state.props_hwnd != nil && win.IsWindow(state.props_hwnd) {
			if win.IsDialogMessageW(state.props_hwnd, &msg) {
				continue
			}
		}
		win.TranslateMessage(&msg)
		win.DispatchMessageW(&msg)
		free_all(context.temp_allocator)
	}
}
