#+build windows
package main

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import win "core:sys/windows"

INSTALLER_WINDOW_CLASS :: "NovellaInstallerWindowClass"
UNINSTALLER_WINDOW_CLASS :: "NovellaUninstallerWindowClass"
UNINSTALL_REG_SUBKEY :: "Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\Novella"

IDC_INST_LOCATION :: 3001
IDC_INST_STARTMENU :: 3002
IDC_INST_DESKTOP :: 3003
IDC_INST_LAUNCH :: 3004
IDC_INST_PORTABLE :: 3005

IDC_UNINST_DATA :: 3101

foreign import advapi32_installer "system:Advapi32.lib"

@(default_calling_convention = "system")
foreign advapi32_installer {
	RegDeleteKeyW :: proc(hKey: win.HKEY, lpSubKey: win.LPCWSTR) -> win.LSTATUS ---
}

Installer_Dialog_State :: struct {
	hwnd:            win.HWND,
	font:            win.HFONT,
	owns_font:       bool,
	startmenu_check: win.HWND,
	desktop_check:   win.HWND,
	launch_check:    win.HWND,
	exe_path:        string,
	install_dir:     string,
	installed_exe:   string,
	is_update:       bool,
	action:          Installer_Action,
}

Uninstaller_Dialog_State :: struct {
	hwnd:            win.HWND,
	font:            win.HFONT,
	owns_font:       bool,
	data_check:      win.HWND,
	install_dir:     string,
	confirmed:       bool,
	remove_data:     bool,
}

get_known_folder_path :: proc(folder_id: win.GUID, allocator := context.allocator) -> (string, bool) {
	fid := folder_id
	psz_path: win.LPWSTR
	if win.SHGetKnownFolderPath(&fid, 0, nil, &psz_path) < 0 || psz_path == nil {
		return "", false
	}
	defer win.CoTaskMemFree(psz_path)

	res, err := win.wstring_to_utf8_alloc(win.wstring(psz_path), -1, allocator)
	if err != nil {
		return "", false
	}
	return res, true
}

get_windows_install_dir :: proc(allocator := context.allocator) -> (string, bool) {
	local_app_data, ok := get_known_folder_path(win.FOLDERID_LocalAppData, context.temp_allocator)
	if !ok || len(local_app_data) == 0 {
		env_val, env_ok := os.lookup_env("LOCALAPPDATA", context.temp_allocator)
		if !env_ok || len(env_val) == 0 {
			return "", false
		}
		local_app_data = env_val
	}
	norm := normalize_windows_path(local_app_data, context.temp_allocator)
	return fmt.aprintf("%s\\%s", norm, APP_NAME, allocator = allocator), true
}

get_start_menu_shortcut_path :: proc(allocator := context.allocator) -> (string, bool) {
	dir, ok := get_known_folder_path(win.FOLDERID_Programs, context.temp_allocator)
	if !ok || len(dir) == 0 {
		return "", false
	}
	norm := normalize_windows_path(dir, context.temp_allocator)
	return fmt.aprintf("%s\\%s", norm, APP_SHORTCUT_NAME, allocator = allocator), true
}

get_desktop_shortcut_path :: proc(allocator := context.allocator) -> (string, bool) {
	dir, ok := get_known_folder_path(win.FOLDERID_Desktop, context.temp_allocator)
	if !ok || len(dir) == 0 {
		return "", false
	}
	norm := normalize_windows_path(dir, context.temp_allocator)
	return fmt.aprintf("%s\\%s", norm, APP_SHORTCUT_NAME, allocator = allocator), true
}

get_windows_temp_dir :: proc(allocator := context.allocator) -> string {
	buf: [512]win.WCHAR
	n := win.GetTempPathW(win.DWORD(len(buf)), win.wstring(&buf[0]))
	if n > 0 && int(n) < len(buf) {
		res, err := win.utf16_to_utf8(buf[:n], allocator)
		if err == nil && len(res) > 0 {
			return res
		}
	}
	return strings.clone("C:\\", allocator)
}

reg_set_sz :: proc(hkey: win.HKEY, name: string, value: string) -> bool {
	name_w := win.utf8_to_wstring(name, context.temp_allocator)
	val_utf16 := win.utf8_to_utf16(value, context.temp_allocator)
	buf := make([]u16, len(val_utf16) + 1, context.temp_allocator)
	copy(buf, val_utf16)
	buf[len(val_utf16)] = 0
	byte_len := win.DWORD(len(buf) * size_of(u16))
	status := win.RegSetValueExW(
		hkey,
		name_w,
		0,
		win.REG_SZ,
		cast(^win.BYTE)raw_data(buf),
		byte_len,
	)
	return status == 0
}

