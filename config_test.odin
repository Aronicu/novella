package main

import "core:net"
import "core:os"
import "core:strings"
import "core:testing"

@(test)
test_config_roundtrip :: proc(t: ^testing.T) {
	path := ".test_novella_config.json"
	_ = os.remove(path)
	defer os.remove(path)

	def_cfg, loaded := load_config(path)
	defer destroy_config(&def_cfg)
	testing.expect(t, !loaded)
	testing.expect_value(t, def_cfg.port, 3000)
	testing.expect_value(t, def_cfg.bind_address, "0.0.0.0")
	testing.expect_value(t, def_cfg.library_dir, "library")

	custom := Config{
		port         = 8085,
		bind_address = "127.0.0.1",
		library_dir  = "D:\\Books\\LightNovels",
	}
	testing.expect(t, save_config(path, custom))

	reloaded, loaded2 := load_config(path)
	defer destroy_config(&reloaded)
	testing.expect(t, loaded2)
	testing.expect_value(t, reloaded.port, 8085)
	testing.expect_value(t, reloaded.bind_address, "127.0.0.1")
	testing.expect_value(t, reloaded.library_dir, "D:\\Books\\LightNovels")
}

@(test)
test_config_validation_and_paths :: proc(t: ^testing.T) {
	_, ok_low := validate_config(Config{port = 0, bind_address = "0.0.0.0", library_dir = "library"})
	testing.expect(t, !ok_low)

	_, ok_high := validate_config(Config{port = 70000, bind_address = "0.0.0.0", library_dir = "library"})
	testing.expect(t, !ok_high)

	_, ok_addr := validate_config(Config{port = 3000, bind_address = "192.168.1.5", library_dir = "library"})
	testing.expect(t, !ok_addr)

	_, ok_lib := validate_config(Config{port = 3000, bind_address = "0.0.0.0", library_dir = "   "})
	testing.expect(t, !ok_lib)

	_, ok_valid := validate_config(Config{port = 4000, bind_address = "127.0.0.1", library_dir = "books"})
	testing.expect(t, ok_valid)

	testing.expect_value(t, bind_address_to_ip4("0.0.0.0"), net.IP4_Any)
	testing.expect_value(t, bind_address_to_ip4("127.0.0.1"), net.IP4_Loopback)

	rel := resolve_path_from_base("C:\\Novella", "library")
	defer delete(rel)
	testing.expect(t, strings.has_prefix(rel, "C:\\Novella") || strings.has_prefix(rel, "C:/Novella"))
	testing.expect(t, strings.has_suffix(rel, "library"))

	abs := resolve_path_from_base("C:\\Novella", "D:\\MyBooks")
	defer delete(abs)
	testing.expect(t, strings.has_prefix(abs, "D:"))
	testing.expect(t, strings.has_suffix(abs, "MyBooks"))
}

@(test)
test_ensure_dir_all :: proc(t: ^testing.T) {
	base := ".test_ensure_dir_all_root"
	_ = os.remove_all(base)
	defer os.remove_all(base)

	nested := ".test_ensure_dir_all_root/a/b/c"
	testing.expect_value(t, ensure_dir_all(nested), nil)
	testing.expect(t, os.is_dir(nested))
	testing.expect_value(t, ensure_dir_all(nested), nil)

	file_path := ".test_ensure_dir_all_root/a/file.txt"
	testing.expect_value(t, os.write_entire_file(file_path, transmute([]u8)string("hi")), nil)
	testing.expect(t, ensure_dir_all(file_path) != nil)
	testing.expect(t, ensure_dir_all("") != nil)
}
