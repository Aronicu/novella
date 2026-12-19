package main

import "core:encoding/json"
import "core:net"
import "core:os"
import "core:path/filepath"
import "core:strings"

DEFAULT_PORT :: 3000
DEFAULT_BIND_ADDRESS :: "0.0.0.0"
DEFAULT_LIBRARY_DIR :: "library"
CONFIG_FILENAME :: "novella.json"
LOG_FILENAME :: "novella.log"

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

ensure_dir_all :: proc(path: string) -> os.Error {
	if len(path) == 0 {
		return .Invalid_Path
	}

	clean, clean_err := filepath.clean(path, context.allocator)
	defer if clean_err == nil {
		delete(clean)
	}
	target := clean if clean_err == nil else path
	if os.is_dir(target) {
		return nil
	}

	missing := make([dynamic]string)
	defer delete(missing)

	cur := target
	for len(cur) > 0 && cur != "." {
		if os.is_dir(cur) {
			break
		}
		append(&missing, cur)
		parent := os.dir(cur)
		if parent == cur {
			break
		}
		cur = parent
	}

	for i := len(missing) - 1; i >= 0; i -= 1 {
		mk_err := os.make_directory(missing[i])
		if mk_err != nil && !os.is_dir(missing[i]) {
			return mk_err
		}
	}
	return nil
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

is_startup_enabled :: proc() -> bool {
	return _is_startup_enabled()
}

set_startup_enabled :: proc(enabled: bool, exe_path: string) -> bool {
	return _set_startup_enabled(enabled, exe_path)
}
