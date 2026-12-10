package sqlite3

import "base:runtime"
import "core:c"
import "core:reflect"
import "core:slice"
import "core:strings"

@(private)
check_rc :: proc(rc: Result_Code) -> Error {
	if rc == .OK {
		return nil
	}
	return rc
}

open :: proc(filename: string) -> (db: ^Sqlite3, err: Error) {
	c_filename, alloc_err := strings.clone_to_cstring(filename)
	if alloc_err != nil {
		return nil, alloc_err
	}
	defer delete(c_filename)

	rc := sqlite3_open(c_filename, &db)
	if rc != .OK {
		if db != nil {
			sqlite3_close_v2(db)
		}
		return nil, rc
	}
	return db, nil
}

open_v2 :: proc(filename: string, flags: Open_Flags, vfs: string = "") -> (db: ^Sqlite3, err: Error) {
	c_filename, alloc_err := strings.clone_to_cstring(filename)
	if alloc_err != nil {
		return nil, alloc_err
	}
	defer delete(c_filename)

	c_vfs: cstring
	if len(vfs) > 0 {
		vfs_err: runtime.Allocator_Error
		c_vfs, vfs_err = strings.clone_to_cstring(vfs)
		if vfs_err != nil {
			return nil, vfs_err
		}
	}
	defer if c_vfs != nil {
		delete(c_vfs)
	}

	rc := sqlite3_open_v2(c_filename, &db, flags, c_vfs)
	if rc != .OK {
		if db != nil {
			sqlite3_close_v2(db)
		}
		return nil, rc
	}
	return db, nil
}

close :: proc(db: ^Sqlite3) -> Error {
	if db == nil {
		return nil
	}
	return check_rc(sqlite3_close_v2(db))
}

exec :: proc(db: ^Sqlite3, sql: string, args: ..any) -> Error {
	if len(args) == 0 {
		c_sql, alloc_err := strings.clone_to_cstring(sql)
		if alloc_err != nil {
			return alloc_err
		}
		defer delete(c_sql)
		return check_rc(sqlite3_exec(db, c_sql, nil, nil, nil))
	}

	stmt, prep_err := prepare(db, sql)
	if prep_err != nil {
		return prep_err
	}
	defer finalize(stmt)

	if bind_err := bind_all(stmt, ..args); bind_err != nil {
		return bind_err
	}

	for {
		has_row, step_err := next_row(stmt)
		if step_err != nil {
			return step_err
		}
		if !has_row {
			break
		}
	}
	return nil
}

errmsg :: proc(db: ^Sqlite3, allocator := context.allocator) -> (string, Error) {
	c_msg := sqlite3_errmsg(db)
	if c_msg == nil {
		return "", nil
	}
	msg, alloc_err := strings.clone(string(c_msg), allocator)
	if alloc_err != nil {
		return "", alloc_err
	}
	return msg, nil
}

errcode :: proc(db: ^Sqlite3) -> Result_Code {
	return sqlite3_errcode(db)
}

extended_errcode :: proc(db: ^Sqlite3) -> Result_Code {
	return sqlite3_extended_errcode(db)
}

changes :: proc(db: ^Sqlite3) -> i64 {
	return i64(sqlite3_changes64(db))
}

total_changes :: proc(db: ^Sqlite3) -> i64 {
	return i64(sqlite3_total_changes64(db))
}

last_insert_rowid :: proc(db: ^Sqlite3) -> i64 {
	return i64(sqlite3_last_insert_rowid(db))
}

busy_timeout :: proc(db: ^Sqlite3, ms: i32) -> Error {
	return check_rc(sqlite3_busy_timeout(db, c.int(ms)))
}

begin :: proc(db: ^Sqlite3) -> Error {
	return exec(db, "BEGIN")
}

commit :: proc(db: ^Sqlite3) -> Error {
	return exec(db, "COMMIT")
}

rollback :: proc(db: ^Sqlite3) -> Error {
	return exec(db, "ROLLBACK")
}

prepare :: proc(db: ^Sqlite3, sql: string, flags: Prepare_Flags = {}) -> (stmt: ^Stmt, err: Error) {
	c_sql: cstring
	if len(sql) > 0 {
		c_sql = cstring(raw_data(sql))
	} else {
		empty: u8 = 0
		c_sql = cstring(&empty)
	}
	rc := sqlite3_prepare_v3(db, c_sql, c.int(len(sql)), flags, &stmt, nil)
	if rc != .OK {
		return nil, rc
	}
	return stmt, nil
}

finalize :: proc(stmt: ^Stmt) -> Error {
	if stmt == nil {
		return nil
	}
	return check_rc(sqlite3_finalize(stmt))
}

