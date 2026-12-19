#+build windows
package main

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import win "core:sys/windows"

PROPS_WINDOW_CLASS :: "NovellaPropertiesWindowClass"

IDC_PORT_EDIT :: 2001
IDC_BIND_COMBO :: 2002
IDC_LIBRARY_EDIT :: 2003
IDC_BROWSE_BTN :: 2004
IDC_STARTUP_CHECK :: 2005

Props_Dialog_State :: struct {
	tray:          ^Tray_State,
	hwnd:          win.HWND,
	font:          win.HFONT,
	owns_font:     bool,
	port_edit:     win.HWND,
	bind_combo:    win.HWND,
	library_edit:  win.HWND,
	startup_check: win.HWND,
}

g_props_class_registered := false

create_ui_font :: proc() -> (font: win.HFONT, owned: bool) {
	ncm := win.NONCLIENTMETRICSW{
		cbSize = win.UINT(size_of(win.NONCLIENTMETRICSW)),
	}
	if win.SystemParametersInfoW(win.SPI_GETNONCLIENTMETRICS, ncm.cbSize, &ncm, 0) {
		f := win.CreateFontIndirectW(&ncm.lfMessageFont)
		if f != nil {
			return f, true
		}
	}
	return win.HFONT(win.GetStockObject(win.DEFAULT_GUI_FONT)), false
}

set_ctrl_font :: proc(ctrl: win.HWND, font: win.HFONT) {
	if ctrl != nil && font != nil {
		_ = win.SendMessageW(ctrl, win.WM_SETFONT, win.WPARAM(uintptr(font)), 1)
	}
}

get_window_text_utf8 :: proc(hwnd: win.HWND, allocator := context.temp_allocator) -> string {
	buf: [1024]win.WCHAR
	n := win.GetWindowTextW(hwnd, &buf[0], win.INT(len(buf)))
	if n <= 0 {
		return ""
	}
	s, err := win.utf16_to_utf8(buf[:n], allocator)
	if err != nil {
		return ""
	}
	return s
}

browse_for_folder :: proc(owner: win.HWND, initial_dir: string, allocator := context.temp_allocator) -> (path: string, ok: bool) {
	raw_dialog: rawptr
	hr := win.CoCreateInstance(
		win.CLSID_FileOpenDialog,
		nil,
		win.CLSCTX_INPROC_SERVER,
		win.IID_IFileOpenDialog,
		&raw_dialog,
	)
	if hr < 0 || raw_dialog == nil {
		return "", false
	}
	dialog := (^win.IFileOpenDialog)(raw_dialog)
	defer dialog->Release()

	opts: win.FILEOPENDIALOGOPTIONS
	if dialog->GetOptions(&opts) >= 0 {
		_ = dialog->SetOptions(opts | win.FOS_PICKFOLDERS | win.FOS_FORCEFILESYSTEM)
	}
	_ = dialog->SetTitle(win.utf8_to_wstring("Select Library Folder", context.temp_allocator))

	if len(initial_dir) > 0 && os.exists(initial_dir) {
		raw_item: rawptr
		if win.SHCreateItemFromParsingName(
			win.utf8_to_wstring(initial_dir, context.temp_allocator),
			nil,
			win.IID_IShellItem,
			&raw_item,
		) >= 0 && raw_item != nil {
			init_item := (^win.IShellItem)(raw_item)
			_ = dialog->SetFolder(init_item)
			init_item->Release()
		}
	}

	if dialog->Show(owner) < 0 {
		return "", false
	}

	item: ^win.IShellItem
	if dialog->GetResult(&item) < 0 || item == nil {
		return "", false
	}
	defer item->Release()

	psz_path: win.LPWSTR
	if item->GetDisplayName(.FILESYSPATH, &psz_path) < 0 || psz_path == nil {
		return "", false
	}
	defer win.CoTaskMemFree(psz_path)

	res, err := win.wstring_to_utf8_alloc(win.wstring(psz_path), -1, allocator)
	if err != nil {
		return "", false
	}
	return res, true
}

show_props_error :: proc(hwnd: win.HWND, msg: string) {
	_ = win.MessageBoxW(
		hwnd,
		win.utf8_to_wstring(msg, context.temp_allocator),
		win.utf8_to_wstring("Novella Properties", context.temp_allocator),
		win.MB_OK | win.MB_ICONERROR,
	)
}