reg_set_dword :: proc(hkey: win.HKEY, name: string, value: win.DWORD) -> bool {
	name_w := win.utf8_to_wstring(name, context.temp_allocator)
	v := value
	status := win.RegSetValueExW(
		hkey,
		name_w,
		0,
		win.REG_DWORD,
		cast(^win.BYTE)&v,
		win.DWORD(size_of(win.DWORD)),
	)
	return status == 0
}

register_uninstall_entry :: proc(install_dir: string, installed_exe: string) -> bool {
	subkey_w := win.utf8_to_wstring(UNINSTALL_REG_SUBKEY, context.temp_allocator)
	hkey: win.HKEY
	status := win.RegCreateKeyExW(
		win.HKEY_CURRENT_USER,
		subkey_w,
		0,
		nil,
		0,
		win.KEY_WRITE,
		nil,
		&hkey,
		nil,
	)
	if status != 0 {
		return false
	}
	defer win.RegCloseKey(hkey)

	size_kb: win.DWORD = 1
	if fi, stat_err := os.stat(installed_exe, context.temp_allocator); stat_err == nil {
		kb := fi.size / 1024
		if kb > 1 {
			size_kb = win.DWORD(kb)
		}
	}

	ok := true
	ok = reg_set_sz(hkey, "DisplayName", APP_NAME) && ok
	ok = reg_set_sz(hkey, "DisplayIcon", fmt.tprintf("%s,0", installed_exe)) && ok
	ok = reg_set_sz(hkey, "InstallLocation", install_dir) && ok
	ok = reg_set_sz(hkey, "UninstallString", build_uninstall_command(installed_exe, false, context.temp_allocator)) && ok
	ok = reg_set_sz(hkey, "QuietUninstallString", build_uninstall_command(installed_exe, true, context.temp_allocator)) && ok
	ok = reg_set_sz(hkey, "Publisher", APP_PUBLISHER) && ok
	ok = reg_set_sz(hkey, "DisplayVersion", APP_VERSION) && ok
	ok = reg_set_dword(hkey, "EstimatedSize", size_kb) && ok
	ok = reg_set_dword(hkey, "NoModify", 1) && ok
	ok = reg_set_dword(hkey, "NoRepair", 1) && ok
	return ok
}

unregister_uninstall_entry :: proc() -> bool {
	subkey_w := win.utf8_to_wstring(UNINSTALL_REG_SUBKEY, context.temp_allocator)
	status := RegDeleteKeyW(win.HKEY_CURRENT_USER, subkey_w)
	return status == 0 || status == 2
}

create_windows_shortcut :: proc(lnk_path: string, target_exe: string, working_dir: string, description: string) -> bool {
	raw_sl: rawptr
	hr := win.CoCreateInstance(
		win.CLSID_ShellLink,
		nil,
		win.CLSCTX_INPROC_SERVER,
		win.IID_IShellLinkW,
		&raw_sl,
	)
	if hr < 0 || raw_sl == nil {
		return false
	}
	sl := (^win.IShellLinkW)(raw_sl)
	defer sl->Release()

	if sl->SetPath(win.utf8_to_wstring(target_exe, context.temp_allocator)) < 0 {
		return false
	}
	_ = sl->SetWorkingDirectory(win.utf8_to_wstring(working_dir, context.temp_allocator))
	_ = sl->SetDescription(win.utf8_to_wstring(description, context.temp_allocator))
	_ = sl->SetIconLocation(win.utf8_to_wstring(target_exe, context.temp_allocator), 0)

	raw_pf: rawptr
	if sl->QueryInterface(win.IID_IPersistFile, &raw_pf) < 0 || raw_pf == nil {
		return false
	}
	pf := (^win.IPersistFile)(raw_pf)
	defer pf->Release()

	return pf->Save(win.utf8_to_wstring(lnk_path, context.temp_allocator), win.TRUE) >= 0
}

stop_running_novella :: proc(timeout_ms: u32 = 5000) -> bool {
	class_w := win.utf8_to_wstring(TRAY_WINDOW_CLASS, context.temp_allocator)
	existing := win.FindWindowW(class_w, nil)
	if existing == nil {
		return true
	}

	pid: win.DWORD = 0
	_ = win.GetWindowThreadProcessId(existing, &pid)
	proc_handle: win.HANDLE = nil
	if pid != 0 {
		proc_handle = win.OpenProcess(win.SYNCHRONIZE, win.FALSE, pid)
	}
	defer if proc_handle != nil {
		win.CloseHandle(proc_handle)
	}

	_ = win.PostMessageW(existing, win.WM_CLOSE, 0, 0)

	if proc_handle != nil {
		res := win.WaitForSingleObject(proc_handle, win.DWORD(timeout_ms))
		return res == win.WAIT_OBJECT_0
	}

	elapsed: u32 = 0
	for elapsed < timeout_ms {
		if win.FindWindowW(class_w, nil) == nil {
			return true
		}
		win.Sleep(100)
		elapsed += 100
	}
	return win.FindWindowW(class_w, nil) == nil
}

