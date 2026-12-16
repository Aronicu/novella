package main

import "core:fmt"
import "core:log"
import "core:strings"
import "core:sync"
import "core:thread"
import http "core:http/server"

Server_Control_Ctx :: struct {
	server:   ^http.Server,
	app:      ^App,
	logger:   log.Logger,
	out_lock: ^sync.Mutex,
}

ipc_write_line :: proc(line: string, out_lock: ^sync.Mutex = nil) {
	if out_lock != nil {
		sync.mutex_lock(out_lock)
		defer sync.mutex_unlock(out_lock)
	}
	msg := fmt.tprintf("%s\n", line)
	_ipc_write_stdout(transmute([]byte)msg)
}

server_control_thread_proc :: proc(ctl: ^Server_Control_Ctx) {
	context.logger = ctl.logger
	if !_ipc_stdin_is_pipe() {
		return
	}

	line_buf := strings.builder_make()
	defer strings.builder_destroy(&line_buf)

	read_buf: [256]byte
	for {
		bytes_read, ok := _ipc_read_stdin(read_buf[:])
		if !ok || bytes_read == 0 {
			log.info("control pipe closed, shutting down server")
			http.shutdown(ctl.server)
			return
		}

		for i in 0 ..< bytes_read {
			b := read_buf[i]
			if b == '\r' {
				continue
			}
			if b == '\n' {
				cmd := strings.trim_space(strings.to_string(line_buf))
				if cmd == "STOP" {
					log.info("received stop command, shutting down server")
					http.shutdown(ctl.server)
					return
				}
				if cmd == "SCAN" {
					sync.mutex_lock(&ctl.app.mutex)
					added, scan_err := scan_library(ctl.app.db, ctl.app.library_dir, ctl.app.covers_dir)
					sync.mutex_unlock(&ctl.app.mutex)
					if scan_err != nil {
						log.errorf("tray scan failed: %v", scan_err)
						ipc_write_line(fmt.tprintf("SCAN_ERR %v", scan_err), ctl.out_lock)
					} else {
						log.infof("tray scan complete: %d volume(s) added", added)
						ipc_write_line(fmt.tprintf("SCAN_OK %d", added), ctl.out_lock)
					}
				}
				strings.builder_reset(&line_buf)
				free_all(context.temp_allocator)
			} else {
				strings.write_byte(&line_buf, b)
			}
		}
	}
}

start_server_control_thread :: proc(ctl: ^Server_Control_Ctx) {
	if _ipc_stdin_is_pipe() {
		_ = thread.create_and_start_with_poly_data(ctl, server_control_thread_proc, self_cleanup = true)
	}
}
