package main

import "core:fmt"
import "core:strings"

MAX_CRASH_RETRIES :: 3
CRASH_RETRY_DELAY_MS :: 1500
STABLE_UPTIME_SECS :: 15
STOP_TIMEOUT_MS :: 3000

TRAY_DOT_ONLINE_R :: 38
TRAY_DOT_ONLINE_G :: 154
TRAY_DOT_ONLINE_B :: 255
TRAY_DOT_OFFLINE_R :: 249
TRAY_DOT_OFFLINE_G :: 115
TRAY_DOT_OFFLINE_B :: 22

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

Standalone_Scan_Result :: struct {
	ok:      bool,
	message: string,
}

tray_version_label :: proc(version := NOVELLA_VERSION) -> string {
	return fmt.tprintf("Novella %s", version)
}

tray_tooltip_text :: proc(status: Server_Status, port: int, crash_retries: int, version := NOVELLA_VERSION) -> string {
	switch status {
	case .Running:
		return fmt.tprintf("Novella (%s) - Running (port %d)", version, port)
	case .Starting:
		return fmt.tprintf("Novella (%s) - Starting (port %d)...", version, port)
	case .Retrying:
		return fmt.tprintf("Novella (%s) - Restarting (%d/%d)...", version, crash_retries, MAX_CRASH_RETRIES)
	case .Stopped:
		return fmt.tprintf("Novella (%s) - Stopped", version)
	}
	return fmt.tprintf("Novella (%s)", version)
}

tray_status_label :: proc(status: Server_Status, port: int, crash_retries: int) -> string {
	switch status {
	case .Running:
		return fmt.tprintf("Server: Running (port %d)", port)
	case .Starting:
		return fmt.tprintf("Server: Starting (port %d)...", port)
	case .Retrying:
		return fmt.tprintf("Server: Restarting (%d/%d)...", crash_retries, MAX_CRASH_RETRIES)
	case .Stopped:
		return "Server: Stopped"
	}
	return "Server: Stopped"
}

parse_server_ipc_line :: proc(line: string) -> (kind: Server_Event_Kind, message: string, ok: bool) {
	trimmed := strings.trim_space(line)
	if trimmed == "READY" {
		return .Ready, "", true
	}
	if strings.has_prefix(trimmed, "ERR ") {
		return .Error_Line, strings.trim_space(trimmed[4:]), true
	}
	if strings.has_prefix(trimmed, "SCAN_OK ") {
		return .Scan_Ok, strings.trim_space(trimmed[8:]), true
	}
	if strings.has_prefix(trimmed, "SCAN_ERR ") {
		return .Scan_Err, strings.trim_space(trimmed[9:]), true
	}
	return .Ready, "", false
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

run_tray_app :: proc() {
	_run_tray_app()
}
