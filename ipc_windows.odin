#+build windows
package main

import win "core:sys/windows"

_ipc_write_stdout :: proc(data: []byte) {
	h_out := win.GetStdHandle(win.STD_OUTPUT_HANDLE)
	if h_out == nil || h_out == win.INVALID_HANDLE_VALUE {
		return
	}
	written: win.DWORD = 0
	_ = win.WriteFile(h_out, raw_data(data), win.DWORD(len(data)), &written, nil)
}

_ipc_read_stdin :: proc(buf: []byte) -> (n: int, ok: bool) {
	h_in := win.GetStdHandle(win.STD_INPUT_HANDLE)
	if h_in == nil || h_in == win.INVALID_HANDLE_VALUE {
		return 0, false
	}
	bytes_read: win.DWORD = 0
	read_ok := win.ReadFile(h_in, raw_data(buf), win.DWORD(len(buf)), &bytes_read, nil)
	if !read_ok || bytes_read == 0 {
		return 0, false
	}
	return int(bytes_read), true
}

_ipc_stdin_is_pipe :: proc() -> bool {
	h_in := win.GetStdHandle(win.STD_INPUT_HANDLE)
	return h_in != nil && h_in != win.INVALID_HANDLE_VALUE && win.GetFileType(h_in) == win.FILE_TYPE_PIPE
}
