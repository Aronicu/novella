package sqlite3

import "base:runtime"
import "core:c"
import "core:mem"
import "core:reflect"

@(private)
scan_scalar :: proc(stmt: ^Stmt, col: int, dst_ptr: rawptr, ti: ^runtime.Type_Info, allocator := context.allocator) -> Error {
	base := runtime.type_info_base(ti)

	if u, is_union := base.variant.(^runtime.Type_Info_Union); is_union && !u.no_nil && len(u.variants) == 1 {
		if column_is_null(stmt, col) {
			mem.zero(dst_ptr, base.size)
			return nil
		}
		inner_ti := u.variants[0]
		if err := scan_scalar(stmt, col, dst_ptr, inner_ti, allocator); err != nil {
			return err
		}
		if !reflect.type_info_union_is_pure_maybe(u^) {
			reflect.set_union_variant_raw_tag(any{dst_ptr, ti.id}, 1)
		}
		return nil
	}

	if column_is_null(stmt, col) {
		mem.zero(dst_ptr, base.size)
		return nil
	}

	col_type := column_type(stmt, col)

	#partial switch var in base.variant {
	case ^runtime.Type_Info_Integer:
		if col_type != .INTEGER && col_type != .FLOAT {
			return Scan_Error.Type_Mismatch
		}
		val := column_i64(stmt, col)
		switch base.size {
		case 1:
			if var.signed {
				(^i8)(dst_ptr)^ = i8(val)
			} else {
				(^u8)(dst_ptr)^ = u8(val)
			}
		case 2:
			if var.signed {
				(^i16)(dst_ptr)^ = i16(val)
			} else {
				(^u16)(dst_ptr)^ = u16(val)
			}
		case 4:
			if var.signed {
				(^i32)(dst_ptr)^ = i32(val)
			} else {
				(^u32)(dst_ptr)^ = u32(val)
			}
		case 8:
			if var.signed {
				(^i64)(dst_ptr)^ = val
			} else {
				(^u64)(dst_ptr)^ = u64(val)
			}
		case:
			return Scan_Error.Unsupported_Type
		}
		return nil

	case ^runtime.Type_Info_Enum:
		if col_type != .INTEGER {
			return Scan_Error.Type_Mismatch
		}
		return scan_scalar(stmt, col, dst_ptr, var.base, allocator)

	case ^runtime.Type_Info_Float:
		if col_type != .FLOAT && col_type != .INTEGER {
			return Scan_Error.Type_Mismatch
		}
		val := column_f64(stmt, col)
		switch base.size {
		case 4:
			(^f32)(dst_ptr)^ = f32(val)
		case 8:
			(^f64)(dst_ptr)^ = val
		case:
			return Scan_Error.Unsupported_Type
		}
		return nil

	case ^runtime.Type_Info_Boolean:
		if col_type != .INTEGER {
			return Scan_Error.Type_Mismatch
		}
		val := column_bool(stmt, col)
		(^bool)(dst_ptr)^ = val
		return nil

	case ^runtime.Type_Info_String:
		if var.encoding != .UTF_8 || var.is_cstring {
			return Scan_Error.Unsupported_Type
		}
		if col_type != .TEXT && col_type != .BLOB {
			return Scan_Error.Type_Mismatch
		}
		s, err := column_string(stmt, col, allocator)
		if err != nil {
			return err
		}
		(^string)(dst_ptr)^ = s
		return nil

	case ^runtime.Type_Info_Slice:
		if var.elem.id != u8 {
			return Scan_Error.Unsupported_Type
		}
		if col_type != .BLOB && col_type != .TEXT {
			return Scan_Error.Type_Mismatch
		}
		b, err := column_bytes(stmt, col, allocator)
		if err != nil {
			return err
		}
		(^[]u8)(dst_ptr)^ = b
		return nil
	}

	return Scan_Error.Unsupported_Type
}

