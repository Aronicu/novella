package sqlite3

import "core:c"
import "core:testing"

#assert(transmute(c.int)Open_Flags{.READONLY} == 0x00000001)
#assert(transmute(c.int)Open_Flags{.READWRITE, .CREATE, .URI, .EXRESCODE} == (0x00000002 | 0x00000004 | 0x00000040 | 0x02000000))
#assert(transmute(c.uint)Prepare_Flags{.PERSISTENT, .NORMALIZE, .FROM_DDL} == (0x01 | 0x02 | 0x20))
#assert(transmute(c.uint)Trace_Events{.STMT, .PROFILE, .ROW, .CLOSE} == (0x01 | 0x02 | 0x04 | 0x08))
#assert(transmute(c.uint)Serialize_Flags{.NOCOPY} == 0x001)
#assert(transmute(c.uint)Deserialize_Flags{.FREEONCLOSE, .RESIZEABLE, .READONLY} == (1 | 2 | 4))
#assert(transmute(c.int)IOCap_Flags{.ATOMIC, .SUBPAGE_READ} == (0x00000001 | 0x00008000))
#assert(transmute(c.int)Shm_Lock_Flags{.UNLOCK, .EXCLUSIVE} == (1 | 8))
#assert(transmute(c.int)Index_Scan_Flags{.UNIQUE, .HEX} == (1 | 2))
#assert(c.int(Result_Code.CONSTRAINT_UNIQUE) == (19 | (8 << 8)))
#assert(c.int(Checkpoint_Mode.NOOP) == -1)
#assert(c.int(Checkpoint_Mode.TRUNCATE) == 3)

Role :: enum i64 {
	Guest = 0,
	User  = 1,
	Admin = 2,
}

User_Row :: struct {
	id:     i64           `sqlite:"user_id"`,
	name:   string        `sqlite:"full_name"`,
	bio:    Maybe(string),
	age:    Maybe(int),
	score:  f64,
	active: bool,
	role:   Role,
	raw:    []u8,
	cached: string        `sqlite:"-"`,
}

@(test)
test_raw_c_api :: proc(t: ^testing.T) {
	testing.expect(t, string(sqlite3_libversion()) == SQLITE_VERSION)
	testing.expect(t, sqlite3_libversion_number() == SQLITE_VERSION_NUMBER)

	db: ^Sqlite3
	rc := sqlite3_open(":memory:", &db)
	testing.expect_value(t, rc, Result_Code.OK)
	testing.expect(t, db != nil)
	defer sqlite3_close(db)

	rc = sqlite3_exec(db, "CREATE TABLE items (id INTEGER PRIMARY KEY, label TEXT, weight REAL);", nil, nil, nil)
	testing.expect_value(t, rc, Result_Code.OK)

	ins: ^Stmt
	rc = sqlite3_prepare_v2(db, "INSERT INTO items (label, weight) VALUES (?1, ?2);", -1, &ins, nil)
	testing.expect_value(t, rc, Result_Code.OK)
	defer sqlite3_finalize(ins)

	label := "anvil"
	rc = sqlite3_bind_text(ins, 1, cstring(raw_data(label)), c.int(len(label)), SQLITE_TRANSIENT)
	testing.expect_value(t, rc, Result_Code.OK)
	rc = sqlite3_bind_double(ins, 2, 42.5)
	testing.expect_value(t, rc, Result_Code.OK)
	rc = sqlite3_step(ins)
	testing.expect_value(t, rc, Result_Code.DONE)

	sel: ^Stmt
	rc = sqlite3_prepare_v2(db, "SELECT id, label, weight FROM items;", -1, &sel, nil)
	testing.expect_value(t, rc, Result_Code.OK)
	defer sqlite3_finalize(sel)

	rc = sqlite3_step(sel)
	testing.expect_value(t, rc, Result_Code.ROW)
	testing.expect_value(t, sqlite3_column_int64(sel, 0), Int64(1))
	text_ptr := sqlite3_column_text(sel, 1)
	text_len := sqlite3_column_bytes(sel, 1)
	testing.expect_value(t, string(text_ptr[:text_len]), "anvil")
	testing.expect_value(t, sqlite3_column_double(sel, 2), 42.5)

	rc = sqlite3_step(sel)
	testing.expect_value(t, rc, Result_Code.DONE)
}