props_handle_save :: proc(dlg: ^Props_Dialog_State) {
	port_str := strings.trim_space(get_window_text_utf8(dlg.port_edit))
	port_val, port_ok := strconv.parse_int(port_str, 10)
	if !port_ok {
		show_props_error(dlg.hwnd, "Port must be a valid number between 1 and 65535.")
		return
	}

	sel := win.SendMessageW(dlg.bind_combo, win.CB_GETCURSEL, 0, 0)
	bind_addr := "127.0.0.1" if sel == 1 else "0.0.0.0"

	lib_dir := strings.trim_space(get_window_text_utf8(dlg.library_edit))

	new_cfg := Config{
		port         = port_val,
		bind_address = bind_addr,
		library_dir  = lib_dir,
	}
	if err_msg, valid := validate_config(new_cfg); !valid {
		show_props_error(dlg.hwnd, err_msg)
		return
	}

	resolved_lib := resolve_path_from_base(dlg.tray.exe_dir, new_cfg.library_dir, context.temp_allocator)
	if mk_err := ensure_dir_all(resolved_lib); mk_err != nil {
		show_props_error(dlg.hwnd, fmt.tprintf("Could not access or create library folder: %v", mk_err))
		return
	}

	if !save_config(dlg.tray.cfg_path, new_cfg) {
		show_props_error(dlg.hwnd, "Failed to save novella.json.")
		return
	}

	startup_checked := win.SendMessageW(dlg.startup_check, win.BM_GETCHECK, 0, 0) == win.BST_CHECKED
	if !set_startup_enabled(startup_checked, dlg.tray.exe_path) {
		show_props_error(dlg.hwnd, "Settings were saved, but updating Windows startup failed.")
	}

	tray_apply_new_config(dlg.tray, new_cfg)
	_ = win.DestroyWindow(dlg.hwnd)
}

props_handle_browse :: proc(dlg: ^Props_Dialog_State) {
	cur_raw := strings.trim_space(get_window_text_utf8(dlg.library_edit))
	initial_dir := resolve_path_from_base(dlg.tray.exe_dir, cur_raw, context.temp_allocator)
	selected, ok := browse_for_folder(dlg.hwnd, initial_dir)
	if ok && len(selected) > 0 {
		_ = win.SetWindowTextW(dlg.library_edit, win.utf8_to_wstring(selected, context.temp_allocator))
	}
}

props_wnd_proc :: proc "system" (hwnd: win.HWND, msg: win.UINT, wparam: win.WPARAM, lparam: win.LPARAM) -> win.LRESULT {
	context = runtime.default_context()

	dlg := (^Props_Dialog_State)(uintptr(win.GetWindowLongPtrW(hwnd, win.GWLP_USERDATA)))

	switch msg {
	case win.WM_COMMAND:
		if dlg == nil {
			return 0
		}
		cmd := win.LOWORD(win.DWORD(wparam))
		switch cmd {
		case IDC_BROWSE_BTN:
			props_handle_browse(dlg)
		case win.IDOK:
			props_handle_save(dlg)
		case win.IDCANCEL:
			_ = win.DestroyWindow(hwnd)
		}
		return 0

	case win.WM_CLOSE:
		_ = win.DestroyWindow(hwnd)
		return 0

	case win.WM_DESTROY:
		if dlg != nil {
			if dlg.tray != nil && dlg.tray.props_hwnd == hwnd {
				dlg.tray.props_hwnd = nil
			}
			if dlg.owns_font && dlg.font != nil {
				_ = win.DeleteObject(win.HGDIOBJ(dlg.font))
			}
			_ = win.SetWindowLongPtrW(hwnd, win.GWLP_USERDATA, 0)
			free(dlg)
		}
		return 0
	}

	return win.DefWindowProcW(hwnd, msg, wparam, lparam)
}