copy_exe_with_retry :: proc(src_exe: string, dst_exe: string) -> bool {
	if paths_equal_windows(src_exe, dst_exe) {
		return true
	}
	src_w := win.utf8_to_wstring(src_exe, context.temp_allocator)
	dst_w := win.utf8_to_wstring(dst_exe, context.temp_allocator)
	for attempt in 0 ..< 15 {
		if win.CopyFileW(src_w, dst_w, win.FALSE) {
			return true
		}
		if attempt < 14 {
			win.Sleep(100)
		}
	}
	return false
}

launch_installed_exe :: proc(installed_exe: string, install_dir: string) -> bool {
	cmd_str := fmt.tprintf(`"%s"`, installed_exe)
	cmd_utf16 := win.utf8_to_utf16(cmd_str, context.temp_allocator)
	cmd_buf := make([]u16, len(cmd_utf16) + 1, context.temp_allocator)
	copy(cmd_buf, cmd_utf16)
	cmd_buf[len(cmd_utf16)] = 0

	cwd_w := win.utf8_to_wstring(install_dir, context.temp_allocator)
	si := win.STARTUPINFOW{
		cb = win.DWORD(size_of(win.STARTUPINFOW)),
	}
	pi := win.PROCESS_INFORMATION{}

	ok := win.CreateProcessW(
		nil,
		win.wstring(raw_data(cmd_buf)),
		nil,
		nil,
		win.FALSE,
		0,
		nil,
		cwd_w,
		&si,
		&pi,
	)
	if !ok {
		return false
	}
	win.CloseHandle(pi.hThread)
	win.CloseHandle(pi.hProcess)
	return true
}

spawn_self_delete_process :: proc(exe_path: string, install_dir: string, remove_data: bool) -> bool {
	cmd_str := build_self_delete_cmd(exe_path, install_dir, remove_data, context.temp_allocator)
	cmd_utf16 := win.utf8_to_utf16(cmd_str, context.temp_allocator)
	cmd_buf := make([]u16, len(cmd_utf16) + 1, context.temp_allocator)
	copy(cmd_buf, cmd_utf16)
	cmd_buf[len(cmd_utf16)] = 0

	temp_dir := get_windows_temp_dir(context.temp_allocator)
	cwd_w := win.utf8_to_wstring(temp_dir, context.temp_allocator)

	si := win.STARTUPINFOW{
		cb = win.DWORD(size_of(win.STARTUPINFOW)),
	}
	pi := win.PROCESS_INFORMATION{}

	ok := win.CreateProcessW(
		nil,
		win.wstring(raw_data(cmd_buf)),
		nil,
		nil,
		win.FALSE,
		win.CREATE_NO_WINDOW,
		nil,
		cwd_w,
		&si,
		&pi,
	)
	if !ok {
		return false
	}
	win.CloseHandle(pi.hThread)
	win.CloseHandle(pi.hProcess)
	return true
}

show_installer_message :: proc(hwnd: win.HWND, title: string, msg: string, flags: win.UINT) {
	_ = win.MessageBoxW(
		hwnd,
		win.utf8_to_wstring(msg, context.temp_allocator),
		win.utf8_to_wstring(title, context.temp_allocator),
		flags,
	)
}