@(test)
test_compile_options :: proc(t: ^testing.T) {
	testing.expect_value(t, sqlite3_threadsafe(), c.int(1))
	testing.expect_value(t, sqlite3_compileoption_used("ENABLE_FTS5"), c.int(1))
	testing.expect_value(t, sqlite3_compileoption_used("ENABLE_RTREE"), c.int(1))
	testing.expect_value(t, sqlite3_compileoption_used("ENABLE_MATH_FUNCTIONS"), c.int(1))
	testing.expect_value(t, sqlite3_compileoption_used("ENABLE_STAT4"), c.int(1))

	db, err := open(":memory:")
	testing.expect_value(t, err, nil)
	defer close(db)

	err = exec(db, `
		CREATE VIRTUAL TABLE docs USING fts5(title, body);
		INSERT INTO docs (title, body) VALUES ('Odin', 'Data oriented programming language');
		CREATE VIRTUAL TABLE boxes USING rtree(id, minX, maxX, minY, maxY);
		INSERT INTO boxes VALUES (1, 0.0, 10.0, 0.0, 10.0);
	`)
	testing.expect_value(t, err, nil)

	fts_title, fts_found, fts_err := query_one(db, string, "SELECT title FROM docs WHERE docs MATCH 'Odin';")
	testing.expect_value(t, fts_err, nil)
	testing.expect(t, fts_found)
	testing.expect_value(t, fts_title, "Odin")
	delete(fts_title)

	rtree_id, rtree_found, rtree_err := query_one(db, i64, "SELECT id FROM boxes WHERE minX >= 0.0 AND maxX <= 10.0;")
	testing.expect_value(t, rtree_err, nil)
	testing.expect(t, rtree_found)
	testing.expect_value(t, rtree_id, i64(1))

	root_val, math_found, math_err := query_one(db, f64, "SELECT sqrt(16);")
	testing.expect_value(t, math_err, nil)
	testing.expect(t, math_found)
	testing.expect_value(t, root_val, 4.0)
}

@(test)
test_transactions_and_metadata :: proc(t: ^testing.T) {
	db, err := open_v2(":memory:", {.READWRITE, .CREATE, .MEMORY, .EXRESCODE})
	testing.expect_value(t, err, nil)
	defer close(db)

	testing.expect_value(t, busy_timeout(db, 1000), nil)

	err = exec(db, "CREATE TABLE accounts (id INTEGER PRIMARY KEY, balance INTEGER);")
	testing.expect_value(t, err, nil)

	testing.expect_value(t, begin(db), nil)
	err = exec(db, "INSERT INTO accounts (balance) VALUES (?);", 100)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, last_insert_rowid(db), i64(1))
	testing.expect_value(t, changes(db), i64(1))
	testing.expect_value(t, commit(db), nil)

	testing.expect_value(t, begin(db), nil)
	err = exec(db, "INSERT INTO accounts (balance) VALUES (?);", 200)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, rollback(db), nil)

	count, found, qerr := query_one(db, int, "SELECT COUNT(*) FROM accounts;")
	testing.expect_value(t, qerr, nil)
	testing.expect(t, found)
	testing.expect_value(t, count, 1)
	testing.expect(t, total_changes(db) >= 2)
}