reset :: proc(stmt: ^Stmt) -> Error {
	return check_rc(sqlite3_reset(stmt))
}

clear_bindings :: proc(stmt: ^Stmt) -> Error {
	return check_rc(sqlite3_clear_bindings(stmt))
}

step :: proc(stmt: ^Stmt) -> (rc: Result_Code, err: Error) {
	rc = sqlite3_step(stmt)
	if rc == .ROW || rc == .DONE {
		return rc, nil
	}
	return rc, rc
}

next_row :: proc(stmt: ^Stmt) -> (has_row: bool, err: Error) {
	rc := sqlite3_step(stmt)
	if rc == .ROW {
		return true, nil
	}
	if rc == .DONE {
		return false, nil
	}
	return false, rc
}

bind_null :: proc(stmt: ^Stmt, index: int) -> Error {
	return check_rc(sqlite3_bind_null(stmt, c.int(index)))
}

bind_int :: proc(stmt: ^Stmt, index: int, val: int) -> Error {
	return check_rc(sqlite3_bind_int64(stmt, c.int(index), Int64(val)))
}

bind_i64 :: proc(stmt: ^Stmt, index: int, val: i64) -> Error {
	return check_rc(sqlite3_bind_int64(stmt, c.int(index), Int64(val)))
}

bind_f64 :: proc(stmt: ^Stmt, index: int, val: f64) -> Error {
	return check_rc(sqlite3_bind_double(stmt, c.int(index), val))
}

bind_bool :: proc(stmt: ^Stmt, index: int, val: bool) -> Error {
	v: c.int = 1 if val else 0
	return check_rc(sqlite3_bind_int(stmt, c.int(index), v))
}

bind_string :: proc(stmt: ^Stmt, index: int, val: string) -> Error {
	if len(val) == 0 {
		empty: u8 = 0
		return check_rc(sqlite3_bind_text(stmt, c.int(index), cstring(&empty), 0, SQLITE_STATIC))
	}
	return check_rc(sqlite3_bind_text(stmt, c.int(index), cstring(raw_data(val)), c.int(len(val)), SQLITE_TRANSIENT))
}

bind_bytes :: proc(stmt: ^Stmt, index: int, val: []u8) -> Error {
	if len(val) == 0 {
		empty: u8 = 0
		return check_rc(sqlite3_bind_blob(stmt, c.int(index), &empty, 0, SQLITE_STATIC))
	}
	return check_rc(sqlite3_bind_blob(stmt, c.int(index), raw_data(val), c.int(len(val)), SQLITE_TRANSIENT))
}

bind :: proc {
	bind_null,
	bind_int,
	bind_i64,
	bind_f64,
	bind_bool,
	bind_string,
	bind_bytes,
}

bind_parameter_index :: proc(stmt: ^Stmt, name: string) -> int {
	c_name, alloc_err := strings.clone_to_cstring(name)
	if alloc_err != nil {
		return 0
	}
	defer delete(c_name)
	return int(sqlite3_bind_parameter_index(stmt, c_name))
}

bind_named :: proc(stmt: ^Stmt, name: string, value: any) -> Error {
	idx := bind_parameter_index(stmt, name)
	if idx == 0 {
		return Result_Code.RANGE
	}
	return bind_any(stmt, idx, value)
}