perform_install :: proc(dlg: ^Installer_Dialog_State) -> bool {
	if !stop_running_novella() {
		show_installer_message(
			dlg.hwnd,
			"Install Novella",
			"Novella is currently running and could not be closed automatically. Please quit Novella from the system tray and try again.",
			win.MB_OK | win.MB_ICONERROR,
		)
		return false
	}

	if mk_err := os.make_directory_all(dlg.install_dir); mk_err != nil {
		show_installer_message(
			dlg.hwnd,
			"Install Novella",
			fmt.tprintf("Failed to create installation folder:\n%s", dlg.install_dir),
			win.MB_OK | win.MB_ICONERROR,
		)
		return false
	}

	if !copy_exe_with_retry(dlg.exe_path, dlg.installed_exe) {
		show_installer_message(
			dlg.hwnd,
			"Install Novella",
			fmt.tprintf("Failed to copy executable to:\n%s", dlg.installed_exe),
			win.MB_OK | win.MB_ICONERROR,
		)
		return false
	}

	want_startmenu := win.SendMessageW(dlg.startmenu_check, win.BM_GETCHECK, 0, 0) == win.BST_CHECKED
	if want_startmenu {
		if sm_path, sm_ok := get_start_menu_shortcut_path(context.temp_allocator); sm_ok {
			_ = create_windows_shortcut(sm_path, dlg.installed_exe, dlg.install_dir, APP_DESCRIPTION)
		}
	}

	want_desktop := win.SendMessageW(dlg.desktop_check, win.BM_GETCHECK, 0, 0) == win.BST_CHECKED
	if want_desktop {
		if dt_path, dt_ok := get_desktop_shortcut_path(context.temp_allocator); dt_ok {
			_ = create_windows_shortcut(dt_path, dlg.installed_exe, dlg.install_dir, APP_DESCRIPTION)
		}
	}

	_ = register_uninstall_entry(dlg.install_dir, dlg.installed_exe)

	if is_startup_enabled() {
		_ = set_startup_enabled(true, dlg.installed_exe)
	}

	want_launch := win.SendMessageW(dlg.launch_check, win.BM_GETCHECK, 0, 0) == win.BST_CHECKED
	if want_launch {
		_ = launch_installed_exe(dlg.installed_exe, dlg.install_dir)
	} else {
		show_installer_message(
			dlg.hwnd,
			"Install Novella",
			fmt.tprintf("Novella has been installed to:\n%s", dlg.install_dir),
			win.MB_OK | win.MB_ICONINFORMATION,
		)
	}

	dlg.action = .Installed
	return true
}

installer_wnd_proc :: proc "system" (hwnd: win.HWND, msg: win.UINT, wparam: win.WPARAM, lparam: win.LPARAM) -> win.LRESULT {
	context = runtime.default_context()
	dlg := (^Installer_Dialog_State)(uintptr(win.GetWindowLongPtrW(hwnd, win.GWLP_USERDATA)))

	switch msg {
	case win.WM_COMMAND:
		if dlg == nil {
			return 0
		}
		cmd := win.LOWORD(win.DWORD(wparam))
		switch cmd {
		case win.IDOK:
			if perform_install(dlg) {
				_ = win.DestroyWindow(hwnd)
			}
		case IDC_INST_PORTABLE:
			dlg.action = .Run_Portable
			_ = win.DestroyWindow(hwnd)
		case win.IDCANCEL:
			dlg.action = .Cancelled
			_ = win.DestroyWindow(hwnd)
		}
		return 0

	case win.WM_CLOSE:
		if dlg != nil {
			dlg.action = .Cancelled
		}
		_ = win.DestroyWindow(hwnd)
		return 0

	case win.WM_DESTROY:
		win.PostQuitMessage(0)
		return 0
	}

	return win.DefWindowProcW(hwnd, msg, wparam, lparam)
}

uninstaller_wnd_proc :: proc "system" (hwnd: win.HWND, msg: win.UINT, wparam: win.WPARAM, lparam: win.LPARAM) -> win.LRESULT {
	context = runtime.default_context()
	dlg := (^Uninstaller_Dialog_State)(uintptr(win.GetWindowLongPtrW(hwnd, win.GWLP_USERDATA)))

	switch msg {
	case win.WM_COMMAND:
		if dlg == nil {
			return 0
		}
		cmd := win.LOWORD(win.DWORD(wparam))
		switch cmd {
		case win.IDOK:
			dlg.remove_data = win.SendMessageW(dlg.data_check, win.BM_GETCHECK, 0, 0) == win.BST_CHECKED
			dlg.confirmed = true
			_ = win.DestroyWindow(hwnd)
		case win.IDCANCEL:
			dlg.confirmed = false
			_ = win.DestroyWindow(hwnd)
		}
		return 0

	case win.WM_CLOSE:
		if dlg != nil {
			dlg.confirmed = false
		}
		_ = win.DestroyWindow(hwnd)
		return 0

	case win.WM_DESTROY:
		win.PostQuitMessage(0)
		return 0
	}

	return win.DefWindowProcW(hwnd, msg, wparam, lparam)
}

