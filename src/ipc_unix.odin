#+build linux, darwin, freebsd, openbsd, netbsd
package main

import "core:os"

_ipc_write_stdout :: proc(data: []byte) {
	_, _ = os.write(os.stdout, data)
}

_ipc_read_stdin :: proc(buf: []byte) -> (n: int, ok: bool) {
	bytes_read, err := os.read(os.stdin, buf)
	if err != nil || bytes_read <= 0 {
		return 0, false
	}
	return bytes_read, true
}

_ipc_stdin_is_pipe :: proc() -> bool {
	fi, err := os.fstat(os.stdin, context.temp_allocator)
	if err != nil {
		return false
	}
	return fi.type == .Named_Pipe
}