@(test)
test_bind_and_columns :: proc(t: ^testing.T) {
	db, err := open(":memory:")
	testing.expect_value(t, err, nil)
	defer close(db)

	err = exec(db, "CREATE TABLE data (a INTEGER, b INTEGER, c REAL, d INTEGER, e TEXT, f BLOB, g TEXT, h BLOB);")
	testing.expect_value(t, err, nil)

	stmt, prep_err := prepare(db, "INSERT INTO data VALUES (:a, :b, :c, :d, :e, :f, :g, :h);")
	testing.expect_value(t, prep_err, nil)
	defer finalize(stmt)

	payload := []u8{1, 2, 3, 255}
	empty_bytes := []u8{}

	testing.expect_value(t, bind(stmt, 1, 7), nil)
	testing.expect_value(t, bind(stmt, 2, i64(9_000_000_000)), nil)
	testing.expect_value(t, bind(stmt, 3, 3.25), nil)
	testing.expect_value(t, bind(stmt, 4, true), nil)
	testing.expect_value(t, bind(stmt, 5, "hello"), nil)
	testing.expect_value(t, bind(stmt, 6, payload), nil)
	testing.expect_value(t, bind(stmt, 7, ""), nil)
	testing.expect_value(t, bind(stmt, 8, empty_bytes), nil)

	_, step_err := step(stmt)
	testing.expect_value(t, step_err, nil)

	testing.expect_value(t, reset(stmt), nil)
	testing.expect_value(t, clear_bindings(stmt), nil)
	testing.expect_value(t, bind_named(stmt, ":a", 99), nil)
	testing.expect_value(t, bind_named(stmt, ":e", Maybe(string)("named")), nil)
	testing.expect_value(t, bind_named(stmt, ":g", Maybe(string)(nil)), nil)
	_, step_err = step(stmt)
	testing.expect_value(t, step_err, nil)

	sel, sel_err := prepare(db, "SELECT a, b, c, d, e, f, g, h FROM data ORDER BY a;")
	testing.expect_value(t, sel_err, nil)
	defer finalize(sel)

	testing.expect_value(t, column_count(sel), 8)
	col0_name, cname_err := column_name(sel, 0)
	testing.expect_value(t, cname_err, nil)
	testing.expect_value(t, col0_name, "a")
	delete(col0_name)

	has_row, row_err := next_row(sel)
	testing.expect_value(t, row_err, nil)
	testing.expect(t, has_row)
	testing.expect_value(t, column_type(sel, 0), Column_Type.INTEGER)
	testing.expect_value(t, column_int(sel, 0), 7)
	testing.expect_value(t, column_i64(sel, 1), i64(9_000_000_000))
	testing.expect_value(t, column_f64(sel, 2), 3.25)
	testing.expect_value(t, column_bool(sel, 3), true)

	s_val, s_err := column_string(sel, 4)
	testing.expect_value(t, s_err, nil)
	testing.expect_value(t, s_val, "hello")
	delete(s_val)

	b_val, b_err := column_bytes(sel, 5)
	testing.expect_value(t, b_err, nil)
	testing.expect_value(t, len(b_val), 4)
	testing.expect_value(t, b_val[3], u8(255))
	delete(b_val)

	testing.expect(t, !column_is_null(sel, 6))
	empty_s, empty_s_err := column_string(sel, 6)
	testing.expect_value(t, empty_s_err, nil)
	testing.expect_value(t, empty_s, "")
	delete(empty_s)

	testing.expect(t, !column_is_null(sel, 7))
	empty_b, empty_b_err := column_bytes(sel, 7)
	testing.expect_value(t, empty_b_err, nil)
	testing.expect_value(t, len(empty_b), 0)
	delete(empty_b)

	has_row2, row2_err := next_row(sel)
	testing.expect_value(t, row2_err, nil)
	testing.expect(t, has_row2)
	testing.expect(t, column_is_null(sel, 1))
	testing.expect(t, column_is_null(sel, 6))
	s2, s2_err := column_string(sel, 4)
	testing.expect_value(t, s2_err, nil)
	testing.expect_value(t, s2, "named")
	delete(s2)

	has_row3, row3_err := next_row(sel)
	testing.expect_value(t, row3_err, nil)
	testing.expect(t, !has_row3)
}