@(private)
is_supported_scalar_or_maybe :: proc(ti: ^runtime.Type_Info) -> bool {
	base := runtime.type_info_base(ti)
	if u, is_union := base.variant.(^runtime.Type_Info_Union); is_union && !u.no_nil && len(u.variants) == 1 {
		return is_supported_scalar_or_maybe(u.variants[0])
	}
	#partial switch var in base.variant {
	case ^runtime.Type_Info_Integer, ^runtime.Type_Info_Float, ^runtime.Type_Info_Boolean, ^runtime.Type_Info_Enum:
		return true
	case ^runtime.Type_Info_String:
		return var.encoding == .UTF_8 && !var.is_cstring
	case ^runtime.Type_Info_Slice:
		return var.elem.id == u8
	}
	return false
}

scan_row :: proc(stmt: ^Stmt, dest: ^$T, allocator := context.allocator) -> Error {
	ti := type_info_of(T)
	base := runtime.type_info_base(ti)

	if s_info, is_struct := base.variant.(^runtime.Type_Info_Struct); is_struct && .raw_union not_in s_info.flags {
		col_cnt := column_count(stmt)
		fields := reflect.struct_fields_zipped(T)

		for field in fields {
			if tag_val, has_tag := reflect.struct_tag_lookup(field.tag, "sqlite"); has_tag && tag_val == "-" {
				continue
			}

			target_name := field.name
			if tag_val, has_tag := reflect.struct_tag_lookup(field.tag, "sqlite"); has_tag && len(tag_val) > 0 {
				target_name = tag_val
			}

			for col := 0; col < col_cnt; col += 1 {
				c_name := sqlite3_column_name(stmt, c.int(col))
				if c_name == nil {
					continue
				}
				if string(c_name) == target_name {
					field_ptr := rawptr(uintptr(dest) + field.offset)
					if err := scan_scalar(stmt, col, field_ptr, field.type, allocator); err != nil {
						return err
					}
					break
				}
			}
		}
		return nil
	}

	if is_supported_scalar_or_maybe(ti) {
		if column_count(stmt) < 1 {
			return Scan_Error.Column_Out_Of_Range
		}
		return scan_scalar(stmt, 0, dest, ti, allocator)
	}

	return Scan_Error.Not_A_Struct_Or_Scalar
}

query_one :: proc(db: ^Sqlite3, $T: typeid, sql: string, args: ..any, allocator := context.allocator) -> (result: T, found: bool, err: Error) {
	stmt, prep_err := prepare(db, sql)
	if prep_err != nil {
		return result, false, prep_err
	}
	defer finalize(stmt)

	if bind_err := bind_all(stmt, ..args); bind_err != nil {
		return result, false, bind_err
	}

	has_row, step_err := next_row(stmt)
	if step_err != nil {
		return result, false, step_err
	}
	if !has_row {
		return result, false, nil
	}

	if scan_err := scan_row(stmt, &result, allocator); scan_err != nil {
		return result, false, scan_err
	}
	return result, true, nil
}

query_all :: proc(db: ^Sqlite3, $T: typeid, sql: string, args: ..any, allocator := context.allocator) -> (results: []T, err: Error) {
	stmt, prep_err := prepare(db, sql)
	if prep_err != nil {
		return nil, prep_err
	}
	defer finalize(stmt)

	if bind_err := bind_all(stmt, ..args); bind_err != nil {
		return nil, bind_err
	}

	rows, make_err := make([dynamic]T, 0, 8, allocator)
	if make_err != nil {
		return nil, make_err
	}

	for {
		has_row, step_err := next_row(stmt)
		if step_err != nil {
			delete(rows)
			return nil, step_err
		}
		if !has_row {
			break
		}

		row: T
		if scan_err := scan_row(stmt, &row, allocator); scan_err != nil {
			delete(rows)
			return nil, scan_err
		}
		_, append_err := append(&rows, row)
		if append_err != nil {
			delete(rows)
			return nil, append_err
		}
	}

	return rows[:], nil
}