open_properties_dialog :: proc(state: ^Tray_State) {
	if state.props_hwnd != nil && win.IsWindow(state.props_hwnd) {
		_ = win.ShowWindow(state.props_hwnd, win.SW_SHOWNORMAL)
		_ = win.SetForegroundWindow(state.props_hwnd)
		return
	}

	class_name_w := win.utf8_to_wstring(PROPS_WINDOW_CLASS, context.temp_allocator)
	if !g_props_class_registered {
		wc := win.WNDCLASSEXW{
			cbSize        = win.UINT(size_of(win.WNDCLASSEXW)),
			lpfnWndProc   = props_wnd_proc,
			hInstance     = state.hinstance,
			hIcon         = state.icon,
			hIconSm       = state.icon_small,
			hCursor       = win.LoadCursorW(nil, cast(win.LPCWSTR)win._IDC_ARROW),
			hbrBackground = win.HBRUSH(uintptr(win.COLOR_BTNFACE + 1)),
			lpszClassName = class_name_w,
		}
		if win.RegisterClassExW(&wc) == 0 {
			return
		}
		g_props_class_registered = true
	}

	style := win.WS_OVERLAPPED | win.WS_CAPTION | win.WS_SYSMENU | win.WS_VISIBLE
	ex_style := win.WS_EX_CONTROLPARENT | win.WS_EX_DLGMODALFRAME

	rc := win.RECT{left = 0, top = 0, right = 460, bottom = 248}
	_ = win.AdjustWindowRectEx(&rc, style, win.FALSE, ex_style)
	win_w := rc.right - rc.left
	win_h := rc.bottom - rc.top
	screen_w := win.GetSystemMetrics(win.SM_CXSCREEN)
	screen_h := win.GetSystemMetrics(win.SM_CYSCREEN)
	win_x := (screen_w - win_w) / 2
	win_y := (screen_h - win_h) / 2

	hwnd := win.CreateWindowExW(
		ex_style,
		class_name_w,
		win.utf8_to_wstring("Novella Properties", context.temp_allocator),
		style,
		win_x,
		win_y,
		win_w,
		win_h,
		nil,
		nil,
		state.hinstance,
		nil,
	)
	if hwnd == nil {
		return
	}

	dlg := new(Props_Dialog_State)
	dlg.tray = state
	dlg.hwnd = hwnd
	dlg.font, dlg.owns_font = create_ui_font()
	_ = win.SetWindowLongPtrW(hwnd, win.GWLP_USERDATA, win.LONG_PTR(uintptr(dlg)))
	state.props_hwnd = hwnd

	static_cls := win.utf8_to_wstring("STATIC", context.temp_allocator)
	edit_cls := win.utf8_to_wstring("EDIT", context.temp_allocator)
	combo_cls := win.utf8_to_wstring("COMBOBOX", context.temp_allocator)
	btn_cls := win.utf8_to_wstring("BUTTON", context.temp_allocator)

	lbl_port := win.CreateWindowExW(0, static_cls, win.utf8_to_wstring("Port:", context.temp_allocator), win.WS_CHILD | win.WS_VISIBLE | win.SS_LEFT, 16, 22, 108, 20, hwnd, nil, state.hinstance, nil)
	set_ctrl_font(lbl_port, dlg.font)

	dlg.port_edit = win.CreateWindowExW(
		win.WS_EX_CLIENTEDGE,
		edit_cls,
		win.utf8_to_wstring(fmt.tprintf("%d", state.cfg.port), context.temp_allocator),
		win.WS_CHILD | win.WS_VISIBLE | win.WS_TABSTOP | win.ES_NUMBER,
		130, 18, 100, 24,
		hwnd,
		win.HMENU(uintptr(IDC_PORT_EDIT)),
		state.hinstance,
		nil,
	)
	set_ctrl_font(dlg.port_edit, dlg.font)

	lbl_bind := win.CreateWindowExW(0, static_cls, win.utf8_to_wstring("Bind Address:", context.temp_allocator), win.WS_CHILD | win.WS_VISIBLE | win.SS_LEFT, 16, 58, 108, 20, hwnd, nil, state.hinstance, nil)
	set_ctrl_font(lbl_bind, dlg.font)

	dlg.bind_combo = win.CreateWindowExW(
		0,
		combo_cls,
		nil,
		win.WS_CHILD | win.WS_VISIBLE | win.WS_TABSTOP | win.CBS_DROPDOWNLIST | win.WS_VSCROLL,
		130, 54, 314, 120,
		hwnd,
		win.HMENU(uintptr(IDC_BIND_COMBO)),
		state.hinstance,
		nil,
	)
	set_ctrl_font(dlg.bind_combo, dlg.font)
	_ = win.SendMessageW(dlg.bind_combo, win.CB_ADDSTRING, 0, win.LPARAM(uintptr(rawptr(win.utf8_to_wstring("All interfaces (0.0.0.0 - LAN access)", context.temp_allocator)))))
	_ = win.SendMessageW(dlg.bind_combo, win.CB_ADDSTRING, 0, win.LPARAM(uintptr(rawptr(win.utf8_to_wstring("Localhost only (127.0.0.1)", context.temp_allocator)))))
	bind_idx: win.WPARAM = 1 if state.cfg.bind_address == "127.0.0.1" else 0
	_ = win.SendMessageW(dlg.bind_combo, win.CB_SETCURSEL, bind_idx, 0)

	lbl_lib := win.CreateWindowExW(0, static_cls, win.utf8_to_wstring("Library Folder:", context.temp_allocator), win.WS_CHILD | win.WS_VISIBLE | win.SS_LEFT, 16, 94, 108, 20, hwnd, nil, state.hinstance, nil)
	set_ctrl_font(lbl_lib, dlg.font)

	dlg.library_edit = win.CreateWindowExW(
		win.WS_EX_CLIENTEDGE,
		edit_cls,
		win.utf8_to_wstring(state.cfg.library_dir, context.temp_allocator),
		win.WS_CHILD | win.WS_VISIBLE | win.WS_TABSTOP | win.ES_AUTOHSCROLL,
		130, 90, 228, 24,
		hwnd,
		win.HMENU(uintptr(IDC_LIBRARY_EDIT)),
		state.hinstance,
		nil,
	)
	set_ctrl_font(dlg.library_edit, dlg.font)

	browse_btn := win.CreateWindowExW(
		0,
		btn_cls,
		win.utf8_to_wstring("Browse...", context.temp_allocator),
		win.WS_CHILD | win.WS_VISIBLE | win.WS_TABSTOP | win.BS_PUSHBUTTON,
		364, 90, 80, 24,
		hwnd,
		win.HMENU(uintptr(IDC_BROWSE_BTN)),
		state.hinstance,
		nil,
	)
	set_ctrl_font(browse_btn, dlg.font)

	dlg.startup_check = win.CreateWindowExW(
		0,
		btn_cls,
		win.utf8_to_wstring("Start Novella automatically with Windows", context.temp_allocator),
		win.WS_CHILD | win.WS_VISIBLE | win.WS_TABSTOP | win.BS_AUTOCHECKBOX,
		130, 130, 314, 22,
		hwnd,
		win.HMENU(uintptr(IDC_STARTUP_CHECK)),
		state.hinstance,
		nil,
	)
	set_ctrl_font(dlg.startup_check, dlg.font)
	if is_startup_enabled() {
		_ = win.SendMessageW(dlg.startup_check, win.BM_SETCHECK, win.BST_CHECKED, 0)
	}

	lbl_hint := win.CreateWindowExW(
		0,
		static_cls,
		win.utf8_to_wstring("Saving restarts the server if it is running and settings changed.", context.temp_allocator),
		win.WS_CHILD | win.WS_VISIBLE | win.SS_LEFT,
		16, 166, 428, 20,
		hwnd,
		nil,
		state.hinstance,
		nil,
	)
	set_ctrl_font(lbl_hint, dlg.font)

	lbl_version := win.CreateWindowExW(
		0,
		static_cls,
		win.utf8_to_wstring(fmt.tprintf("Version: %s", NOVELLA_VERSION), context.temp_allocator),
		win.WS_CHILD | win.WS_VISIBLE | win.SS_LEFT,
		16, 209, 250, 20,
		hwnd,
		nil,
		state.hinstance,
		nil,
	)
	set_ctrl_font(lbl_version, dlg.font)

	save_btn := win.CreateWindowExW(
		0,
		btn_cls,
		win.utf8_to_wstring("Save", context.temp_allocator),
		win.WS_CHILD | win.WS_VISIBLE | win.WS_TABSTOP | win.BS_DEFPUSHBUTTON,
		276, 204, 80, 28,
		hwnd,
		win.HMENU(uintptr(win.IDOK)),
		state.hinstance,
		nil,
	)
	set_ctrl_font(save_btn, dlg.font)

	cancel_btn := win.CreateWindowExW(
		0,
		btn_cls,
		win.utf8_to_wstring("Cancel", context.temp_allocator),
		win.WS_CHILD | win.WS_VISIBLE | win.WS_TABSTOP | win.BS_PUSHBUTTON,
		364, 204, 80, 28,
		hwnd,
		win.HMENU(uintptr(win.IDCANCEL)),
		state.hinstance,
		nil,
	)
	set_ctrl_font(cancel_btn, dlg.font)

	_ = win.ShowWindow(hwnd, win.SW_SHOWNORMAL)
	_ = win.UpdateWindow(hwnd)
	_ = win.SetForegroundWindow(hwnd)
}
