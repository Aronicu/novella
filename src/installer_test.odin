package main

import "core:strings"
import "core:testing"

@(test)
test_embedded_static_assets :: proc(t: ^testing.T) {
	expected := [?]string{
		"/admin_upload.js",
		"/cover-fallback.png",
		"/icon.ico",
		"/icon.png",
		"/logo.png",
		"/reader.js",
		"/style.css",
		"/theme-init.js",
		"/theme.js",
	}

	for route in expected {
		name, data, ok := lookup_embedded_static_asset(route)
		testing.expect(t, ok)
		testing.expect(t, len(name) > 0)
		testing.expect(t, len(data) > 0)
	}

	_, _, bad1 := lookup_embedded_static_asset("/covers/test.jpg")
	testing.expect(t, !bad1)

	_, _, bad2 := lookup_embedded_static_asset("/../main.odin")
	testing.expect(t, !bad2)

	_, _, bad3 := lookup_embedded_static_asset("/")
	testing.expect(t, !bad3)

	_, _, bad4 := lookup_embedded_static_asset("")
	testing.expect(t, !bad4)
}

@(test)
test_extract_cover_route_path :: proc(t: ^testing.T) {
	p1, ok1 := extract_cover_route_path("/covers/abc123.jpg")
	testing.expect(t, ok1)
	testing.expect_value(t, p1, "/abc123.jpg")

	_, ok2 := extract_cover_route_path("/style.css")
	testing.expect(t, !ok2)

	_, ok3 := extract_cover_route_path("/covers")
	testing.expect(t, !ok3)
}

@(test)
test_normalize_and_compare_windows_paths :: proc(t: ^testing.T) {
	n1 := normalize_windows_path("C:/Users/Test/AppData/Local/Novella/", context.allocator)
	defer delete(n1)
	testing.expect_value(t, n1, `C:\Users\Test\AppData\Local\Novella`)

	n2 := normalize_windows_path(`  C:\\Users\\Test\\AppData\\Local\\Novella\\\  `, context.allocator)
	defer delete(n2)
	testing.expect_value(t, n2, `C:\Users\Test\AppData\Local\Novella`)

	n3 := normalize_windows_path("C:/", context.allocator)
	defer delete(n3)
	testing.expect_value(t, n3, `C:\`)

	n4 := normalize_windows_path(`\\server\share\Novella\`, context.allocator)
	defer delete(n4)
	testing.expect_value(t, n4, `\\server\share\Novella`)

	testing.expect(t, paths_equal_windows(`C:\Users\Alice\AppData\Local\Novella`, `c:/users/alice/appdata/local/novella/`))
	testing.expect(t, !paths_equal_windows(`C:\Users\Alice\Downloads`, `C:\Users\Alice\AppData\Local\Novella`))
	testing.expect(t, !paths_equal_windows("", `C:\Users\Alice\AppData\Local\Novella`))

	testing.expect(t, is_running_from_install_dir(`c:\users\alice\appdata\local\novella\`, `C:\Users\Alice\AppData\Local\Novella`))
	testing.expect(t, !is_running_from_install_dir(`C:\Users\Alice\Downloads`, `C:\Users\Alice\AppData\Local\Novella`))
}

@(test)
test_installer_command_builders :: proc(t: ^testing.T) {
	exe_path := build_install_exe_path(`C:/Users/Alice/AppData/Local/Novella/`)
	defer delete(exe_path)
	testing.expect_value(t, exe_path, `C:\Users\Alice\AppData\Local\Novella\novella.exe`)

	uninst := build_uninstall_command(exe_path, false)
	defer delete(uninst)
	testing.expect_value(t, uninst, `"C:\Users\Alice\AppData\Local\Novella\novella.exe" --uninstall`)

	uninst_quiet := build_uninstall_command(exe_path, true)
	defer delete(uninst_quiet)
	testing.expect_value(t, uninst_quiet, `"C:\Users\Alice\AppData\Local\Novella\novella.exe" --uninstall --quiet`)

	del_keep := build_self_delete_cmd(exe_path, `C:\Users\Alice\AppData\Local\Novella`, false)
	defer delete(del_keep)
	testing.expect(t, strings.contains(del_keep, `del /f /q "C:\Users\Alice\AppData\Local\Novella\novella.exe"`))
	testing.expect(t, strings.contains(del_keep, `rmdir "C:\Users\Alice\AppData\Local\Novella"`))
	testing.expect(t, !strings.contains(del_keep, `rmdir /s /q`))

	del_all := build_self_delete_cmd(exe_path, `C:\Users\Alice\AppData\Local\Novella`, true)
	defer delete(del_all)
	testing.expect(t, strings.contains(del_all, `rmdir /s /q "C:\Users\Alice\AppData\Local\Novella"`))
}