show_uninstaller_dialog :: proc(install_dir: string) -> (confirmed: bool, remove_data: bool) {
	hinstance := win.HINSTANCE(win.GetModuleHandleW(nil))
	exe_dir, has_dir := get_exe_dir(context.temp_allocator)
	if !has_dir {
		exe_dir = "."
	}
	app_icon, owns_icon := load_app_icon(hinstance, exe_dir, win.GetSystemMetrics(win.SM_CXICON), win.GetSystemMetrics(win.SM_CYICON))
	app_icon_small, owns_icon_small := load_app_icon(hinstance, exe_dir, win.GetSystemMetrics(win.SM_CXSMICON), win.GetSystemMetrics(win.SM_CYSMICON))
	defer {
		if owns_icon && app_icon != nil {
			_ = win.DestroyIcon(app_icon)
		}
		if owns_icon_small && app_icon_small != nil {
			_ = win.DestroyIcon(app_icon_small)
		}
	}

	class_w := win.utf8_to_wstring(UNINSTALLER_WINDOW_CLASS, context.temp_allocator)
	wc := win.WNDCLASSEXW{
		cbSize        = win.UINT(size_of(win.WNDCLASSEXW)),
		lpfnWndProc   = uninstaller_wnd_proc,
		hInstance     = hinstance,
		hIcon         = app_icon,
		hIconSm       = app_icon_small,
		hCursor       = win.LoadCursorW(nil, cast(win.LPCWSTR)win._IDC_ARROW),
		hbrBackground = win.HBRUSH(uintptr(win.COLOR_BTNFACE + 1)),
		lpszClassName = class_w,
	}
	_ = win.RegisterClassExW(&wc)

	style := win.WS_OVERLAPPED | win.WS_CAPTION | win.WS_SYSMENU | win.WS_VISIBLE
	ex_style := win.WS_EX_CONTROLPARENT | win.WS_EX_DLGMODALFRAME
	rc := win.RECT{left = 0, top = 0, right = 450, bottom = 184}
	_ = win.AdjustWindowRectEx(&rc, style, win.FALSE, ex_style)
	win_w := rc.right - rc.left
	win_h := rc.bottom - rc.top
	screen_w := win.GetSystemMetrics(win.SM_CXSCREEN)
	screen_h := win.GetSystemMetrics(win.SM_CYSCREEN)
	win_x := (screen_w - win_w) / 2
	win_y := (screen_h - win_h) / 2

	hwnd := win.CreateWindowExW(
		ex_style,
		class_w,
		win.utf8_to_wstring("Uninstall Novella", context.temp_allocator),
		style,
		win_x,
		win_y,
		win_w,
		win_h,
		nil,
		nil,
		hinstance,
		nil,
	)
	if hwnd == nil {
		return false, false
	}

	dlg := Uninstaller_Dialog_State{
		hwnd        = hwnd,
		install_dir = install_dir,
	}
	dlg.font, dlg.owns_font = create_ui_font()
	defer if dlg.owns_font && dlg.font != nil {
		_ = win.DeleteObject(win.HGDIOBJ(dlg.font))
	}
	_ = win.SetWindowLongPtrW(hwnd, win.GWLP_USERDATA, win.LONG_PTR(uintptr(&dlg)))

	static_cls := win.utf8_to_wstring("STATIC", context.temp_allocator)
	btn_cls := win.utf8_to_wstring("BUTTON", context.temp_allocator)

	lbl_desc := win.CreateWindowExW(
		0,
		static_cls,
		win.utf8_to_wstring("Remove Novella, its shortcuts, and its Windows Installed Apps entry.", context.temp_allocator),
		win.WS_CHILD | win.WS_VISIBLE | win.SS_LEFT,
		16, 18, 418, 22,
		hwnd, nil, hinstance, nil,
	)
	set_ctrl_font(lbl_desc, dlg.font)

	lbl_loc := win.CreateWindowExW(
		0,
		static_cls,
		win.utf8_to_wstring(fmt.tprintf("Location: %s", install_dir), context.temp_allocator),
		win.WS_CHILD | win.WS_VISIBLE | win.SS_LEFT,
		16, 46, 418, 22,
		hwnd, nil, hinstance, nil,
	)
	set_ctrl_font(lbl_loc, dlg.font)

	dlg.data_check = win.CreateWindowExW(
		0,
		btn_cls,
		win.utf8_to_wstring("Also delete library, database, and settings", context.temp_allocator),
		win.WS_CHILD | win.WS_VISIBLE | win.WS_TABSTOP | win.BS_AUTOCHECKBOX,
		16, 84, 418, 22,
		hwnd, win.HMENU(uintptr(IDC_UNINST_DATA)), hinstance, nil,
	)
	set_ctrl_font(dlg.data_check, dlg.font)

	uninst_btn := win.CreateWindowExW(
		0,
		btn_cls,
		win.utf8_to_wstring("Uninstall", context.temp_allocator),
		win.WS_CHILD | win.WS_VISIBLE | win.WS_TABSTOP | win.BS_DEFPUSHBUTTON,
		266, 138, 80, 28,
		hwnd, win.HMENU(uintptr(win.IDOK)), hinstance, nil,
	)
	set_ctrl_font(uninst_btn, dlg.font)

	cancel_btn := win.CreateWindowExW(
		0,
		btn_cls,
		win.utf8_to_wstring("Cancel", context.temp_allocator),
		win.WS_CHILD | win.WS_VISIBLE | win.WS_TABSTOP | win.BS_PUSHBUTTON,
		354, 138, 80, 28,
		hwnd, win.HMENU(uintptr(win.IDCANCEL)), hinstance, nil,
	)
	set_ctrl_font(cancel_btn, dlg.font)

	_ = win.ShowWindow(hwnd, win.SW_SHOWNORMAL)
	_ = win.UpdateWindow(hwnd)
	_ = win.SetForegroundWindow(hwnd)

	msg: win.MSG
	for win.GetMessageW(&msg, nil, 0, 0) > 0 {
		if win.IsDialogMessageW(hwnd, &msg) {
			continue
		}
		win.TranslateMessage(&msg)
		win.DispatchMessageW(&msg)
		free_all(context.temp_allocator)
	}

	return dlg.confirmed, dlg.remove_data
}

