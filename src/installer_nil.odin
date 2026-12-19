#+build !windows
package main

_should_run_installer :: proc(force_install: bool) -> bool {
	return false
}

_run_installer :: proc() -> Installer_Action {
	return .Run_Portable
}

_run_uninstaller :: proc(quiet: bool) {
}