bind_any :: proc(stmt: ^Stmt, index: int, value: any) -> Error {
	if value.id == nil || value.data == nil {
		return bind_null(stmt, index)
	}

	ti := runtime.type_info_base(type_info_of(value.id))

	if u, is_union := ti.variant.(^runtime.Type_Info_Union); is_union && !u.no_nil && len(u.variants) == 1 {
		if reflect.type_info_union_is_pure_maybe(u^) {
			ptr := (^rawptr)(value.data)^
			if ptr == nil {
				return bind_null(stmt, index)
			}
			return bind_any(stmt, index, any{value.data, u.variants[0].id})
		}
		tag := reflect.get_union_variant_raw_tag(value)
		if tag == 0 {
			return bind_null(stmt, index)
		}
		return bind_any(stmt, index, any{value.data, u.variants[0].id})
	}

	switch v in value {
	case int:
		return bind_int(stmt, index, v)
	case i8:
		return bind_i64(stmt, index, i64(v))
	case i16:
		return bind_i64(stmt, index, i64(v))
	case i32:
		return bind_i64(stmt, index, i64(v))
	case i64:
		return bind_i64(stmt, index, v)
	case uint:
		return bind_i64(stmt, index, i64(v))
	case u8:
		return bind_i64(stmt, index, i64(v))
	case u16:
		return bind_i64(stmt, index, i64(v))
	case u32:
		return bind_i64(stmt, index, i64(v))
	case u64:
		return bind_i64(stmt, index, i64(v))
	case f32:
		return bind_f64(stmt, index, f64(v))
	case f64:
		return bind_f64(stmt, index, v)
	case bool:
		return bind_bool(stmt, index, v)
	case string:
		return bind_string(stmt, index, v)
	case cstring:
		if v == nil {
			return bind_null(stmt, index)
		}
		return bind_string(stmt, index, string(v))
	case []u8:
		return bind_bytes(stmt, index, v)
	}

	#partial switch var in ti.variant {
	case ^runtime.Type_Info_Enum:
		if val, ok := reflect.as_i64(value); ok {
			return bind_i64(stmt, index, val)
		}
	case ^runtime.Type_Info_Integer:
		if val, ok := reflect.as_i64(value); ok {
			return bind_i64(stmt, index, val)
		}
	case ^runtime.Type_Info_Float:
		if val, ok := reflect.as_f64(value); ok {
			return bind_f64(stmt, index, val)
		}
	case ^runtime.Type_Info_Boolean:
		if val, ok := reflect.as_bool(value); ok {
			return bind_bool(stmt, index, val)
		}
	case ^runtime.Type_Info_String:
		if val, ok := reflect.as_string(value); ok {
			return bind_string(stmt, index, val)
		}
	case ^runtime.Type_Info_Slice:
		if var.elem.id == u8 {
			raw_slice := (^runtime.Raw_Slice)(value.data)^
			bytes := ([^]u8)(raw_slice.data)[:raw_slice.len]
			return bind_bytes(stmt, index, bytes)
		}
	}

	return Scan_Error.Invalid_Bind_Type
}

bind_all :: proc(stmt: ^Stmt, args: ..any) -> Error {
	for arg, i in args {
		if err := bind_any(stmt, i + 1, arg); err != nil {
			return err
		}
	}
	return nil
}

column_count :: proc(stmt: ^Stmt) -> int {
	return int(sqlite3_column_count(stmt))
}

column_name :: proc(stmt: ^Stmt, col: int, allocator := context.allocator) -> (string, Error) {
	c_name := sqlite3_column_name(stmt, c.int(col))
	if c_name == nil {
		return "", nil
	}
	name, alloc_err := strings.clone(string(c_name), allocator)
	if alloc_err != nil {
		return "", alloc_err
	}
	return name, nil
}

column_type :: proc(stmt: ^Stmt, col: int) -> Column_Type {
	return sqlite3_column_type(stmt, c.int(col))
}

column_is_null :: proc(stmt: ^Stmt, col: int) -> bool {
	return sqlite3_column_type(stmt, c.int(col)) == .NULL
}

column_int :: proc(stmt: ^Stmt, col: int) -> int {
	return int(sqlite3_column_int64(stmt, c.int(col)))
}

column_i64 :: proc(stmt: ^Stmt, col: int) -> i64 {
	return i64(sqlite3_column_int64(stmt, c.int(col)))
}

column_f64 :: proc(stmt: ^Stmt, col: int) -> f64 {
	return sqlite3_column_double(stmt, c.int(col))
}

column_bool :: proc(stmt: ^Stmt, col: int) -> bool {
	return sqlite3_column_int64(stmt, c.int(col)) != 0
}

column_string :: proc(stmt: ^Stmt, col: int, allocator := context.allocator) -> (string, Error) {
	if sqlite3_column_type(stmt, c.int(col)) == .NULL {
		return "", nil
	}
	text_ptr := sqlite3_column_text(stmt, c.int(col))
	n := int(sqlite3_column_bytes(stmt, c.int(col)))
	if text_ptr == nil || n <= 0 {
		return "", nil
	}
	res, alloc_err := strings.clone(string(text_ptr[:n]), allocator)
	if alloc_err != nil {
		return "", alloc_err
	}
	return res, nil
}

column_bytes :: proc(stmt: ^Stmt, col: int, allocator := context.allocator) -> ([]u8, Error) {
	if sqlite3_column_type(stmt, c.int(col)) == .NULL {
		return nil, nil
	}
	blob_ptr := sqlite3_column_blob(stmt, c.int(col))
	n := int(sqlite3_column_bytes(stmt, c.int(col)))
	if blob_ptr == nil || n <= 0 {
		return nil, nil
	}
	res, alloc_err := slice.clone(([^]u8)(blob_ptr)[:n], allocator)
	if alloc_err != nil {
		return nil, alloc_err
	}
	return res, nil
}
