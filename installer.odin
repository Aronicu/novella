package main

import "core:fmt"
import "core:strings"

APP_NAME :: "Novella"
APP_PUBLISHER :: "Novella"
APP_VERSION :: NOVELLA_VERSION
APP_EXE_NAME :: "novella.exe"
APP_SHORTCUT_NAME :: "Novella.lnk"
APP_DESCRIPTION :: "Novella Light Novel Server"

Installer_Action :: enum {
	Installed,
	Run_Portable,
	Cancelled,
}

normalize_windows_path :: proc(path: string, allocator := context.temp_allocator) -> string {
	trimmed := strings.trim_space(path)
	if len(trimmed) == 0 {
		return strings.clone("", allocator)
	}

	sb := strings.builder_make(allocator)
	is_unc := len(trimmed) >= 2 && (trimmed[0] == '\\' || trimmed[0] == '/') && (trimmed[1] == '\\' || trimmed[1] == '/')
	start_idx := 0
	if is_unc {
		strings.write_string(&sb, "\\\\")
		start_idx = 2
	}

	prev_sep := is_unc
	for i := start_idx; i < len(trimmed); i += 1 {
		c := trimmed[i]
		if c == '/' || c == '\\' {
			if !prev_sep {
				strings.write_byte(&sb, '\\')
				prev_sep = true
			}
		} else {
			strings.write_byte(&sb, c)
			prev_sep = false
		}
	}

	res := strings.to_string(sb)
	for len(res) > 1 && res[len(res) - 1] == '\\' {
		if len(res) == 3 && res[1] == ':' {
			break
		}
		if is_unc && len(res) == 2 {
			break
		}
		res = res[:len(res) - 1]
	}

	out := strings.clone(res, allocator)
	strings.builder_destroy(&sb)
	return out
}

paths_equal_windows :: proc(a: string, b: string) -> bool {
	na := normalize_windows_path(a, context.temp_allocator)
	nb := normalize_windows_path(b, context.temp_allocator)
	if len(na) == 0 || len(nb) == 0 {
		return false
	}
	return strings.equal_fold(na, nb)
}

is_running_from_install_dir :: proc(exe_dir: string, install_dir: string) -> bool {
	return paths_equal_windows(exe_dir, install_dir)
}

build_install_exe_path :: proc(install_dir: string, allocator := context.allocator) -> string {
	norm := normalize_windows_path(install_dir, context.temp_allocator)
	return fmt.aprintf("%s\\%s", norm, APP_EXE_NAME, allocator = allocator)
}

build_uninstall_command :: proc(installed_exe_path: string, quiet := false, allocator := context.allocator) -> string {
	norm := normalize_windows_path(installed_exe_path, context.temp_allocator)
	if quiet {
		return fmt.aprintf(`"%s" --uninstall --quiet`, norm, allocator = allocator)
	}
	return fmt.aprintf(`"%s" --uninstall`, norm, allocator = allocator)
}

build_self_delete_cmd :: proc(exe_path: string, install_dir: string, remove_data: bool, allocator := context.allocator) -> string {
	norm_exe := normalize_windows_path(exe_path, context.temp_allocator)
	norm_dir := normalize_windows_path(install_dir, context.temp_allocator)
	if remove_data {
		return fmt.aprintf(
			`cmd.exe /c ping 127.0.0.1 -n 2 >nul & del /f /q "%s" >nul 2>&1 & if exist "%s" (ping 127.0.0.1 -n 3 >nul & del /f /q "%s" >nul 2>&1) & rmdir /s /q "%s" >nul 2>&1`,
			norm_exe,
			norm_exe,
			norm_exe,
			norm_dir,
			allocator = allocator,
		)
	}
	return fmt.aprintf(
		`cmd.exe /c ping 127.0.0.1 -n 2 >nul & del /f /q "%s" >nul 2>&1 & if exist "%s" (ping 127.0.0.1 -n 3 >nul & del /f /q "%s" >nul 2>&1) & rmdir "%s" >nul 2>&1`,
		norm_exe,
		norm_exe,
		norm_exe,
		norm_dir,
		allocator = allocator,
	)
}

should_run_installer :: proc(force_install: bool) -> bool {
	return _should_run_installer(force_install)
}

run_installer :: proc() -> Installer_Action {
	return _run_installer()
}

run_uninstaller :: proc(quiet: bool) {
	_run_uninstaller(quiet)
}
