#+build windows
package main

import "core:fmt"
import win "core:sys/windows"

STARTUP_REG_SUBKEY :: "Software\\Microsoft\\Windows\\CurrentVersion\\Run"
STARTUP_REG_VALUE_NAME :: "Novella"

foreign import advapi32_extra "system:Advapi32.lib"

@(default_calling_convention = "system")
foreign advapi32_extra {
	RegDeleteValueW :: proc(hKey: win.HKEY, lpValueName: win.LPCWSTR) -> win.LSTATUS ---
}

_is_startup_enabled :: proc() -> bool {
	subkey_w := win.utf8_to_wstring(STARTUP_REG_SUBKEY, context.temp_allocator)
	value_w := win.utf8_to_wstring(STARTUP_REG_VALUE_NAME, context.temp_allocator)
	data_size: win.DWORD = 0
	status := win.RegGetValueW(
		win.HKEY_CURRENT_USER,
		subkey_w,
		value_w,
		win.RRF_RT_REG_SZ,
		nil,
		nil,
		&data_size,
	)
	return status == 0 && data_size > 2
}

_set_startup_enabled :: proc(enabled: bool, exe_path: string) -> bool {
	subkey_w := win.utf8_to_wstring(STARTUP_REG_SUBKEY, context.temp_allocator)
	value_w := win.utf8_to_wstring(STARTUP_REG_VALUE_NAME, context.temp_allocator)

	hkey: win.HKEY
	open_status := win.RegOpenKeyExW(
		win.HKEY_CURRENT_USER,
		subkey_w,
		0,
		win.KEY_SET_VALUE,
		&hkey,
	)
	if open_status != 0 {
		return false
	}
	defer win.RegCloseKey(hkey)

	if !enabled {
		del_status := RegDeleteValueW(hkey, value_w)
		return del_status == 0 || del_status == 2
	}

	cmd := fmt.tprintf(`"%s"`, exe_path)
	cmd_utf16 := win.utf8_to_utf16(cmd, context.temp_allocator)
	cmd_buf := make([]u16, len(cmd_utf16) + 1, context.temp_allocator)
	copy(cmd_buf, cmd_utf16)
	cmd_buf[len(cmd_utf16)] = 0

	byte_len := win.DWORD(len(cmd_buf) * size_of(u16))
	set_status := win.RegSetValueExW(
		hkey,
		value_w,
		0,
		win.REG_SZ,
		cast(^win.BYTE)raw_data(cmd_buf),
		byte_len,
	)
	return set_status == 0
}
