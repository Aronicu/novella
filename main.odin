package main

import "core:fmt"
import "core:log"
import "core:terminal"
import "core:strings"
import http "core:http/server"

sse_patch_elements :: proc(sb: ^strings.Builder, html: string) {
	strings.write_string(sb, "event: datastar-patch-elements\n")
	it := html
	for line in strings.split_lines_iterator(&it) {
		strings.write_string(sb, "data: elements ")
		strings.write_string(sb, line)
		strings.write_string(sb, "\n")
	}
	strings.write_byte(sb, '\n')
}

sse_patch_signals :: proc(sb: ^strings.Builder, json_payload: string) {
	strings.write_string(sb, "event: datastar-patch-signals\n")
	strings.write_string(sb, "data: signals ")
	strings.write_string(sb, json_payload)
	strings.write_string(sb, "\n\n")
}

main :: proc() {
	context.logger = log.create_console_logger(opt = {.Level, .Terminal_Color})
	defer log.destroy_console_logger(context.logger)

	r := http.router_make()
	defer http.router_destroy(r)

	http.route_get(&r, "/", proc(ctx: ^http.Ctx) {
		http.respond_html(ctx, #load("views/index.html"))
	})

	fmt.println("Listening on http://127.0.0.1:3000")
	s := http.server_make({
		handlers = {http.logged, http.router(&r)},
		port     = 3000,
	})

	terminal.set_termination_handler(proc "contextless" (server: rawptr) -> bool {
		return http.shutdown_async((^http.Server)(server))
	}, rawptr(&s))
	defer terminal.set_termination_handler(nil, nil)

	err := http.listen_and_serve(&s)
	fmt.assertf(err == nil, "server error: %v", err)
}