remove_install_dir_data :: proc(install_dir: string, skip_exe: string) {
	entries, err := os.read_all_directory_by_path(install_dir, context.temp_allocator)
	if err != nil {
		return
	}
	for entry in entries {
		full_path := fmt.tprintf("%s\\%s", install_dir, entry.name)
		if len(skip_exe) > 0 && paths_equal_windows(full_path, skip_exe) {
			continue
		}
		if entry.type == .Directory {
			_ = os.remove_all(full_path)
		} else {
			_ = os.remove(full_path)
		}
	}
}

_should_run_installer :: proc(force_install: bool) -> bool {
	if force_install {
		return true
	}
	exe_dir, has_dir := get_exe_dir(context.temp_allocator)
	if !has_dir {
		return false
	}
	install_dir, has_install := get_windows_install_dir(context.temp_allocator)
	if !has_install {
		return false
	}
	return !is_running_from_install_dir(exe_dir, install_dir)
}

_run_installer :: proc() -> Installer_Action {
	_ = win.CoInitializeEx(nil, .APARTMENTTHREADED)
	defer win.CoUninitialize()

	exe_path, has_exe := get_exe_path()
	if !has_exe {
		return .Run_Portable
	}
	defer delete(exe_path)

	exe_dir, has_dir := get_exe_dir()
	if !has_dir {
		exe_dir = strings.clone(".")
	}
	defer delete(exe_dir)

	install_dir, has_install := get_windows_install_dir()
	if !has_install {
		return .Run_Portable
	}
	defer delete(install_dir)

	installed_exe := build_install_exe_path(install_dir)
	defer delete(installed_exe)

	is_update := os.exists(installed_exe)

	hinstance := win.HINSTANCE(win.GetModuleHandleW(nil))
	app_icon, owns_icon := load_app_icon(hinstance, exe_dir, win.GetSystemMetrics(win.SM_CXICON), win.GetSystemMetrics(win.SM_CYICON))
	app_icon_small, owns_icon_small := load_app_icon(hinstance, exe_dir, win.GetSystemMetrics(win.SM_CXSMICON), win.GetSystemMetrics(win.SM_CYSMICON))
	defer {
		if owns_icon && app_icon != nil {
			_ = win.DestroyIcon(app_icon)
		}
		if owns_icon_small && app_icon_small != nil {
			_ = win.DestroyIcon(app_icon_small)
		}
	}

	class_w := win.utf8_to_wstring(INSTALLER_WINDOW_CLASS, context.temp_allocator)
	wc := win.WNDCLASSEXW{
		cbSize        = win.UINT(size_of(win.WNDCLASSEXW)),
		lpfnWndProc   = installer_wnd_proc,
		hInstance     = hinstance,
		hIcon         = app_icon,
		hIconSm       = app_icon_small,
		hCursor       = win.LoadCursorW(nil, cast(win.LPCWSTR)win._IDC_ARROW),
		hbrBackground = win.HBRUSH(uintptr(win.COLOR_BTNFACE + 1)),
		lpszClassName = class_w,
	}
	_ = win.RegisterClassExW(&wc)

	title := "Update Novella" if is_update else "Install Novella"
	desc := "Novella is already installed. Updating replaces the executable and keeps your library, database, and settings." if is_update else "Install Novella to your user folder and create shortcuts."
	action_label := "Update" if is_update else "Install"

	style := win.WS_OVERLAPPED | win.WS_CAPTION | win.WS_SYSMENU | win.WS_VISIBLE
	ex_style := win.WS_EX_CONTROLPARENT | win.WS_EX_DLGMODALFRAME
	rc := win.RECT{left = 0, top = 0, right = 470, bottom = 264}
	_ = win.AdjustWindowRectEx(&rc, style, win.FALSE, ex_style)
	win_w := rc.right - rc.left
	win_h := rc.bottom - rc.top
	screen_w := win.GetSystemMetrics(win.SM_CXSCREEN)
	screen_h := win.GetSystemMetrics(win.SM_CYSCREEN)
	win_x := (screen_w - win_w) / 2
	win_y := (screen_h - win_h) / 2

	hwnd := win.CreateWindowExW(
		ex_style,
		class_w,
		win.utf8_to_wstring(title, context.temp_allocator),
		style,
		win_x,
		win_y,
		win_w,
		win_h,
		nil,
		nil,
		hinstance,
		nil,
	)
	if hwnd == nil {
		return .Cancelled
	}

	dlg := Installer_Dialog_State{
		hwnd          = hwnd,
		exe_path      = exe_path,
		install_dir   = install_dir,
		installed_exe = installed_exe,
		is_update     = is_update,
		action        = .Cancelled,
	}
	dlg.font, dlg.owns_font = create_ui_font()
	defer if dlg.owns_font && dlg.font != nil {
		_ = win.DeleteObject(win.HGDIOBJ(dlg.font))
	}
	_ = win.SetWindowLongPtrW(hwnd, win.GWLP_USERDATA, win.LONG_PTR(uintptr(&dlg)))

	static_cls := win.utf8_to_wstring("STATIC", context.temp_allocator)
	edit_cls := win.utf8_to_wstring("EDIT", context.temp_allocator)
	btn_cls := win.utf8_to_wstring("BUTTON", context.temp_allocator)

	lbl_desc := win.CreateWindowExW(
		0,
		static_cls,
		win.utf8_to_wstring(desc, context.temp_allocator),
		win.WS_CHILD | win.WS_VISIBLE | win.SS_LEFT,
		16, 16, 438, 36,
		hwnd, nil, hinstance, nil,
	)
	set_ctrl_font(lbl_desc, dlg.font)

	lbl_loc := win.CreateWindowExW(
		0,
		static_cls,
		win.utf8_to_wstring("Install Location:", context.temp_allocator),
		win.WS_CHILD | win.WS_VISIBLE | win.SS_LEFT,
		16, 66, 108, 20,
		hwnd, nil, hinstance, nil,
	)
	set_ctrl_font(lbl_loc, dlg.font)

	loc_edit := win.CreateWindowExW(
		win.WS_EX_CLIENTEDGE,
		edit_cls,
		win.utf8_to_wstring(install_dir, context.temp_allocator),
		win.WS_CHILD | win.WS_VISIBLE | win.ES_READONLY | win.ES_AUTOHSCROLL,
		126, 62, 328, 24,
		hwnd, win.HMENU(uintptr(IDC_INST_LOCATION)), hinstance, nil,
	)
	set_ctrl_font(loc_edit, dlg.font)

	dlg.startmenu_check = win.CreateWindowExW(
		0,
		btn_cls,
		win.utf8_to_wstring("Create Start Menu shortcut", context.temp_allocator),
		win.WS_CHILD | win.WS_VISIBLE | win.WS_TABSTOP | win.BS_AUTOCHECKBOX,
		16, 104, 438, 22,
		hwnd, win.HMENU(uintptr(IDC_INST_STARTMENU)), hinstance, nil,
	)
	set_ctrl_font(dlg.startmenu_check, dlg.font)
	_ = win.SendMessageW(dlg.startmenu_check, win.BM_SETCHECK, win.BST_CHECKED, 0)

	dlg.desktop_check = win.CreateWindowExW(
		0,
		btn_cls,
		win.utf8_to_wstring("Create Desktop shortcut", context.temp_allocator),
		win.WS_CHILD | win.WS_VISIBLE | win.WS_TABSTOP | win.BS_AUTOCHECKBOX,
		16, 134, 438, 22,
		hwnd, win.HMENU(uintptr(IDC_INST_DESKTOP)), hinstance, nil,
	)
	set_ctrl_font(dlg.desktop_check, dlg.font)
	if is_update {
		if dt_path, dt_ok := get_desktop_shortcut_path(context.temp_allocator); dt_ok && os.exists(dt_path) {
			_ = win.SendMessageW(dlg.desktop_check, win.BM_SETCHECK, win.BST_CHECKED, 0)
		}
	}

	dlg.launch_check = win.CreateWindowExW(
		0,
		btn_cls,
		win.utf8_to_wstring("Launch Novella after installation", context.temp_allocator),
		win.WS_CHILD | win.WS_VISIBLE | win.WS_TABSTOP | win.BS_AUTOCHECKBOX,
		16, 164, 438, 22,
		hwnd, win.HMENU(uintptr(IDC_INST_LAUNCH)), hinstance, nil,
	)
	set_ctrl_font(dlg.launch_check, dlg.font)
	_ = win.SendMessageW(dlg.launch_check, win.BM_SETCHECK, win.BST_CHECKED, 0)

	portable_btn := win.CreateWindowExW(
		0,
		btn_cls,
		win.utf8_to_wstring("Run Portable", context.temp_allocator),
		win.WS_CHILD | win.WS_VISIBLE | win.WS_TABSTOP | win.BS_PUSHBUTTON,
		16, 218, 104, 28,
		hwnd, win.HMENU(uintptr(IDC_INST_PORTABLE)), hinstance, nil,
	)
	set_ctrl_font(portable_btn, dlg.font)

	install_btn := win.CreateWindowExW(
		0,
		btn_cls,
		win.utf8_to_wstring(action_label, context.temp_allocator),
		win.WS_CHILD | win.WS_VISIBLE | win.WS_TABSTOP | win.BS_DEFPUSHBUTTON,
		286, 218, 80, 28,
		hwnd, win.HMENU(uintptr(win.IDOK)), hinstance, nil,
	)
	set_ctrl_font(install_btn, dlg.font)

	cancel_btn := win.CreateWindowExW(
		0,
		btn_cls,
		win.utf8_to_wstring("Cancel", context.temp_allocator),
		win.WS_CHILD | win.WS_VISIBLE | win.WS_TABSTOP | win.BS_PUSHBUTTON,
		374, 218, 80, 28,
		hwnd, win.HMENU(uintptr(win.IDCANCEL)), hinstance, nil,
	)
	set_ctrl_font(cancel_btn, dlg.font)

	_ = win.ShowWindow(hwnd, win.SW_SHOWNORMAL)
	_ = win.UpdateWindow(hwnd)
	_ = win.SetForegroundWindow(hwnd)

	msg: win.MSG
	for win.GetMessageW(&msg, nil, 0, 0) > 0 {
		if win.IsDialogMessageW(hwnd, &msg) {
			continue
		}
		win.TranslateMessage(&msg)
		win.DispatchMessageW(&msg)
		free_all(context.temp_allocator)
	}

	return dlg.action
}