@(test)
test_scan_and_queries :: proc(t: ^testing.T) {
	db, err := open(":memory:")
	testing.expect_value(t, err, nil)
	defer close(db)

	err = exec(db, `
		CREATE TABLE users (
			user_id INTEGER PRIMARY KEY,
			full_name TEXT,
			bio TEXT,
			age INTEGER,
			score REAL,
			active INTEGER,
			role INTEGER,
			raw BLOB
		);
	`)
	testing.expect_value(t, err, nil)

	err = exec(
		db,
		"INSERT INTO users (user_id, full_name, bio, age, score, active, role, raw) VALUES (?, ?, ?, ?, ?, ?, ?, ?);",
		i64(1),
		"Alice",
		Maybe(string)("Systems dev"),
		Maybe(int)(30),
		98.5,
		true,
		Role.Admin,
		[]u8{10, 20, 30},
	)
	testing.expect_value(t, err, nil)

	err = exec(
		db,
		"INSERT INTO users (user_id, full_name, bio, age, score, active, role, raw) VALUES (?, ?, ?, ?, ?, ?, ?, ?);",
		i64(2),
		nil,
		Maybe(string)(nil),
		Maybe(int)(nil),
		nil,
		false,
		Role.Guest,
		nil,
	)
	testing.expect_value(t, err, nil)

	one, found, one_err := query_one(db, User_Row, "SELECT * FROM users WHERE user_id = ?;", 1)
	testing.expect_value(t, one_err, nil)
	testing.expect(t, found)
	testing.expect_value(t, one.id, i64(1))
	testing.expect_value(t, one.name, "Alice")
	testing.expect_value(t, one.bio.(string), "Systems dev")
	testing.expect_value(t, one.age.(int), 30)
	testing.expect_value(t, one.score, 98.5)
	testing.expect_value(t, one.active, true)
	testing.expect_value(t, one.role, Role.Admin)
	testing.expect_value(t, len(one.raw), 3)
	testing.expect_value(t, one.cached, "")
	delete(one.name)
	if bio_s, ok := one.bio.(string); ok {
		delete(bio_s)
	}
	delete(one.raw)

	all, all_err := query_all(db, User_Row, "SELECT * FROM users ORDER BY user_id;")
	testing.expect_value(t, all_err, nil)
	testing.expect_value(t, len(all), 2)

	testing.expect_value(t, all[1].id, i64(2))
	testing.expect_value(t, all[1].name, "")
	testing.expect_value(t, all[1].bio, Maybe(string)(nil))
	testing.expect_value(t, all[1].age, Maybe(int)(nil))
	testing.expect_value(t, all[1].score, 0.0)
	testing.expect_value(t, all[1].active, false)
	testing.expect_value(t, all[1].role, Role.Guest)
	testing.expect_value(t, len(all[1].raw), 0)

	for row in all {
		delete(row.name)
		if bio_s, ok := row.bio.(string); ok {
			delete(bio_s)
		}
		delete(row.raw)
	}
	delete(all)

	missing, missing_found, missing_err := query_one(db, User_Row, "SELECT * FROM users WHERE user_id = ?;", 999)
	testing.expect_value(t, missing_err, nil)
	testing.expect(t, !missing_found)
	testing.expect_value(t, missing.id, i64(0))

	names, names_err := query_all(db, string, "SELECT full_name FROM users ORDER BY user_id;")
	testing.expect_value(t, names_err, nil)
	testing.expect_value(t, len(names), 2)
	testing.expect_value(t, names[0], "Alice")
	testing.expect_value(t, names[1], "")
	for name in names {
		delete(name)
	}
	delete(names)

	maybe_age, age_found, age_err := query_one(db, Maybe(int), "SELECT age FROM users WHERE user_id = ?;", 2)
	testing.expect_value(t, age_err, nil)
	testing.expect(t, age_found)
	testing.expect_value(t, maybe_age, Maybe(int)(nil))
}

@(test)
test_errors :: proc(t: ^testing.T) {
	db, err := open(":memory:")
	testing.expect_value(t, err, nil)
	defer close(db)

	bad_err := exec(db, "SELECT * FROM nonexistent_table;")
	testing.expect(t, bad_err != nil)
	rc, is_rc := bad_err.(Result_Code)
	testing.expect(t, is_rc)
	testing.expect_value(t, rc, Result_Code.ERROR)
	testing.expect_value(t, errcode(db), Result_Code.ERROR)
	testing.expect_value(t, extended_errcode(db), Result_Code.ERROR)

	msg, msg_err := errmsg(db)
	testing.expect_value(t, msg_err, nil)
	testing.expect(t, len(msg) > 0)
	delete(msg)

	err = exec(db, "CREATE TABLE uniq (id INTEGER PRIMARY KEY); INSERT INTO uniq VALUES (1);")
	testing.expect_value(t, err, nil)
	dup_err := exec(db, "INSERT INTO uniq VALUES (1);")
	dup_rc, is_dup_rc := dup_err.(Result_Code)
	testing.expect(t, is_dup_rc)
	testing.expect_value(t, dup_rc, Result_Code.CONSTRAINT)

	_, _, mismatch_err := query_one(db, int, "SELECT 'not_an_int';")
	testing.expect_value(t, mismatch_err, Error(Scan_Error.Type_Mismatch))

	_, _, bad_scan_err := query_one(db, [2]int, "SELECT 1;")
	testing.expect_value(t, bad_scan_err, Error(Scan_Error.Not_A_Struct_Or_Scalar))

	bind_err := exec(db, "SELECT ?;", [2]int{1, 2})
	testing.expect_value(t, bind_err, Error(Scan_Error.Invalid_Bind_Type))
}
