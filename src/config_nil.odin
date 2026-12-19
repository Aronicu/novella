#+build !windows
package main

_is_startup_enabled :: proc() -> bool {
	return false
}

_set_startup_enabled :: proc(enabled: bool, exe_path: string) -> bool {
	return false
}
