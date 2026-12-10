package sqlite3

import "core:c"

SQLITE3_SHARED :: #config(SQLITE3_SHARED, false)

when SQLITE3_SHARED {
	foreign import lib "system:sqlite3"
} else when ODIN_OS == .Windows {
	when !#exists("lib/sqlite3.lib") {
		#panic("Could not find lib/sqlite3.lib; run build.bat to compile sqlite3")
	}
	foreign import lib "lib/sqlite3.lib"
} else when ODIN_OS == .Linux {
	when !#exists("lib/libsqlite3.a") {
		#panic("Could not find lib/libsqlite3.a; run build.sh to compile sqlite3")
	}
	foreign import lib {
		"lib/libsqlite3.a",
		"system:pthread",
		"system:dl",
		"system:m",
	}
} else when ODIN_OS == .Darwin {
	when !#exists("lib/darwin/libsqlite3.a") {
		#panic("Could not find lib/darwin/libsqlite3.a; run build.sh to compile sqlite3")
	}
	foreign import lib "lib/darwin/libsqlite3.a"
} else {
	foreign import lib "system:sqlite3"
}

@(default_calling_convention = "c")
foreign lib {
	sqlite3_temp_directory: [^]c.char
	sqlite3_data_directory: [^]c.char

	sqlite3_libversion :: proc() -> cstring ---
	sqlite3_sourceid :: proc() -> cstring ---
	sqlite3_libversion_number :: proc() -> c.int ---
	sqlite3_compileoption_used :: proc(zOptName: cstring) -> c.int ---
	sqlite3_compileoption_get :: proc(N: c.int) -> cstring ---
	sqlite3_threadsafe :: proc() -> c.int ---

	sqlite3_close :: proc(db: ^Sqlite3) -> Result_Code ---
	sqlite3_close_v2 :: proc(db: ^Sqlite3) -> Result_Code ---
	sqlite3_exec :: proc(db: ^Sqlite3, sql: cstring, callback: Exec_Callback, arg: rawptr, errmsg: ^[^]c.char) -> Result_Code ---

	sqlite3_initialize :: proc() -> Result_Code ---
	sqlite3_shutdown :: proc() -> Result_Code ---
	sqlite3_os_init :: proc() -> Result_Code ---
	sqlite3_os_end :: proc() -> Result_Code ---

	sqlite3_config :: proc(op: Config_Option, #c_vararg args: ..any) -> Result_Code ---
	sqlite3_db_config :: proc(db: ^Sqlite3, op: DB_Config_Option, #c_vararg args: ..any) -> Result_Code ---
	sqlite3_extended_result_codes :: proc(db: ^Sqlite3, onoff: c.int) -> Result_Code ---

	sqlite3_last_insert_rowid :: proc(db: ^Sqlite3) -> Int64 ---
	sqlite3_set_last_insert_rowid :: proc(db: ^Sqlite3, rowid: Int64) ---
	sqlite3_changes :: proc(db: ^Sqlite3) -> c.int ---
	sqlite3_changes64 :: proc(db: ^Sqlite3) -> Int64 ---
	sqlite3_total_changes :: proc(db: ^Sqlite3) -> c.int ---
	sqlite3_total_changes64 :: proc(db: ^Sqlite3) -> Int64 ---
	sqlite3_interrupt :: proc(db: ^Sqlite3) ---
	sqlite3_is_interrupted :: proc(db: ^Sqlite3) -> c.int ---
	sqlite3_complete :: proc(sql: cstring) -> c.int ---
	sqlite3_complete16 :: proc(sql: rawptr) -> c.int ---
	sqlite3_incomplete :: proc(sql: cstring) -> Int64 ---

	sqlite3_busy_handler :: proc(db: ^Sqlite3, callback: Busy_Handler_Proc, arg: rawptr) -> Result_Code ---
	sqlite3_busy_timeout :: proc(db: ^Sqlite3, ms: c.int) -> Result_Code ---
	sqlite3_setlk_timeout :: proc(db: ^Sqlite3, ms: c.int, flags: c.int) -> Result_Code ---

	sqlite3_get_table :: proc(db: ^Sqlite3, zSql: cstring, pazResult: ^[^]cstring, pnRow: ^c.int, pnColumn: ^c.int, pzErrmsg: ^[^]c.char) -> Result_Code ---
	sqlite3_free_table :: proc(result: [^]cstring) ---

	sqlite3_mprintf :: proc(zFormat: cstring, #c_vararg args: ..any) -> [^]c.char ---
	sqlite3_snprintf :: proc(n: c.int, zBuf: [^]c.char, zFormat: cstring, #c_vararg args: ..any) -> [^]c.char ---
	sqlite3_malloc :: proc(size: c.int) -> rawptr ---
	sqlite3_malloc64 :: proc(size: UInt64) -> rawptr ---
	sqlite3_realloc :: proc(ptr: rawptr, size: c.int) -> rawptr ---
	sqlite3_realloc64 :: proc(ptr: rawptr, size: UInt64) -> rawptr ---
	sqlite3_free :: proc(ptr: rawptr) ---
	sqlite3_msize :: proc(ptr: rawptr) -> UInt64 ---
	sqlite3_memory_used :: proc() -> Int64 ---
	sqlite3_memory_highwater :: proc(resetFlag: c.int) -> Int64 ---
	sqlite3_randomness :: proc(N: c.int, P: rawptr) ---

	sqlite3_set_authorizer :: proc(db: ^Sqlite3, xAuth: Auth_Callback, pUserData: rawptr) -> Result_Code ---
	sqlite3_trace_v2 :: proc(db: ^Sqlite3, uMask: Trace_Events, xCallback: Trace_V2_Callback, pCtx: rawptr) -> Result_Code ---
	sqlite3_progress_handler :: proc(db: ^Sqlite3, nOps: c.int, xProgress: Progress_Handler_Proc, pArg: rawptr) ---

	sqlite3_open :: proc(filename: cstring, ppDb: ^^Sqlite3) -> Result_Code ---
	sqlite3_open16 :: proc(filename: rawptr, ppDb: ^^Sqlite3) -> Result_Code ---
	sqlite3_open_v2 :: proc(filename: cstring, ppDb: ^^Sqlite3, flags: Open_Flags, zVfs: cstring) -> Result_Code ---

	sqlite3_uri_parameter :: proc(z: Filename, zParam: cstring) -> cstring ---
	sqlite3_uri_boolean :: proc(z: Filename, zParam: cstring, bDefault: c.int) -> c.int ---
	sqlite3_uri_int64 :: proc(z: Filename, zParam: cstring, bDefault: Int64) -> Int64 ---
	sqlite3_uri_key :: proc(z: Filename, N: c.int) -> cstring ---
	sqlite3_filename_database :: proc(z: Filename) -> cstring ---
	sqlite3_filename_journal :: proc(z: Filename) -> cstring ---
	sqlite3_filename_wal :: proc(z: Filename) -> cstring ---
	sqlite3_database_file_object :: proc(zName: cstring) -> ^File ---
	sqlite3_create_filename :: proc(zDatabase: cstring, zJournal: cstring, zWal: cstring, nParam: c.int, azParam: [^]cstring) -> Filename ---
	sqlite3_free_filename :: proc(z: Filename) ---

	sqlite3_errcode :: proc(db: ^Sqlite3) -> Result_Code ---
	sqlite3_extended_errcode :: proc(db: ^Sqlite3) -> Result_Code ---
	sqlite3_errmsg :: proc(db: ^Sqlite3) -> cstring ---
	sqlite3_errmsg16 :: proc(db: ^Sqlite3) -> rawptr ---
	sqlite3_errstr :: proc(rc: Result_Code) -> cstring ---
	sqlite3_error_offset :: proc(db: ^Sqlite3) -> c.int ---
	sqlite3_set_errmsg :: proc(db: ^Sqlite3, errcode: Result_Code, zErrMsg: cstring) -> Result_Code ---

	sqlite3_limit :: proc(db: ^Sqlite3, id: Limit_Category, newVal: c.int) -> c.int ---

	sqlite3_prepare :: proc(db: ^Sqlite3, zSql: cstring, nByte: c.int, ppStmt: ^^Stmt, pzTail: ^cstring) -> Result_Code ---
	sqlite3_prepare_v2 :: proc(db: ^Sqlite3, zSql: cstring, nByte: c.int, ppStmt: ^^Stmt, pzTail: ^cstring) -> Result_Code ---
	sqlite3_prepare_v3 :: proc(db: ^Sqlite3, zSql: cstring, nByte: c.int, prepFlags: Prepare_Flags, ppStmt: ^^Stmt, pzTail: ^cstring) -> Result_Code ---
	sqlite3_prepare16 :: proc(db: ^Sqlite3, zSql: rawptr, nByte: c.int, ppStmt: ^^Stmt, pzTail: ^rawptr) -> Result_Code ---
	sqlite3_prepare16_v2 :: proc(db: ^Sqlite3, zSql: rawptr, nByte: c.int, ppStmt: ^^Stmt, pzTail: ^rawptr) -> Result_Code ---
	sqlite3_prepare16_v3 :: proc(db: ^Sqlite3, zSql: rawptr, nByte: c.int, prepFlags: Prepare_Flags, ppStmt: ^^Stmt, pzTail: ^rawptr) -> Result_Code ---

	sqlite3_sql :: proc(pStmt: ^Stmt) -> cstring ---
	sqlite3_expanded_sql :: proc(pStmt: ^Stmt) -> [^]c.char ---
	sqlite3_stmt_readonly :: proc(pStmt: ^Stmt) -> c.int ---
	sqlite3_stmt_isexplain :: proc(pStmt: ^Stmt) -> c.int ---
	sqlite3_stmt_explain :: proc(pStmt: ^Stmt, eMode: c.int) -> Result_Code ---
	sqlite3_stmt_busy :: proc(pStmt: ^Stmt) -> c.int ---

	sqlite3_bind_blob :: proc(pStmt: ^Stmt, idx: c.int, data: rawptr, n: c.int, xDel: Destructor_Proc) -> Result_Code ---
	sqlite3_bind_blob64 :: proc(pStmt: ^Stmt, idx: c.int, data: rawptr, n: UInt64, xDel: Destructor_Proc) -> Result_Code ---
	sqlite3_bind_double :: proc(pStmt: ^Stmt, idx: c.int, val: f64) -> Result_Code ---
	sqlite3_bind_int :: proc(pStmt: ^Stmt, idx: c.int, val: c.int) -> Result_Code ---
	sqlite3_bind_int64 :: proc(pStmt: ^Stmt, idx: c.int, val: Int64) -> Result_Code ---
	sqlite3_bind_null :: proc(pStmt: ^Stmt, idx: c.int) -> Result_Code ---
	sqlite3_bind_text :: proc(pStmt: ^Stmt, idx: c.int, text: cstring, n: c.int, xDel: Destructor_Proc) -> Result_Code ---
	sqlite3_bind_text16 :: proc(pStmt: ^Stmt, idx: c.int, text: rawptr, n: c.int, xDel: Destructor_Proc) -> Result_Code ---
	sqlite3_bind_text64 :: proc(pStmt: ^Stmt, idx: c.int, text: cstring, n: UInt64, xDel: Destructor_Proc, encoding: c.uchar) -> Result_Code ---
	sqlite3_bind_value :: proc(pStmt: ^Stmt, idx: c.int, val: ^Value) -> Result_Code ---
	sqlite3_bind_pointer :: proc(pStmt: ^Stmt, idx: c.int, ptr: rawptr, type_name: cstring, xDel: Destructor_Proc) -> Result_Code ---
	sqlite3_bind_zeroblob :: proc(pStmt: ^Stmt, idx: c.int, n: c.int) -> Result_Code ---
	sqlite3_bind_zeroblob64 :: proc(pStmt: ^Stmt, idx: c.int, n: UInt64) -> Result_Code ---
	sqlite3_bind_parameter_count :: proc(pStmt: ^Stmt) -> c.int ---
	sqlite3_bind_parameter_name :: proc(pStmt: ^Stmt, idx: c.int) -> cstring ---
	sqlite3_bind_parameter_index :: proc(pStmt: ^Stmt, zName: cstring) -> c.int ---
	sqlite3_clear_bindings :: proc(pStmt: ^Stmt) -> Result_Code ---

	sqlite3_column_count :: proc(pStmt: ^Stmt) -> c.int ---
	sqlite3_column_name :: proc(pStmt: ^Stmt, N: c.int) -> cstring ---
	sqlite3_column_name16 :: proc(pStmt: ^Stmt, N: c.int) -> rawptr ---
	sqlite3_column_decltype :: proc(pStmt: ^Stmt, N: c.int) -> cstring ---
	sqlite3_column_decltype16 :: proc(pStmt: ^Stmt, N: c.int) -> rawptr ---
	sqlite3_step :: proc(pStmt: ^Stmt) -> Result_Code ---
	sqlite3_data_count :: proc(pStmt: ^Stmt) -> c.int ---
	sqlite3_column_blob :: proc(pStmt: ^Stmt, iCol: c.int) -> rawptr ---
	sqlite3_column_double :: proc(pStmt: ^Stmt, iCol: c.int) -> f64 ---
	sqlite3_column_int :: proc(pStmt: ^Stmt, iCol: c.int) -> c.int ---
	sqlite3_column_int64 :: proc(pStmt: ^Stmt, iCol: c.int) -> Int64 ---
	sqlite3_column_text :: proc(pStmt: ^Stmt, iCol: c.int) -> [^]u8 ---
	sqlite3_column_text16 :: proc(pStmt: ^Stmt, iCol: c.int) -> rawptr ---
	sqlite3_column_value :: proc(pStmt: ^Stmt, iCol: c.int) -> ^Value ---
	sqlite3_column_bytes :: proc(pStmt: ^Stmt, iCol: c.int) -> c.int ---
	sqlite3_column_bytes16 :: proc(pStmt: ^Stmt, iCol: c.int) -> c.int ---
	sqlite3_column_type :: proc(pStmt: ^Stmt, iCol: c.int) -> Column_Type ---
	sqlite3_finalize :: proc(pStmt: ^Stmt) -> Result_Code ---
	sqlite3_reset :: proc(pStmt: ^Stmt) -> Result_Code ---

	sqlite3_create_function :: proc(db: ^Sqlite3, zFunctionName: cstring, nArg: c.int, eTextRep: c.int, pApp: rawptr, xFunc: Func_Proc, xStep: Step_Proc, xFinal: Final_Proc) -> Result_Code ---
	sqlite3_create_function16 :: proc(db: ^Sqlite3, zFunctionName: rawptr, nArg: c.int, eTextRep: c.int, pApp: rawptr, xFunc: Func_Proc, xStep: Step_Proc, xFinal: Final_Proc) -> Result_Code ---
	sqlite3_create_function_v2 :: proc(db: ^Sqlite3, zFunctionName: cstring, nArg: c.int, eTextRep: c.int, pApp: rawptr, xFunc: Func_Proc, xStep: Step_Proc, xFinal: Final_Proc, xDestroy: Destructor_Proc) -> Result_Code ---
	sqlite3_create_window_function :: proc(db: ^Sqlite3, zFunctionName: cstring, nArg: c.int, eTextRep: c.int, pApp: rawptr, xStep: Step_Proc, xFinal: Final_Proc, xValue: Value_Proc, xInverse: Inverse_Proc, xDestroy: Destructor_Proc) -> Result_Code ---

	sqlite3_value_blob :: proc(val: ^Value) -> rawptr ---
	sqlite3_value_double :: proc(val: ^Value) -> f64 ---
	sqlite3_value_int :: proc(val: ^Value) -> c.int ---
	sqlite3_value_int64 :: proc(val: ^Value) -> Int64 ---
	sqlite3_value_pointer :: proc(val: ^Value, type_name: cstring) -> rawptr ---
	sqlite3_value_text :: proc(val: ^Value) -> [^]u8 ---
	sqlite3_value_text16 :: proc(val: ^Value) -> rawptr ---
	sqlite3_value_text16le :: proc(val: ^Value) -> rawptr ---
	sqlite3_value_text16be :: proc(val: ^Value) -> rawptr ---
	sqlite3_value_bytes :: proc(val: ^Value) -> c.int ---
	sqlite3_value_bytes16 :: proc(val: ^Value) -> c.int ---
	sqlite3_value_type :: proc(val: ^Value) -> Column_Type ---
	sqlite3_value_numeric_type :: proc(val: ^Value) -> Column_Type ---
	sqlite3_value_nochange :: proc(val: ^Value) -> c.int ---
	sqlite3_value_frombind :: proc(val: ^Value) -> c.int ---
	sqlite3_value_encoding :: proc(val: ^Value) -> Text_Encoding ---
	sqlite3_value_subtype :: proc(val: ^Value) -> c.uint ---
	sqlite3_value_dup :: proc(val: ^Value) -> ^Value ---
	sqlite3_value_free :: proc(val: ^Value) ---

	sqlite3_aggregate_context :: proc(ctx: ^Context, nBytes: c.int) -> rawptr ---
	sqlite3_user_data :: proc(ctx: ^Context) -> rawptr ---
	sqlite3_context_db_handle :: proc(ctx: ^Context) -> ^Sqlite3 ---
	sqlite3_get_auxdata :: proc(ctx: ^Context, N: c.int) -> rawptr ---
	sqlite3_set_auxdata :: proc(ctx: ^Context, N: c.int, data: rawptr, xDel: Destructor_Proc) ---
	sqlite3_get_clientdata :: proc(db: ^Sqlite3, name: cstring) -> rawptr ---
	sqlite3_set_clientdata :: proc(db: ^Sqlite3, name: cstring, data: rawptr, xDel: Destructor_Proc) -> Result_Code ---

	sqlite3_result_blob :: proc(ctx: ^Context, data: rawptr, n: c.int, xDel: Destructor_Proc) ---
	sqlite3_result_blob64 :: proc(ctx: ^Context, data: rawptr, n: UInt64, xDel: Destructor_Proc) ---
	sqlite3_result_double :: proc(ctx: ^Context, val: f64) ---
	sqlite3_result_error :: proc(ctx: ^Context, msg: cstring, n: c.int) ---
	sqlite3_result_error16 :: proc(ctx: ^Context, msg: rawptr, n: c.int) ---
	sqlite3_result_error_toobig :: proc(ctx: ^Context) ---
	sqlite3_result_error_nomem :: proc(ctx: ^Context) ---
	sqlite3_result_error_code :: proc(ctx: ^Context, code: Result_Code) ---
	sqlite3_result_int :: proc(ctx: ^Context, val: c.int) ---
	sqlite3_result_int64 :: proc(ctx: ^Context, val: Int64) ---
	sqlite3_result_null :: proc(ctx: ^Context) ---
	sqlite3_result_text :: proc(ctx: ^Context, text: cstring, n: c.int, xDel: Destructor_Proc) ---
	sqlite3_result_text64 :: proc(ctx: ^Context, z: cstring, n: UInt64, xDel: Destructor_Proc, encoding: c.uchar) ---
	sqlite3_result_text16 :: proc(ctx: ^Context, text: rawptr, n: c.int, xDel: Destructor_Proc) ---
	sqlite3_result_text16le :: proc(ctx: ^Context, text: rawptr, n: c.int, xDel: Destructor_Proc) ---
	sqlite3_result_text16be :: proc(ctx: ^Context, text: rawptr, n: c.int, xDel: Destructor_Proc) ---
	sqlite3_result_value :: proc(ctx: ^Context, val: ^Value) ---
	sqlite3_result_pointer :: proc(ctx: ^Context, ptr: rawptr, type_name: cstring, xDel: Destructor_Proc) ---
	sqlite3_result_zeroblob :: proc(ctx: ^Context, n: c.int) ---
	sqlite3_result_zeroblob64 :: proc(ctx: ^Context, n: UInt64) -> Result_Code ---
	sqlite3_result_subtype :: proc(ctx: ^Context, subtype: c.uint) ---

	sqlite3_create_collation :: proc(db: ^Sqlite3, zName: cstring, eTextRep: c.int, pArg: rawptr, xCompare: Collation_Compare_Proc) -> Result_Code ---
	sqlite3_create_collation_v2 :: proc(db: ^Sqlite3, zName: cstring, eTextRep: c.int, pArg: rawptr, xCompare: Collation_Compare_Proc, xDestroy: Destructor_Proc) -> Result_Code ---
	sqlite3_create_collation16 :: proc(db: ^Sqlite3, zName: rawptr, eTextRep: c.int, pArg: rawptr, xCompare: Collation_Compare_Proc) -> Result_Code ---
	sqlite3_collation_needed :: proc(db: ^Sqlite3, pArg: rawptr, xCollNeeded: Collation_Needed_Proc) -> Result_Code ---
	sqlite3_collation_needed16 :: proc(db: ^Sqlite3, pArg: rawptr, xCollNeeded: Collation_Needed16_Proc) -> Result_Code ---

	sqlite3_sleep :: proc(ms: c.int) -> c.int ---
	sqlite3_get_autocommit :: proc(db: ^Sqlite3) -> c.int ---
	sqlite3_db_handle :: proc(pStmt: ^Stmt) -> ^Sqlite3 ---
	sqlite3_db_name :: proc(db: ^Sqlite3, N: c.int) -> cstring ---
	sqlite3_db_filename :: proc(db: ^Sqlite3, zDbName: cstring) -> Filename ---
	sqlite3_db_readonly :: proc(db: ^Sqlite3, zDbName: cstring) -> c.int ---
	sqlite3_txn_state :: proc(db: ^Sqlite3, zSchema: cstring) -> Txn_State ---
	sqlite3_next_stmt :: proc(pDb: ^Sqlite3, pStmt: ^Stmt) -> ^Stmt ---

	sqlite3_commit_hook :: proc(db: ^Sqlite3, xCallback: Commit_Hook_Proc, pArg: rawptr) -> rawptr ---
	sqlite3_rollback_hook :: proc(db: ^Sqlite3, xCallback: Rollback_Hook_Proc, pArg: rawptr) -> rawptr ---
	sqlite3_autovacuum_pages :: proc(db: ^Sqlite3, xCallback: Autovacuum_Pages_Proc, pArg: rawptr, xDel: Destructor_Proc) -> Result_Code ---
	sqlite3_update_hook :: proc(db: ^Sqlite3, xCallback: Update_Hook_Proc, pArg: rawptr) -> rawptr ---

	sqlite3_enable_shared_cache :: proc(enable: c.int) -> Result_Code ---
	sqlite3_release_memory :: proc(bytes: c.int) -> c.int ---
	sqlite3_db_release_memory :: proc(db: ^Sqlite3) -> Result_Code ---
	sqlite3_soft_heap_limit64 :: proc(N: Int64) -> Int64 ---
	sqlite3_hard_heap_limit64 :: proc(N: Int64) -> Int64 ---

	sqlite3_load_extension :: proc(db: ^Sqlite3, zFile: cstring, zProc: cstring, pzErrMsg: ^[^]c.char) -> Result_Code ---
	sqlite3_enable_load_extension :: proc(db: ^Sqlite3, onoff: c.int) -> Result_Code ---
	sqlite3_auto_extension :: proc(xEntryPoint: Auto_Extension_Proc) -> Result_Code ---
	sqlite3_cancel_auto_extension :: proc(xEntryPoint: Auto_Extension_Proc) -> c.int ---
	sqlite3_reset_auto_extension :: proc() ---

	sqlite3_create_module :: proc(db: ^Sqlite3, zName: cstring, p: ^Module, pClientData: rawptr) -> Result_Code ---
	sqlite3_create_module_v2 :: proc(db: ^Sqlite3, zName: cstring, p: ^Module, pClientData: rawptr, xDestroy: Destructor_Proc) -> Result_Code ---
	sqlite3_drop_modules :: proc(db: ^Sqlite3, azKeep: [^]cstring) -> Result_Code ---
	sqlite3_declare_vtab :: proc(db: ^Sqlite3, zSQL: cstring) -> Result_Code ---
	sqlite3_overload_function :: proc(db: ^Sqlite3, zFuncName: cstring, nArg: c.int) -> Result_Code ---

	sqlite3_blob_open :: proc(db: ^Sqlite3, zDb: cstring, zTable: cstring, zColumn: cstring, iRow: Int64, flags: c.int, ppBlob: ^^Blob) -> Result_Code ---
	sqlite3_blob_reopen :: proc(blob: ^Blob, rowid: Int64) -> Result_Code ---
	sqlite3_blob_close :: proc(blob: ^Blob) -> Result_Code ---
	sqlite3_blob_bytes :: proc(blob: ^Blob) -> c.int ---
	sqlite3_blob_read :: proc(blob: ^Blob, Z: rawptr, N: c.int, iOffset: c.int) -> Result_Code ---
	sqlite3_blob_write :: proc(blob: ^Blob, z: rawptr, n: c.int, iOffset: c.int) -> Result_Code ---

	sqlite3_vfs_find :: proc(zVfsName: cstring) -> ^VFS ---
	sqlite3_vfs_register :: proc(vfs: ^VFS, makeDflt: c.int) -> Result_Code ---
	sqlite3_vfs_unregister :: proc(vfs: ^VFS) -> Result_Code ---

	sqlite3_mutex_alloc :: proc(id: Mutex_Type) -> ^Mutex ---
	sqlite3_mutex_free :: proc(m: ^Mutex) ---
	sqlite3_mutex_enter :: proc(m: ^Mutex) ---
	sqlite3_mutex_try :: proc(m: ^Mutex) -> Result_Code ---
	sqlite3_mutex_leave :: proc(m: ^Mutex) ---
	sqlite3_db_mutex :: proc(db: ^Sqlite3) -> ^Mutex ---

	sqlite3_file_control :: proc(db: ^Sqlite3, zDbName: cstring, op: File_Control_Op, pArg: rawptr) -> Result_Code ---
	sqlite3_test_control :: proc(op: c.int, #c_vararg args: ..any) -> c.int ---

	sqlite3_keyword_count :: proc() -> c.int ---
	sqlite3_keyword_name :: proc(idx: c.int, pzName: ^cstring, pnName: ^c.int) -> Result_Code ---
	sqlite3_keyword_check :: proc(zName: cstring, len: c.int) -> c.int ---

	sqlite3_str_new :: proc(db: ^Sqlite3) -> ^Str ---
	sqlite3_str_finish :: proc(s: ^Str) -> [^]c.char ---
	sqlite3_str_free :: proc(s: ^Str) ---
	sqlite3_result_str :: proc(ctx: ^Context, s: ^Str, nByte: c.int) ---
	sqlite3_str_appendf :: proc(s: ^Str, zFormat: cstring, #c_vararg args: ..any) ---
	sqlite3_str_append :: proc(s: ^Str, zIn: cstring, N: c.int) ---
	sqlite3_str_appendall :: proc(s: ^Str, zIn: cstring) ---
	sqlite3_str_appendchar :: proc(s: ^Str, N: c.int, C: c.char) ---
	sqlite3_str_reset :: proc(s: ^Str) ---
	sqlite3_str_truncate :: proc(s: ^Str, N: c.int) ---
	sqlite3_str_errcode :: proc(s: ^Str) -> Result_Code ---
	sqlite3_str_length :: proc(s: ^Str) -> c.int ---
	sqlite3_str_value :: proc(s: ^Str) -> [^]c.char ---

	sqlite3_status :: proc(op: Status_Op, pCurrent: ^c.int, pHighwater: ^c.int, resetFlag: c.int) -> Result_Code ---
	sqlite3_status64 :: proc(op: Status_Op, pCurrent: ^Int64, pHighwater: ^Int64, resetFlag: c.int) -> Result_Code ---
	sqlite3_db_status :: proc(db: ^Sqlite3, op: DB_Status_Op, pCur: ^c.int, pHiwtr: ^c.int, resetFlg: c.int) -> Result_Code ---
	sqlite3_db_status64 :: proc(db: ^Sqlite3, op: DB_Status_Op, pCur: ^Int64, pHiwtr: ^Int64, resetFlg: c.int) -> Result_Code ---
	sqlite3_stmt_status :: proc(pStmt: ^Stmt, op: Stmt_Status_Op, resetFlg: c.int) -> c.int ---

	sqlite3_backup_init :: proc(pDest: ^Sqlite3, zDestName: cstring, pSource: ^Sqlite3, zSourceName: cstring) -> ^Backup ---
	sqlite3_backup_step :: proc(p: ^Backup, nPage: c.int) -> Result_Code ---
	sqlite3_backup_finish :: proc(p: ^Backup) -> Result_Code ---
	sqlite3_backup_remaining :: proc(p: ^Backup) -> c.int ---
	sqlite3_backup_pagecount :: proc(p: ^Backup) -> c.int ---

	sqlite3_stricmp :: proc(a: cstring, b: cstring) -> c.int ---
	sqlite3_strnicmp :: proc(a: cstring, b: cstring, n: c.int) -> c.int ---
	sqlite3_strglob :: proc(zGlob: cstring, zStr: cstring) -> c.int ---
	sqlite3_strlike :: proc(zGlob: cstring, zStr: cstring, cEsc: c.uint) -> c.int ---

	sqlite3_log :: proc(iErrCode: Result_Code, zFormat: cstring, #c_vararg args: ..any) ---

	sqlite3_wal_hook :: proc(db: ^Sqlite3, xCallback: Wal_Hook_Proc, pArg: rawptr) -> rawptr ---
	sqlite3_wal_autocheckpoint :: proc(db: ^Sqlite3, N: c.int) -> Result_Code ---
	sqlite3_wal_checkpoint :: proc(db: ^Sqlite3, zDb: cstring) -> Result_Code ---
	sqlite3_wal_checkpoint_v2 :: proc(db: ^Sqlite3, zDb: cstring, eMode: Checkpoint_Mode, pnLog: ^c.int, pnCkpt: ^c.int) -> Result_Code ---

	sqlite3_vtab_config :: proc(db: ^Sqlite3, op: VTab_Config_Option, #c_vararg args: ..any) -> Result_Code ---
	sqlite3_vtab_on_conflict :: proc(db: ^Sqlite3) -> Conflict_Action ---
	sqlite3_vtab_nochange :: proc(ctx: ^Context) -> c.int ---
	sqlite3_vtab_collation :: proc(info: ^Index_Info, iCons: c.int) -> cstring ---
	sqlite3_vtab_distinct :: proc(info: ^Index_Info) -> c.int ---
	sqlite3_vtab_in :: proc(info: ^Index_Info, iCons: c.int, bHandle: c.int) -> c.int ---
	sqlite3_vtab_in_first :: proc(pVal: ^Value, ppOut: ^^Value) -> Result_Code ---
	sqlite3_vtab_in_next :: proc(pVal: ^Value, ppOut: ^^Value) -> Result_Code ---
	sqlite3_vtab_rhs_value :: proc(info: ^Index_Info, iCons: c.int, ppVal: ^^Value) -> Result_Code ---

	sqlite3_db_cacheflush :: proc(db: ^Sqlite3) -> Result_Code ---
	sqlite3_system_errno :: proc(db: ^Sqlite3) -> c.int ---

	sqlite3_serialize :: proc(db: ^Sqlite3, zSchema: cstring, piSize: ^Int64, mFlags: Serialize_Flags) -> [^]u8 ---
	sqlite3_deserialize :: proc(db: ^Sqlite3, zSchema: cstring, pData: [^]u8, szDb: Int64, szBuf: Int64, mFlags: Deserialize_Flags) -> Result_Code ---

	sqlite3_rtree_geometry_callback :: proc(db: ^Sqlite3, zGeom: cstring, xGeom: RTree_Geometry_Proc, pContext: rawptr) -> Result_Code ---
	sqlite3_rtree_query_callback :: proc(db: ^Sqlite3, zQueryFunc: cstring, xQueryFunc: RTree_Query_Proc, pContext: rawptr, xDestructor: Destructor_Proc) -> Result_Code ---
}

when ODIN_OS == .Windows {
	@(default_calling_convention = "c")
	foreign lib {
		sqlite3_win32_set_directory :: proc(type: c.ulong, zValue: rawptr) -> Result_Code ---
		sqlite3_win32_set_directory8 :: proc(type: c.ulong, zValue: cstring) -> Result_Code ---
		sqlite3_win32_set_directory16 :: proc(type: c.ulong, zValue: rawptr) -> Result_Code ---
	}
}
