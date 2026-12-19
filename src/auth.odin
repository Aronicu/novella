package main

import "base:runtime"
import "core:crypto"
import "core:crypto/argon2id"
import "core:crypto/hash"
import "core:encoding/hex"
import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:time"
import "../sqlite3"

SESSION_COOKIE_NAME :: "novella_session"
SESSION_MAX_AGE_SECS :: 30 * 24 * 60 * 60
SETTING_ALLOW_REGISTRATION :: "allow_registration"

DEFAULT_ARGON2_PARAMS :: argon2id.Parameters{
	memory_size = 19 * 1024,
	passes      = 2,
	parallelism = 1,
}

Auth_Failure :: enum {
	Invalid_Email,
	Invalid_Username,
	Invalid_Password,
	Email_Taken,
	Username_Taken,
	Invalid_Credentials,
	Password_Mismatch,
	User_Not_Found,
	Cannot_Delete_Self,
	Cannot_Delete_Last_Admin,
}

Auth_Error :: union {
	sqlite3.Error,
	runtime.Allocator_Error,
	Auth_Failure,
}

User :: struct {
	id:            i64,
	email:         string,
	username:      string,
	password_hash: string,
	is_admin:      bool,
	created_at:    i64,
}

Admin_Stats :: struct {
	series_count: i64,
	volume_count: i64,
	user_count:   i64,
}

destroy_user :: proc(u: User, allocator := context.allocator) {
	delete(u.email, allocator)
	delete(u.username, allocator)
	delete(u.password_hash, allocator)
}

normalize_email :: proc(raw: string, allocator := context.temp_allocator) -> string {
	trimmed := strings.trim_space(raw)
	return strings.to_lower(trimmed, allocator)
}

validate_email :: proc(email: string) -> bool {
	if len(email) == 0 || len(email) > 254 {
		return false
	}
	at_idx := -1
	for i := 0; i < len(email); i += 1 {
		b := email[i]
		if b <= ' ' || b >= 0x7f {
			return false
		}
		if b == '@' {
			if at_idx >= 0 {
				return false
			}
			at_idx = i
		}
	}
	if at_idx <= 0 || at_idx >= len(email) - 1 {
		return false
	}
	domain := email[at_idx + 1:]
	if domain[0] == '.' || domain[len(domain) - 1] == '.' {
		return false
	}
	dot_idx := strings.index_byte(domain, '.')
	if dot_idx < 0 {
		return false
	}
	return true
}

