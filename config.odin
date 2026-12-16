package main

import "core:encoding/json"
import "core:fmt"
import "core:net"
import "core:os"
import "core:path/filepath"
import "core:strings"
import win "core:sys/windows"

DEFAULT_PORT :: 3000
DEFAULT_BIND_ADDRESS :: "0.0.0.0"
DEFAULT_LIBRARY_DIR :: "library"
CONFIG_FILENAME :: "novella.json"
LOG_FILENAME :: "novella.log"
STARTUP_REG_SUBKEY :: "Software\\Microsoft\\Windows\\CurrentVersion\\Run"
STARTUP_REG_VALUE_NAME :: "Novella"

foreign import advapi32_extra "system:Advapi32.lib"

@(default_calling_convention = "system")
foreign advapi32_extra {
	RegDeleteValueW :: proc(hKey: win.HKEY, lpValueName: win.LPCWSTR) -> win.LSTATUS ---
}

Config :: struct {
	port:         int    `json:"port"`,
	bind_address: string `json:"bind_address"`,
	library_dir:  string `json:"library_dir"`,
}

default_config :: proc(allocator := context.allocator) -> Config {
	return Config{
		port         = DEFAULT_PORT,
		bind_address = strings.clone(DEFAULT_BIND_ADDRESS, allocator),
		library_dir  = strings.clone(DEFAULT_LIBRARY_DIR, allocator),
	}
}

destroy_config :: proc(cfg: ^Config, allocator := context.allocator) {
	delete(cfg.bind_address, allocator)
	delete(cfg.library_dir, allocator)
	cfg^ = {}
}

clone_config :: proc(cfg: Config, allocator := context.allocator) -> Config {
	return Config{
		port         = cfg.port,
		bind_address = strings.clone(cfg.bind_address, allocator),
		library_dir  = strings.clone(cfg.library_dir, allocator),
	}
}

server_config_equal :: proc(a, b: Config) -> bool {
	return a.port == b.port && a.bind_address == b.bind_address && a.library_dir == b.library_dir
}

normalize_bind_address :: proc(raw: string) -> string {
	trimmed := strings.trim_space(raw)
	if trimmed == "127.0.0.1" {
		return "127.0.0.1"
	}
	return "0.0.0.0"
}

bind_address_to_ip4 :: proc(addr: string) -> net.IP4_Address {
	if strings.trim_space(addr) == "127.0.0.1" {
		return net.IP4_Loopback
	}
	return net.IP4_Any
}

validate_config :: proc(cfg: Config) -> (err_msg: string, ok: bool) {
	if cfg.port < 1 || cfg.port > 65535 {
		return "Port must be between 1 and 65535.", false
	}
	trimmed_addr := strings.trim_space(cfg.bind_address)
	if trimmed_addr != "0.0.0.0" && trimmed_addr != "127.0.0.1" {
		return "Bind address must be 0.0.0.0 or 127.0.0.1.", false
	}
	if len(strings.trim_space(cfg.library_dir)) == 0 {
		return "Library folder cannot be empty.", false
	}
	return "", true
}

get_exe_path :: proc(allocator := context.allocator) -> (string, bool) {
	path, err := os.get_executable_path(allocator)
	if err != nil {
		return "", false
	}
	return path, true
}

get_exe_dir :: proc(allocator := context.allocator) -> (string, bool) {
	exe_path, ok := get_exe_path(context.temp_allocator)
	if !ok {
		return "", false
	}
	dir := os.dir(exe_path)
	if len(dir) == 0 {
		return "", false
	}
	return strings.clone(dir, allocator), true
}

resolve_path_from_base :: proc(base_dir: string, raw_path: string, allocator := context.allocator) -> string {
	trimmed := strings.trim_space(raw_path)
	if len(trimmed) == 0 {
		trimmed = DEFAULT_LIBRARY_DIR
	}
	if os.is_absolute_path(trimmed) {
		cleaned, err := filepath.clean(trimmed, allocator)
		if err != nil {
			return strings.clone(trimmed, allocator)
		}
		return cleaned
	}
	joined, join_err := os.join_path({base_dir, trimmed}, context.temp_allocator)
	if join_err != nil {
		return strings.clone(trimmed, allocator)
	}
	cleaned, clean_err := filepath.clean(joined, allocator)
	if clean_err != nil {
		return strings.clone(joined, allocator)
	}
	return cleaned
}

config_file_path :: proc(exe_dir: string, allocator := context.allocator) -> string {
	return resolve_path_from_base(exe_dir, CONFIG_FILENAME, allocator)
}

log_file_path :: proc(exe_dir: string, allocator := context.allocator) -> string {
	return resolve_path_from_base(exe_dir, LOG_FILENAME, allocator)
}

load_config :: proc(path: string, allocator := context.allocator) -> (cfg: Config, loaded_from_file: bool) {
	cfg = default_config(allocator)
	data, read_err := os.read_entire_file_from_path(path, context.temp_allocator)
	if read_err != nil {
		return cfg, false
	}

	parsed := Config{}
	unmarshal_err := json.unmarshal(data, &parsed, allocator = context.temp_allocator)
	if unmarshal_err != nil {
		return cfg, false
	}

	if parsed.port >= 1 && parsed.port <= 65535 {
		cfg.port = parsed.port
	}
	if len(strings.trim_space(parsed.bind_address)) > 0 {
		delete(cfg.bind_address, allocator)
		cfg.bind_address = strings.clone(normalize_bind_address(parsed.bind_address), allocator)
	}
	if len(strings.trim_space(parsed.library_dir)) > 0 {
		delete(cfg.library_dir, allocator)
		cfg.library_dir = strings.clone(strings.trim_space(parsed.library_dir), allocator)
	}
	return cfg, true
}

save_config :: proc(path: string, cfg: Config) -> bool {
	normalized := Config{
		port         = cfg.port,
		bind_address = normalize_bind_address(cfg.bind_address),
		library_dir  = strings.trim_space(cfg.library_dir),
	}
	if _, valid := validate_config(normalized); !valid {
		return false
	}

	opts := json.Marshal_Options{
		pretty     = true,
		use_spaces = true,
		spaces     = 2,
	}
	data, err := json.marshal(normalized, opts, context.temp_allocator)
	if err != nil {
		return false
	}

	out := make([]byte, len(data) + 1, context.temp_allocator)
	copy(out, data)
	out[len(data)] = '\n'

	write_err := os.write_entire_file(path, out)
	return write_err == nil
}

is_windows_startup_enabled :: proc() -> bool {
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

set_windows_startup_enabled :: proc(enabled: bool, exe_path: string) -> bool {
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