_run_uninstaller :: proc(quiet: bool) {
	_ = win.CoInitializeEx(nil, .APARTMENTTHREADED)
	defer win.CoUninitialize()

	install_dir, has_install := get_windows_install_dir()
	if !has_install {
		return
	}
	defer delete(install_dir)

	installed_exe := build_install_exe_path(install_dir)
	defer delete(installed_exe)

	remove_data := false
	if !quiet {
		confirmed, del_data := show_uninstaller_dialog(install_dir)
		if !confirmed {
			return
		}
		remove_data = del_data
	}

	_ = stop_running_novella()
	_ = set_startup_enabled(false, "")

	if sm_path, sm_ok := get_start_menu_shortcut_path(context.temp_allocator); sm_ok {
		_ = os.remove(sm_path)
	}
	if dt_path, dt_ok := get_desktop_shortcut_path(context.temp_allocator); dt_ok {
		_ = os.remove(dt_path)
	}
	_ = unregister_uninstall_entry()

	cur_exe_path, has_cur := get_exe_path(context.temp_allocator)
	running_from_installed := has_cur && paths_equal_windows(cur_exe_path, installed_exe)

	if remove_data {
		skip := installed_exe if running_from_installed else ""
		remove_install_dir_data(install_dir, skip)
	}

	if !running_from_installed {
		_ = os.remove(installed_exe)
		if remove_data {
			_ = os.remove_all(install_dir)
		} else {
			_ = os.remove(install_dir)
		}
		if !quiet {
			show_installer_message(
				nil,
				"Uninstall Novella",
				"Novella has been uninstalled.",
				win.MB_OK | win.MB_ICONINFORMATION,
			)
		}
		return
	}

	if !quiet {
		show_installer_message(
			nil,
			"Uninstall Novella",
			"Novella has been uninstalled.",
			win.MB_OK | win.MB_ICONINFORMATION,
		)
	}

	_ = spawn_self_delete_process(installed_exe, install_dir, remove_data)
}