validate_username :: proc(username: string) -> bool {
	if len(username) < 2 || len(username) > 32 {
		return false
	}
	for i := 0; i < len(username); i += 1 {
		b := username[i]
		is_alpha := (b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z')
		is_digit := b >= '0' && b <= '9'
		is_punct := b == '_' || b == '-'
		if !is_alpha && !is_digit && !is_punct {
			return false
		}
	}
	return true
}

validate_password :: proc(password: string) -> bool {
	return len(password) >= 6 && len(password) <= 128
}

hash_password_with_params :: proc(password: string, params: argon2id.Parameters, allocator := context.allocator) -> (string, runtime.Allocator_Error) {
	salt: [16]byte
	crypto.rand_bytes(salt[:])

	tag: [32]byte
	p := params
	derive_err := argon2id.derive(&p, transmute([]byte)password, salt[:], tag[:], allocator = context.allocator)
	if derive_err != nil {
		return "", derive_err
	}

	salt_hex, salt_err := hex.encode(salt[:], context.allocator)
	if salt_err != nil {
		return "", salt_err
	}
	defer delete(salt_hex)

	tag_hex, tag_err := hex.encode(tag[:], context.allocator)
	if tag_err != nil {
		return "", tag_err
	}
	defer delete(tag_hex)

	encoded := fmt.aprintf(
		"argon2id$%d$%d$%d$%s$%s",
		p.memory_size,
		p.passes,
		p.parallelism,
		string(salt_hex),
		string(tag_hex),
		allocator = allocator,
	)
	return encoded, nil
}

hash_password :: proc(password: string, allocator := context.allocator) -> (string, runtime.Allocator_Error) {
	return hash_password_with_params(password, DEFAULT_ARGON2_PARAMS, allocator)
}

verify_password :: proc(password: string, stored_hash: string) -> bool {
	parts: [6]string
	rest := stored_hash
	for i in 0 ..< 5 {
		dollar := strings.index_byte(rest, '$')
		if dollar < 0 {
			return false
		}
		parts[i] = rest[:dollar]
		rest = rest[dollar + 1:]
	}
	parts[5] = rest
	if strings.index_byte(parts[5], '$') >= 0 {
		return false
	}

	if parts[0] != "argon2id" {
		return false
	}

	m_val, m_ok := strconv.parse_u64_of_base(parts[1], 10)
	t_val, t_ok := strconv.parse_u64_of_base(parts[2], 10)
	p_val, p_ok := strconv.parse_u64_of_base(parts[3], 10)
	if !m_ok || !t_ok || !p_ok {
		return false
	}
	if p_val < 1 || p_val > 16 || t_val < 1 || m_val < 8 * p_val || m_val > 256 * 1024 {
		return false
	}

	salt, salt_err := hex.decode(transmute([]byte)parts[4], context.allocator)
	if salt_err != nil {
		return false
	}
	defer delete(salt)

	expected_tag, tag_err := hex.decode(transmute([]byte)parts[5], context.allocator)
	if tag_err != nil {
		return false
	}
	defer delete(expected_tag)

	if len(expected_tag) < 4 {
		return false
	}

	derived, make_err := make([]byte, len(expected_tag), context.allocator)
	if make_err != nil {
		return false
	}
	defer delete(derived)

	params := argon2id.Parameters{
		memory_size = u32(m_val),
		passes      = u32(t_val),
		parallelism = u32(p_val),
	}
	if argon2id.derive(&params, transmute([]byte)password, salt, derived, allocator = context.allocator) != nil {
		return false
	}

	return crypto.compare_constant_time(derived, expected_tag) == 1
}

hash_session_token :: proc(raw_token: string, allocator := context.temp_allocator) -> (string, runtime.Allocator_Error) {
	digest: [32]byte
	hash.hash_string_to_buffer(.SHA256, raw_token, digest[:])
	encoded, err := hex.encode(digest[:], context.allocator)
	if err != nil {
		return "", err
	}
	defer delete(encoded)
	return strings.clone(string(encoded), allocator)
}

generate_session_token :: proc(allocator := context.temp_allocator) -> (string, runtime.Allocator_Error) {
	raw: [32]byte
	crypto.rand_bytes(raw[:])
	encoded, err := hex.encode(raw[:], context.allocator)
	if err != nil {
		return "", err
	}
	defer delete(encoded)
	return strings.clone(string(encoded), allocator)
}

create_user :: proc(db: ^sqlite3.Sqlite3, raw_email: string, raw_username: string, password_hash: string, allocator := context.allocator, force_admin := false) -> (user: User, err: Auth_Error) {
	email := normalize_email(raw_email, context.allocator)
	defer delete(email)
	username := strings.trim_space(raw_username)

	if !validate_email(email) {
		return {}, Auth_Failure.Invalid_Email
	}
	if !validate_username(username) {
		return {}, Auth_Failure.Invalid_Username
	}

	if begin_err := sqlite3.exec(db, "BEGIN IMMEDIATE;"); begin_err != nil {
		return {}, begin_err
	}
	committed := false
	defer if !committed {
		_ = sqlite3.rollback(db)
	}

	_, email_exists, eq_err := sqlite3.query_one(db, i64, "SELECT id FROM users WHERE email = ?1;", email)
	if eq_err != nil {
		return {}, eq_err
	}
	if email_exists {
		return {}, Auth_Failure.Email_Taken
	}

	_, user_exists, uq_err := sqlite3.query_one(db, i64, "SELECT id FROM users WHERE username = ?1;", username)
	if uq_err != nil {
		return {}, uq_err
	}
	if user_exists {
		return {}, Auth_Failure.Username_Taken
	}

	user_count, _, c_err := sqlite3.query_one(db, i64, "SELECT COUNT(*) FROM users;")
	if c_err != nil {
		return {}, c_err
	}

	is_admin := force_admin || user_count == 0
	now := time.to_unix_seconds(time.now())

	ins_err := sqlite3.exec(
		db,
		"INSERT INTO users (email, username, password_hash, is_admin, created_at) VALUES (?1, ?2, ?3, ?4, ?5);",
		email,
		username,
		password_hash,
		is_admin,
		now,
	)
	if ins_err != nil {
		return {}, ins_err
	}

	new_id := sqlite3.last_insert_rowid(db)

	if commit_err := sqlite3.commit(db); commit_err != nil {
		return {}, commit_err
	}
	committed = true

	email_clone, e_alloc_err := strings.clone(email, allocator)
	if e_alloc_err != nil {
		return {}, e_alloc_err
	}
	username_clone, u_alloc_err := strings.clone(username, allocator)
	if u_alloc_err != nil {
		delete(email_clone, allocator)
		return {}, u_alloc_err
	}
	hash_clone, h_alloc_err := strings.clone(password_hash, allocator)
	if h_alloc_err != nil {
		delete(email_clone, allocator)
		delete(username_clone, allocator)
		return {}, h_alloc_err
	}

	return User{
		id            = new_id,
		email         = email_clone,
		username      = username_clone,
		password_hash = hash_clone,
		is_admin      = is_admin,
		created_at    = now,
	}, nil
}

get_user_by_identifier :: proc(db: ^sqlite3.Sqlite3, raw_identifier: string, allocator := context.allocator) -> (user: User, found: bool, err: Auth_Error) {
	identifier := strings.trim_space(raw_identifier)
	if len(identifier) == 0 {
		return {}, false, nil
	}
	u, ok, q_err := sqlite3.query_one(
		db,
		User,
		"SELECT id, email, username, password_hash, is_admin, created_at FROM users WHERE email = ?1 OR username = ?1 LIMIT 1;",
		identifier,
		allocator = allocator,
	)
	if q_err != nil {
		return {}, false, q_err
	}
	if !ok {
		return {}, false, nil
	}
	return u, true, nil
}

get_user_by_id :: proc(db: ^sqlite3.Sqlite3, user_id: i64, allocator := context.allocator) -> (user: User, found: bool, err: Auth_Error) {
	u, ok, q_err := sqlite3.query_one(
		db,
		User,
		"SELECT id, email, username, password_hash, is_admin, created_at FROM users WHERE id = ?1;",
		user_id,
		allocator = allocator,
	)
	if q_err != nil {
		return {}, false, q_err
	}
	if !ok {
		return {}, false, nil
	}
	return u, true, nil
}

update_user_profile :: proc(db: ^sqlite3.Sqlite3, user_id: i64, raw_email: string, raw_username: string) -> Auth_Error {
	email := normalize_email(raw_email, context.allocator)
	defer delete(email)
	username := strings.trim_space(raw_username)

	if !validate_email(email) {
		return Auth_Failure.Invalid_Email
	}
	if !validate_username(username) {
		return Auth_Failure.Invalid_Username
	}

	if begin_err := sqlite3.exec(db, "BEGIN IMMEDIATE;"); begin_err != nil {
		return begin_err
	}
	committed := false
	defer if !committed {
		_ = sqlite3.rollback(db)
	}

	_, user_exists, exists_err := sqlite3.query_one(db, i64, "SELECT id FROM users WHERE id = ?1;", user_id)
	if exists_err != nil {
		return exists_err
	}
	if !user_exists {
		return Auth_Failure.User_Not_Found
	}

	_, email_exists, eq_err := sqlite3.query_one(db, i64, "SELECT id FROM users WHERE email = ?1 AND id != ?2;", email, user_id)
	if eq_err != nil {
		return eq_err
	}
	if email_exists {
		return Auth_Failure.Email_Taken
	}

	_, name_exists, uq_err := sqlite3.query_one(db, i64, "SELECT id FROM users WHERE username = ?1 AND id != ?2;", username, user_id)
	if uq_err != nil {
		return uq_err
	}
	if name_exists {
		return Auth_Failure.Username_Taken
	}

	if upd_err := sqlite3.exec(db, "UPDATE users SET email = ?1, username = ?2 WHERE id = ?3;", email, username, user_id); upd_err != nil {
		return upd_err
	}

	if commit_err := sqlite3.commit(db); commit_err != nil {
		return commit_err
	}
	committed = true
	return nil
}

update_user_password :: proc(db: ^sqlite3.Sqlite3, user_id: i64, new_password_hash: string) -> Auth_Error {
	if err := sqlite3.exec(db, "UPDATE users SET password_hash = ?1 WHERE id = ?2;", new_password_hash, user_id); err != nil {
		return err
	}
	return nil
}

create_session :: proc(db: ^sqlite3.Sqlite3, user_id: i64, allocator := context.temp_allocator) -> (raw_token: string, err: Auth_Error) {
	token, tok_err := generate_session_token(allocator)
	if tok_err != nil {
		return "", tok_err
	}

	token_hash, hash_err := hash_session_token(token, context.allocator)
	if hash_err != nil {
		delete(token, allocator)
		return "", hash_err
	}
	defer delete(token_hash)

	now := time.to_unix_seconds(time.now())
	expires_at := now + SESSION_MAX_AGE_SECS

	_ = sqlite3.exec(db, "DELETE FROM sessions WHERE expires_at <= ?1;", now)

	ins_err := sqlite3.exec(
		db,
		"INSERT INTO sessions (token, user_id, created_at, expires_at) VALUES (?1, ?2, ?3, ?4);",
		token_hash,
		user_id,
		now,
		expires_at,
	)
	if ins_err != nil {
		delete(token, allocator)
		return "", ins_err
	}

	return token, nil
}

get_user_by_session_token :: proc(db: ^sqlite3.Sqlite3, raw_token: string, allocator := context.temp_allocator) -> (user: User, found: bool, err: Auth_Error) {
	if len(raw_token) == 0 {
		return {}, false, nil
	}

	token_hash, hash_err := hash_session_token(raw_token, context.allocator)
	if hash_err != nil {
		return {}, false, hash_err
	}
	defer delete(token_hash)

	now := time.to_unix_seconds(time.now())
	u, ok, q_err := sqlite3.query_one(
		db,
		User,
		"SELECT u.id, u.email, u.username, u.is_admin, u.created_at FROM sessions s JOIN users u ON u.id = s.user_id WHERE s.token = ?1 AND s.expires_at > ?2;",
		token_hash,
		now,
		allocator = allocator,
	)
	if q_err != nil {
		return {}, false, q_err
	}
	if !ok {
		return {}, false, nil
	}
	return u, true, nil
}

delete_session :: proc(db: ^sqlite3.Sqlite3, raw_token: string) -> Auth_Error {
	if len(raw_token) == 0 {
		return nil
	}

	token_hash, hash_err := hash_session_token(raw_token, context.allocator)
	if hash_err != nil {
		return hash_err
	}
	defer delete(token_hash)

	if err := sqlite3.exec(db, "DELETE FROM sessions WHERE token = ?1;", token_hash); err != nil {
		return err
	}
	return nil
}

get_series_heart_info :: proc(db: ^sqlite3.Sqlite3, series_id: i64, user_id: i64) -> (hearted: bool, heart_count: i64, err: Auth_Error) {
	cnt, _, cnt_err := sqlite3.query_one(db, i64, "SELECT COUNT(*) FROM user_hearts WHERE series_id = ?1;", series_id)
	if cnt_err != nil {
		return false, 0, cnt_err
	}
	heart_count = cnt

	if user_id > 0 {
		_, exists, h_err := sqlite3.query_one(db, i64, "SELECT 1 FROM user_hearts WHERE user_id = ?1 AND series_id = ?2;", user_id, series_id)
		if h_err != nil {
			return false, 0, h_err
		}
		hearted = exists
	}
	return hearted, heart_count, nil
}

toggle_series_heart :: proc(db: ^sqlite3.Sqlite3, user_id: i64, series_id: i64) -> (hearted: bool, heart_count: i64, series_found: bool, err: Auth_Error) {
	_, found, s_err := sqlite3.query_one(db, i64, "SELECT id FROM series WHERE id = ?1;", series_id)
	if s_err != nil {
		return false, 0, false, s_err
	}
	if !found {
		return false, 0, false, nil
	}

	_, exists, h_err := sqlite3.query_one(db, i64, "SELECT 1 FROM user_hearts WHERE user_id = ?1 AND series_id = ?2;", user_id, series_id)
	if h_err != nil {
		return false, 0, true, h_err
	}

	if exists {
		if del_err := sqlite3.exec(db, "DELETE FROM user_hearts WHERE user_id = ?1 AND series_id = ?2;", user_id, series_id); del_err != nil {
			return false, 0, true, del_err
		}
		hearted = false
	} else {
		now := time.to_unix_seconds(time.now())
		if ins_err := sqlite3.exec(db, "INSERT INTO user_hearts (user_id, series_id, created_at) VALUES (?1, ?2, ?3);", user_id, series_id, now); ins_err != nil {
			return false, 0, true, ins_err
		}
		hearted = true
	}

	cnt, _, cnt_err := sqlite3.query_one(db, i64, "SELECT COUNT(*) FROM user_hearts WHERE series_id = ?1;", series_id)
	if cnt_err != nil {
		return hearted, 0, true, cnt_err
	}
	return hearted, cnt, true, nil
}

list_hearted_series :: proc(db: ^sqlite3.Sqlite3, user_id: i64, allocator := context.allocator) -> (series_list: []Series, err: Scan_Error) {
	rows, q_err := sqlite3.query_all(
		db,
		Series,
		`SELECT
			s.id,
			s.name,
			s.author,
			s.cover_path,
			s.is_private,
			(SELECT COUNT(*) FROM volumes v WHERE v.series_id = s.id) AS volume_count,
			(SELECT COUNT(*) FROM user_hearts uh2 WHERE uh2.series_id = s.id) AS heart_count,
			1 AS hearted
		FROM user_hearts uh
		JOIN series s ON s.id = uh.series_id
		WHERE uh.user_id = ?1
		ORDER BY uh.created_at DESC, s.name ASC;`,
		user_id,
		allocator = allocator,
	)
	if q_err != nil {
		return nil, q_err
	}
	return rows, nil
}

get_admin_stats :: proc(db: ^sqlite3.Sqlite3) -> (stats: Admin_Stats, err: sqlite3.Error) {
	sc, _, sc_err := sqlite3.query_one(db, i64, "SELECT COUNT(*) FROM series;")
	if sc_err != nil {
		return {}, sc_err
	}
	vc, _, vc_err := sqlite3.query_one(db, i64, "SELECT COUNT(*) FROM volumes;")
	if vc_err != nil {
		return {}, vc_err
	}
	uc, _, uc_err := sqlite3.query_one(db, i64, "SELECT COUNT(*) FROM users;")
	if uc_err != nil {
		return {}, uc_err
	}
	return Admin_Stats{
		series_count = sc,
		volume_count = vc,
		user_count   = uc,
	}, nil
}

destroy_users :: proc(users: []User, allocator := context.allocator) {
	for u in users {
		destroy_user(u, allocator)
	}
	delete(users, allocator)
}

list_users :: proc(db: ^sqlite3.Sqlite3, allocator := context.allocator) -> (users: []User, err: Auth_Error) {
	rows, q_err := sqlite3.query_all(
		db,
		User,
		"SELECT id, email, username, is_admin, created_at FROM users ORDER BY created_at ASC, id ASC;",
		allocator = allocator,
	)
	if q_err != nil {
		return nil, q_err
	}
	return rows, nil
}

delete_user :: proc(db: ^sqlite3.Sqlite3, target_user_id: i64, acting_user_id: i64) -> (deleted: bool, err: Auth_Error) {
	if target_user_id <= 0 {
		return false, Auth_Failure.User_Not_Found
	}
	if target_user_id == acting_user_id {
		return false, Auth_Failure.Cannot_Delete_Self
	}

	if begin_err := sqlite3.exec(db, "BEGIN IMMEDIATE;"); begin_err != nil {
		return false, begin_err
	}
	committed := false
	defer if !committed {
		_ = sqlite3.rollback(db)
	}

	target_is_admin, found, q_err := sqlite3.query_one(db, bool, "SELECT is_admin FROM users WHERE id = ?1;", target_user_id)
	if q_err != nil {
		return false, q_err
	}
	if !found {
		return false, Auth_Failure.User_Not_Found
	}

	if target_is_admin {
		admin_count, _, c_err := sqlite3.query_one(db, i64, "SELECT COUNT(*) FROM users WHERE is_admin = 1;")
		if c_err != nil {
			return false, c_err
		}
		if admin_count <= 1 {
			return false, Auth_Failure.Cannot_Delete_Last_Admin
		}
	}

	if err := sqlite3.exec(db, "DELETE FROM sessions WHERE user_id = ?1;", target_user_id); err != nil {
		return false, err
	}
	if err := sqlite3.exec(db, "DELETE FROM user_hearts WHERE user_id = ?1;", target_user_id); err != nil {
		return false, err
	}
	if err := sqlite3.exec(db, "DELETE FROM user_progress WHERE user_id = ?1;", target_user_id); err != nil {
		return false, err
	}
	if err := sqlite3.exec(db, "DELETE FROM users WHERE id = ?1;", target_user_id); err != nil {
		return false, err
	}

	if commit_err := sqlite3.commit(db); commit_err != nil {
		return false, commit_err
	}
	committed = true
	return true, nil
}

get_setting :: proc(db: ^sqlite3.Sqlite3, key: string, default_value: string, allocator := context.temp_allocator) -> (value: string, err: sqlite3.Error) {
	stored, found, q_err := sqlite3.query_one(db, string, "SELECT value FROM settings WHERE key = ?1;", key, allocator = allocator)
	if q_err != nil {
		return "", q_err
	}
	if !found {
		return strings.clone(default_value, allocator), nil
	}
	return stored, nil
}

set_setting :: proc(db: ^sqlite3.Sqlite3, key: string, value: string) -> sqlite3.Error {
	return sqlite3.exec(
		db,
		"INSERT INTO settings (key, value) VALUES (?1, ?2) ON CONFLICT(key) DO UPDATE SET value = excluded.value;",
		key,
		value,
	)
}

get_registration_enabled :: proc(db: ^sqlite3.Sqlite3) -> (enabled: bool, err: sqlite3.Error) {
	stored, found, q_err := sqlite3.query_one(db, string, "SELECT value FROM settings WHERE key = ?1;", SETTING_ALLOW_REGISTRATION)
	if q_err != nil {
		return true, q_err
	}
	if !found {
		return true, nil
	}
	defer delete(stored)
	return stored == "1" || strings.equal_fold(stored, "true"), nil
}

set_registration_enabled :: proc(db: ^sqlite3.Sqlite3, enabled: bool) -> sqlite3.Error {
	val := "1" if enabled else "0"
	return set_setting(db, SETTING_ALLOW_REGISTRATION, val)
}

auth_failure_message :: proc(f: Auth_Failure) -> string {
	switch f {
	case .Invalid_Email:
		return "Please enter a valid email address."
	case .Invalid_Username:
		return "Username must be 2 to 32 characters (letters, digits, _ or -)."
	case .Invalid_Password:
		return "Password must be 6 to 128 characters."
	case .Email_Taken:
		return "That email address is already registered."
	case .Username_Taken:
		return "That username is already taken."
	case .Invalid_Credentials:
		return "Invalid email/username or password."
	case .Password_Mismatch:
		return "Passwords do not match."
	case .User_Not_Found:
		return "User account not found."
	case .Cannot_Delete_Self:
		return "You cannot delete your own account."
	case .Cannot_Delete_Last_Admin:
		return "Cannot delete the last admin account."
	}
	return "Authentication error."
}
