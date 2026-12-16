#+build !windows
#+build !linux
#+build !darwin
#+build !freebsd
#+build !openbsd
#+build !netbsd
package main

_ipc_write_stdout :: proc(data: []byte) {
}

_ipc_read_stdin :: proc(buf: []byte) -> (n: int, ok: bool) {
	return 0, false
}

_ipc_stdin_is_pipe :: proc() -> bool {
	return false
}
