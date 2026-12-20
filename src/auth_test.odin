package main

import "core:strings"
import "core:testing"
import "core:time"
import "../epub"
import "../sqlite3"

@(test)
test_password_hash_and_verify :: proc(t: ^testing.T) {
	pw_hash, hash_err := hash_password("secret123")
	testing.expect_value(t, hash_err, nil)
	defer delete(pw_hash)

	testing.expect(t, strings.has_prefix(pw_hash, "argon2id$"))
	testing.expect(t, verify_password("secret123", pw_hash))
	testing.expect(t, !verify_password("wrongpass", pw_hash))
	testing.expect(t, !verify_password("", pw_hash))
	testing.expect(t, !verify_password("secret123", "invalid"))
	testing.expect(t, !verify_password("secret123", "bcrypt$19456$2$1$00$00"))
	testing.expect(t, !verify_password("secret123", "argon2id$0$0$0$00$00"))
	testing.expect(t, !verify_password("secret123", "argon2id$19456$2$1$zzzz$00000000"))
}

@(test)
test_validation_helpers :: proc(t: ^testing.T) {
	testing.expect(t, validate_email("alice@example.com"))
	testing.expect(t, !validate_email(""))
	testing.expect(t, !validate_email("alice"))
	testing.expect(t, !validate_email("@example.com"))
	testing.expect(t, !validate_email("alice@"))
	testing.expect(t, !validate_email("alice@localhost"))
	testing.expect(t, !validate_email("alice@.com"))
	testing.expect(t, !validate_email("alice@example.com."))
	testing.expect(t, !validate_email("a b@example.com"))
	testing.expect(t, !validate_email("a@b@example.com"))

	testing.expect(t, validate_username("alice"))
	testing.expect(t, validate_username("alice_01-dev"))
	testing.expect(t, !validate_username("a"))
	testing.expect(t, !validate_username("alice!"))
	testing.expect(t, !validate_username("alice smith"))

	testing.expect(t, validate_password("123456"))
	testing.expect(t, !validate_password("12345"))
}

@(test)
test_signup_first_user_is_admin_and_uniqueness :: proc(t: ^testing.T) {
	db, db_err := sqlite3.open(":memory:")
	testing.expect_value(t, db_err, nil)
	defer sqlite3.close(db)

	testing.expect_value(t, init_db(db), nil)

	pw_hash, h_err := hash_password("password123")
	testing.expect_value(t, h_err, nil)
	defer delete(pw_hash)

	u1, err1 := create_user(db, " Alice@Example.com ", "Alice", pw_hash)
	testing.expect_value(t, err1, nil)
	defer destroy_user(u1)

	testing.expect(t, u1.id > 0)
	testing.expect_value(t, u1.email, "alice@example.com")
	testing.expect_value(t, u1.username, "Alice")
	testing.expect_value(t, u1.is_admin, true)

	u2, err2 := create_user(db, "bob@example.com", "Bob", pw_hash)
	testing.expect_value(t, err2, nil)
	defer destroy_user(u2)

	testing.expect(t, u2.id > u1.id)
	testing.expect_value(t, u2.is_admin, false)

	_, dup_email_err := create_user(db, "ALICE@EXAMPLE.COM", "SomeoneElse", pw_hash)
	testing.expect_value(t, dup_email_err, Auth_Error(Auth_Failure.Email_Taken))

	_, dup_name_err := create_user(db, "other@example.com", "alice", pw_hash)
	testing.expect_value(t, dup_name_err, Auth_Error(Auth_Failure.Username_Taken))

	by_email, found_email, e_err := get_user_by_identifier(db, "ALICE@example.com")
	testing.expect_value(t, e_err, nil)
	testing.expect_value(t, found_email, true)
	defer destroy_user(by_email)
	testing.expect_value(t, by_email.id, u1.id)

	by_name, found_name, n_err := get_user_by_identifier(db, "bob")
	testing.expect_value(t, n_err, nil)
	testing.expect_value(t, found_name, true)
	defer destroy_user(by_name)
	testing.expect_value(t, by_name.id, u2.id)

	_, not_found, nf_err := get_user_by_identifier(db, "nobody")
	testing.expect_value(t, nf_err, nil)
	testing.expect_value(t, not_found, false)
}

@(test)
test_sessions_lifecycle :: proc(t: ^testing.T) {
	db, db_err := sqlite3.open(":memory:")
	testing.expect_value(t, db_err, nil)
	defer sqlite3.close(db)

	testing.expect_value(t, init_db(db), nil)

	pw_hash, h_err := hash_password("password123")
	testing.expect_value(t, h_err, nil)
	defer delete(pw_hash)

	u1, u_err := create_user(db, "admin@example.com", "admin", pw_hash)
	testing.expect_value(t, u_err, nil)
	defer destroy_user(u1)

	token, s_err := create_session(db, u1.id, context.allocator)
	testing.expect_value(t, s_err, nil)
	defer delete(token)
	testing.expect(t, len(token) == 64)

	loaded, found, g_err := get_user_by_session_token(db, token, context.allocator)
	testing.expect_value(t, g_err, nil)
	testing.expect_value(t, found, true)
	defer destroy_user(loaded)
	testing.expect_value(t, loaded.id, u1.id)
	testing.expect_value(t, loaded.username, "admin")
	testing.expect_value(t, loaded.is_admin, true)

	_, bad_found, bad_err := get_user_by_session_token(db, "not-a-real-token", context.allocator)
	testing.expect_value(t, bad_err, nil)
	testing.expect_value(t, bad_found, false)

	tok_hash, th_err := hash_session_token(token, context.allocator)
	testing.expect_value(t, th_err, nil)
	defer delete(tok_hash)

	past := time.to_unix_seconds(time.now()) - 10
	testing.expect_value(t, sqlite3.exec(db, "UPDATE sessions SET expires_at = ?1 WHERE token = ?2;", past, tok_hash), nil)

	_, exp_found, exp_err := get_user_by_session_token(db, token, context.allocator)
	testing.expect_value(t, exp_err, nil)
	testing.expect_value(t, exp_found, false)

	token2, s2_err := create_session(db, u1.id, context.allocator)
	testing.expect_value(t, s2_err, nil)
	defer delete(token2)

	testing.expect_value(t, delete_session(db, token2), nil)

	_, del_found, del_err := get_user_by_session_token(db, token2, context.allocator)
	testing.expect_value(t, del_err, nil)
	testing.expect_value(t, del_found, false)
}

@(test)
test_profile_update_and_password_change :: proc(t: ^testing.T) {
	db, db_err := sqlite3.open(":memory:")
	testing.expect_value(t, db_err, nil)
	defer sqlite3.close(db)

	testing.expect_value(t, init_db(db), nil)

	hash1, h1_err := hash_password("oldpassword")
	testing.expect_value(t, h1_err, nil)
	defer delete(hash1)

	u1, err1 := create_user(db, "one@example.com", "user_one", hash1)
	testing.expect_value(t, err1, nil)
	defer destroy_user(u1)

	u2, err2 := create_user(db, "two@example.com", "user_two", hash1)
	testing.expect_value(t, err2, nil)
	defer destroy_user(u2)

	testing.expect_value(t, update_user_profile(db, u1.id, "two@example.com", "user_one"), Auth_Error(Auth_Failure.Email_Taken))
	testing.expect_value(t, update_user_profile(db, u1.id, "one@example.com", "USER_TWO"), Auth_Error(Auth_Failure.Username_Taken))
	testing.expect_value(t, update_user_profile(db, u1.id, "one@example.com", "user_one"), nil)
	testing.expect_value(t, update_user_profile(db, u1.id, "NewOne@Example.com", "new_one"), nil)

	reloaded, found, g_err := get_user_by_id(db, u1.id)
	testing.expect_value(t, g_err, nil)
	testing.expect_value(t, found, true)
	defer destroy_user(reloaded)
	testing.expect_value(t, reloaded.email, "newone@example.com")
	testing.expect_value(t, reloaded.username, "new_one")

	hash2, h2_err := hash_password("newpassword")
	testing.expect_value(t, h2_err, nil)
	defer delete(hash2)

	testing.expect_value(t, update_user_password(db, u1.id, hash2), nil)

	reloaded2, found2, g2_err := get_user_by_id(db, u1.id)
	testing.expect_value(t, g2_err, nil)
	testing.expect_value(t, found2, true)
	defer destroy_user(reloaded2)
	testing.expect(t, !verify_password("oldpassword", reloaded2.password_hash))
	testing.expect(t, verify_password("newpassword", reloaded2.password_hash))
}

@(test)
test_series_hearts :: proc(t: ^testing.T) {
	db, db_err := sqlite3.open(":memory:")
	testing.expect_value(t, db_err, nil)
	defer sqlite3.close(db)

	testing.expect_value(t, init_db(db), nil)

	testing.expect_value(t, sqlite3.exec(db, "INSERT INTO series (name, author) VALUES ('Alpha Series', 'Auth A');"), nil)
	s1_id := sqlite3.last_insert_rowid(db)
	testing.expect_value(t, sqlite3.exec(db, "INSERT INTO series (name, author) VALUES ('Beta Series', 'Auth B');"), nil)
	s2_id := sqlite3.last_insert_rowid(db)

	pw_hash, h_err := hash_password("password123")
	testing.expect_value(t, h_err, nil)
	defer delete(pw_hash)

	u1, err1 := create_user(db, "u1@example.com", "u1", pw_hash)
	testing.expect_value(t, err1, nil)
	defer destroy_user(u1)

	u2, err2 := create_user(db, "u2@example.com", "u2", pw_hash)
	testing.expect_value(t, err2, nil)
	defer destroy_user(u2)

	hearted, count, found, t1_err := toggle_series_heart(db, u1.id, s1_id)
	testing.expect_value(t, t1_err, nil)
	testing.expect_value(t, found, true)
	testing.expect_value(t, hearted, true)
	testing.expect_value(t, count, i64(1))

	hearted2, count2, found2, t2_err := toggle_series_heart(db, u2.id, s1_id)
	testing.expect_value(t, t2_err, nil)
	testing.expect_value(t, found2, true)
	testing.expect_value(t, hearted2, true)
	testing.expect_value(t, count2, i64(2))

	info_hearted, info_count, i_err := get_series_heart_info(db, s1_id, u1.id)
	testing.expect_value(t, i_err, nil)
	testing.expect_value(t, info_hearted, true)
	testing.expect_value(t, info_count, i64(2))

	guest_hearted, guest_count, g_err := get_series_heart_info(db, s1_id, 0)
	testing.expect_value(t, g_err, nil)
	testing.expect_value(t, guest_hearted, false)
	testing.expect_value(t, guest_count, i64(2))

	list_u1, l_err := list_series_for_user(db, u1.id)
	testing.expect_value(t, l_err, nil)
	defer destroy_series_list(list_u1)
	testing.expect_value(t, len(list_u1), 2)
	testing.expect_value(t, list_u1[0].id, s1_id)
	testing.expect_value(t, list_u1[0].heart_count, i64(2))
	testing.expect_value(t, list_u1[0].hearted, true)
	testing.expect_value(t, list_u1[1].id, s2_id)
	testing.expect_value(t, list_u1[1].heart_count, i64(0))
	testing.expect_value(t, list_u1[1].hearted, false)

	favs, f_err := list_hearted_series(db, u1.id)
	testing.expect_value(t, f_err, nil)
	defer destroy_series_list(favs)
	testing.expect_value(t, len(favs), 1)
	testing.expect_value(t, favs[0].id, s1_id)

	unhearted, count3, found3, t3_err := toggle_series_heart(db, u1.id, s1_id)
	testing.expect_value(t, t3_err, nil)
	testing.expect_value(t, found3, true)
	testing.expect_value(t, unhearted, false)
	testing.expect_value(t, count3, i64(1))

	_, _, nf_found, nf_err := toggle_series_heart(db, u1.id, 99999)
	testing.expect_value(t, nf_err, nil)
	testing.expect_value(t, nf_found, false)
}

@(test)
test_admin_stats_and_views_rendering :: proc(t: ^testing.T) {
	db, db_err := sqlite3.open(":memory:")
	testing.expect_value(t, db_err, nil)
	defer sqlite3.close(db)

	testing.expect_value(t, init_db(db), nil)
	testing.expect_value(t, sqlite3.exec(db, "INSERT INTO series (name, author) VALUES ('S1', 'A1');"), nil)
	s_id := sqlite3.last_insert_rowid(db)
	testing.expect_value(t, sqlite3.exec(db, "INSERT INTO volumes (series_id, name, epub_path) VALUES (?1, 'V1', 'lib/v1.epub');", s_id), nil)

	pw_hash, h_err := hash_password("password123")
	testing.expect_value(t, h_err, nil)
	defer delete(pw_hash)

	admin_user, u_err := create_user(db, "admin@example.com", "admin", pw_hash)
	testing.expect_value(t, u_err, nil)
	defer destroy_user(admin_user)

	stats, st_err := get_admin_stats(db)
	testing.expect_value(t, st_err, nil)
	testing.expect_value(t, stats.series_count, i64(1))
	testing.expect_value(t, stats.volume_count, i64(1))
	testing.expect_value(t, stats.user_count, i64(1))

	login_html := render_login("alice", "Bad credentials")
	testing.expect(t, strings.contains(login_html, `action="/login"`))
	testing.expect(t, strings.contains(login_html, `value="alice"`))
	testing.expect(t, strings.contains(login_html, `Bad credentials`))

	signup_html := render_signup("a@b.com", "alice", "Username taken")
	testing.expect(t, strings.contains(signup_html, `action="/signup"`))
	testing.expect(t, strings.contains(signup_html, `value="a@b.com"`))
	testing.expect(t, strings.contains(signup_html, `value="alice"`))
	testing.expect(t, strings.contains(signup_html, `Username taken`))

	hearted_items := [1]Series{
		{
			id           = 7,
			name         = "Hearted Series",
			author       = "Author",
			volume_count = 2,
			heart_count  = 3,
			hearted      = true,
		},
	}

	empty_profile_html := render_profile(admin_user, hearted_items[:], "", false, "", false)
	testing.expect(t, !strings.contains(empty_profile_html, `<details open>`))

	profile_html := render_profile(admin_user, hearted_items[:], "Profile updated.", false, "", false)
	testing.expect(t, strings.contains(profile_html, `<details open>`))
	testing.expect(t, strings.contains(profile_html, `@admin`))
	testing.expect(t, strings.contains(profile_html, `Admin`))
	testing.expect(t, strings.contains(profile_html, `Profile updated.`))
	testing.expect(t, strings.contains(profile_html, `Hearted Series`))
	testing.expect(t, strings.contains(profile_html, `series-heart-badge hearted`))

	pw_profile_html := render_profile(admin_user, hearted_items[:], "", false, "Password updated.", false)
	testing.expect(t, strings.contains(pw_profile_html, `<details open>`))
	testing.expect(t, strings.contains(pw_profile_html, `Password updated.`))

	admin_html := render_admin(&admin_user, stats, "Library scan complete: 0 volume(s) added.", false)
	testing.expect(t, strings.contains(admin_html, `id="admin-scan-panel"`))
	testing.expect(t, strings.contains(admin_html, `action="/admin/scan"`))
	testing.expect(t, strings.contains(admin_html, `Force Scan Library`))
	testing.expect(t, strings.contains(admin_html, `Library scan complete: 0 volume(s) added.`))

	guest_index := render_index(hearted_items[:], nil)
	testing.expect(t, strings.contains(guest_index, `href="/login"`))
	testing.expect(t, strings.contains(guest_index, `href="/signup"`))
	testing.expect(t, strings.contains(guest_index, `data-theme-toggle`))
	testing.expect(t, !strings.contains(guest_index, `href="/admin"`))
	testing.expect(t, !strings.contains(guest_index, `id="user-menu"`))

	admin_index := render_index(hearted_items[:], &admin_user)
	testing.expect(t, strings.contains(admin_index, `id="user-menu-trigger"`))
	testing.expect(t, strings.contains(admin_index, `id="user-menu-panel"`))
	testing.expect(t, strings.contains(admin_index, `href="/admin"`))
	testing.expect(t, strings.contains(admin_index, `href="/history"`))
	testing.expect(t, strings.contains(admin_index, `data-theme-select`))
	testing.expect(t, strings.contains(admin_index, `value="latte"`))
	testing.expect(t, strings.contains(admin_index, `Light (Latte)`))
	testing.expect(t, !strings.contains(admin_index, `frappe`))
	testing.expect(t, strings.contains(admin_index, `action="/logout"`))
	testing.expect(t, !strings.contains(admin_index, `href="/profile"`))

	member_user := User{id = 99, email = "member@example.com", username = "member", is_admin = false}
	member_index := render_index(hearted_items[:], &member_user)
	testing.expect(t, strings.contains(member_index, `id="user-menu-trigger"`))
	testing.expect(t, !strings.contains(member_index, `href="/admin"`))
	testing.expect(t, strings.contains(member_index, `href="/history"`))
	testing.expect(t, strings.contains(member_index, `data-theme-select`))
	testing.expect(t, strings.contains(member_index, `action="/logout"`))

	s := Series{id = 7, name = "Hearted Series", author = "Author"}
	tocs := [0][]epub.Toc_Entry{}
	guest_series := render_series(s, tocs[:], nil, false, 3)
	testing.expect(t, strings.contains(guest_series, `id="heart-control"`))
	testing.expect(t, strings.contains(guest_series, `href="/login"`))
	testing.expect(t, strings.contains(guest_series, `<span class="heart-count">3</span>`))

	user_series := render_series(s, tocs[:], &admin_user, true, 3)
	testing.expect(t, strings.contains(user_series, `action="/series/7/heart"`))
	testing.expect(t, strings.contains(user_series, `aria-pressed="true"`))
	testing.expect(t, strings.contains(user_series, `Hearted`))
}

@(test)
test_series_visibility_and_admin_controls :: proc(t: ^testing.T) {
	db, db_err := sqlite3.open(":memory:")
	testing.expect_value(t, db_err, nil)
	defer sqlite3.close(db)

	testing.expect_value(t, init_db(db), nil)

	testing.expect_value(t, sqlite3.exec(db, "INSERT INTO series (name, author) VALUES ('Alpha Public', 'Auth A');"), nil)
	s1_id := sqlite3.last_insert_rowid(db)
	testing.expect_value(t, sqlite3.exec(db, "INSERT INTO volumes (series_id, name, epub_path) VALUES (?1, 'Vol 1', 'lib/a1.epub');", s1_id), nil)
	v1_id := sqlite3.last_insert_rowid(db)

	testing.expect_value(t, sqlite3.exec(db, "INSERT INTO series (name, author) VALUES ('Beta Private', 'Auth B');"), nil)
	s2_id := sqlite3.last_insert_rowid(db)
	testing.expect_value(t, sqlite3.exec(db, "INSERT INTO volumes (series_id, name, epub_path) VALUES (?1, 'Vol 1', 'lib/b1.epub');", s2_id), nil)
	v2_id := sqlite3.last_insert_rowid(db)

	pw_hash, h_err := hash_password("password123")
	testing.expect_value(t, h_err, nil)
	defer delete(pw_hash)

	admin_user, a_err := create_user(db, "admin@example.com", "admin", pw_hash)
	testing.expect_value(t, a_err, nil)
	defer destroy_user(admin_user)

	member_user, m_err := create_user(db, "member@example.com", "member", pw_hash)
	testing.expect_value(t, m_err, nil)
	defer destroy_user(member_user)

	vis_priv, ok_priv := parse_visibility_param("private")
	testing.expect_value(t, ok_priv, true)
	testing.expect_value(t, vis_priv, true)

	vis_pub, ok_pub := parse_visibility_param("Public")
	testing.expect_value(t, ok_pub, true)
	testing.expect_value(t, vis_pub, false)

	_, ok_bad := parse_visibility_param("unlisted")
	testing.expect_value(t, ok_bad, false)

	found_missing, err_missing := set_series_visibility(db, 99999, true)
	testing.expect_value(t, err_missing, nil)
	testing.expect_value(t, found_missing, false)

	found_set, err_set := set_series_visibility(db, s2_id, true)
	testing.expect_value(t, err_set, nil)
	testing.expect_value(t, found_set, true)

	guest_list, gl_err := list_series_for_user(db, 0)
	testing.expect_value(t, gl_err, nil)
	defer destroy_series_list(guest_list)
	testing.expect_value(t, len(guest_list), 1)
	testing.expect_value(t, guest_list[0].id, s1_id)
	testing.expect_value(t, guest_list[0].is_private, false)

	member_list, ml_err := list_series_for_user(db, member_user.id)
	testing.expect_value(t, ml_err, nil)
	defer destroy_series_list(member_list)
	testing.expect_value(t, len(member_list), 2)
	testing.expect_value(t, member_list[0].is_private, false)
	testing.expect_value(t, member_list[1].is_private, true)

	all_list, al_err := list_series(db)
	testing.expect_value(t, al_err, nil)
	defer destroy_series_list(all_list)
	testing.expect_value(t, len(all_list), 2)
	testing.expect_value(t, all_list[0].is_private, false)
	testing.expect_value(t, all_list[1].is_private, true)

	s2_loaded, s2_found, s2_err := get_series(db, s2_id)
	testing.expect_value(t, s2_err, nil)
	testing.expect_value(t, s2_found, true)
	defer destroy_series(s2_loaded)
	testing.expect_value(t, s2_loaded.is_private, true)

	v1_detail, v1_found, v1_err := get_volume_detail(db, v1_id)
	testing.expect_value(t, v1_err, nil)
	testing.expect_value(t, v1_found, true)
	defer destroy_volume_detail(v1_detail)
	testing.expect_value(t, v1_detail.is_private, false)

	v2_detail, v2_found, v2_err := get_volume_detail(db, v2_id)
	testing.expect_value(t, v2_err, nil)
	testing.expect_value(t, v2_found, true)
	defer destroy_volume_detail(v2_detail)
	testing.expect_value(t, v2_detail.is_private, true)

	stats, st_err := get_admin_stats(db)
	testing.expect_value(t, st_err, nil)

	admin_html := render_admin(&admin_user, stats, "", false, all_list)
	testing.expect(t, strings.contains(admin_html, `id="admin-novels-panel"`))
	testing.expect(t, strings.contains(admin_html, `Alpha Public`))
	testing.expect(t, strings.contains(admin_html, `Beta Private`))
	testing.expect(t, !strings.contains(admin_html, `visibility-badge`))
	testing.expect(t, strings.contains(admin_html, `&#10003; Public`))
	testing.expect(t, strings.contains(admin_html, `&#10003; Private`))
	testing.expect(t, strings.contains(admin_html, `action="/admin/series/1/visibility/public"`))
	testing.expect(t, strings.contains(admin_html, `action="/admin/series/2/visibility/private"`))

	tocs := [0][]epub.Toc_Entry{}
	admin_series_html := render_series(s2_loaded, tocs[:], &admin_user, false, 0)
	testing.expect(t, strings.contains(admin_series_html, `id="series-visibility-control"`))
	testing.expect(t, strings.contains(admin_series_html, `&#10003; Private`))
	testing.expect(t, strings.contains(admin_series_html, `action="/series/2/visibility/public"`))
	testing.expect(t, strings.contains(admin_series_html, `action="/series/2/visibility/private"`))

	member_series_html := render_series(s2_loaded, tocs[:], &member_user, false, 0)
	testing.expect(t, !strings.contains(member_series_html, `id="series-visibility-control"`))
	testing.expect(t, !strings.contains(member_series_html, `visibility-badge`))

	index_html := render_index(member_list, &member_user)
	testing.expect(t, !strings.contains(index_html, `series-private-badge`))

	found_pub, err_pub := set_series_visibility(db, s2_id, false)
	testing.expect_value(t, err_pub, nil)
	testing.expect_value(t, found_pub, true)

	guest_list2, gl2_err := list_series_for_user(db, 0)
	testing.expect_value(t, gl2_err, nil)
	defer destroy_series_list(guest_list2)
	testing.expect_value(t, len(guest_list2), 2)
}

@(test)
test_registration_setting_and_manual_account_creation :: proc(t: ^testing.T) {
	db, db_err := sqlite3.open(":memory:")
	testing.expect_value(t, db_err, nil)
	defer sqlite3.close(db)

	testing.expect_value(t, init_db(db), nil)

	reg_default, def_err := get_registration_enabled(db)
	testing.expect_value(t, def_err, nil)
	testing.expect_value(t, reg_default, true)

	testing.expect_value(t, set_registration_enabled(db, false), nil)
	reg_off, off_err := get_registration_enabled(db)
	testing.expect_value(t, off_err, nil)
	testing.expect_value(t, reg_off, false)

	testing.expect_value(t, set_registration_enabled(db, true), nil)
	reg_on, on_err := get_registration_enabled(db)
	testing.expect_value(t, on_err, nil)
	testing.expect_value(t, reg_on, true)

	en_val, en_ok := parse_registration_param("Enabled")
	testing.expect_value(t, en_ok, true)
	testing.expect_value(t, en_val, true)

	dis_val, dis_ok := parse_registration_param("disabled")
	testing.expect_value(t, dis_ok, true)
	testing.expect_value(t, dis_val, false)

	_, bad_ok := parse_registration_param("maybe")
	testing.expect_value(t, bad_ok, false)

	pw_hash, h_err := hash_password("password123")
	testing.expect_value(t, h_err, nil)
	defer delete(pw_hash)

	u1, err1 := create_user(db, "admin1@example.com", "admin1", pw_hash)
	testing.expect_value(t, err1, nil)
	defer destroy_user(u1)
	testing.expect_value(t, u1.is_admin, true)

	u2, err2 := create_user(db, "member@example.com", "member", pw_hash, force_admin = false)
	testing.expect_value(t, err2, nil)
	defer destroy_user(u2)
	testing.expect_value(t, u2.is_admin, false)

	u3, err3 := create_user(db, "admin2@example.com", "admin2", pw_hash, force_admin = true)
	testing.expect_value(t, err3, nil)
	defer destroy_user(u3)
	testing.expect_value(t, u3.is_admin, true)

	empty_series := [0]Series{}
	guest_index_off := render_index(empty_series[:], nil, nil, false)
	testing.expect(t, strings.contains(guest_index_off, `href="/login"`))
	testing.expect(t, !strings.contains(guest_index_off, `href="/signup"`))

	login_off := render_login("", "", nil, false)
	testing.expect(t, !strings.contains(login_off, `href="/signup"`))

	login_on := render_login("", "", nil, true)
	testing.expect(t, strings.contains(login_on, `href="/signup"`))

	signup_disabled := render_signup_disabled()
	testing.expect(t, strings.contains(signup_disabled, `Registration Disabled`))
	testing.expect(t, !strings.contains(signup_disabled, `action="/signup"`))
	testing.expect(t, strings.contains(signup_disabled, `href="/login"`))

	stats, st_err := get_admin_stats(db)
	testing.expect_value(t, st_err, nil)
	testing.expect_value(t, stats.user_count, i64(3))

	admin_html_off := render_admin(&u1, stats, "", false, nil, false, "Account @member created.", false)
	testing.expect(t, strings.contains(admin_html_off, `id="admin-registration-panel"`))
	testing.expect(t, strings.contains(admin_html_off, `action="/admin/settings/registration/enabled"`))
	testing.expect(t, strings.contains(admin_html_off, `action="/admin/settings/registration/disabled"`))
	testing.expect(t, strings.contains(admin_html_off, `&#10003; Disabled`))
	testing.expect(t, !strings.contains(admin_html_off, `visibility-badge`))
	testing.expect(t, strings.contains(admin_html_off, `id="admin-create-user-panel"`))
	testing.expect(t, strings.contains(admin_html_off, `action="/admin/users"`))
	testing.expect(t, strings.contains(admin_html_off, `<details open>`))
	testing.expect(t, strings.contains(admin_html_off, `Account @member created.`))

	admin_html_on := render_admin(&u1, stats, "", false, nil, true)
	testing.expect(t, strings.contains(admin_html_on, `&#10003; Enabled`))
	testing.expect(t, !strings.contains(admin_html_on, `visibility-badge`))
	testing.expect(t, !strings.contains(admin_html_on, `<details open>`))

	users, lu_err := list_users(db)
	testing.expect_value(t, lu_err, nil)
	defer destroy_users(users)
	testing.expect_value(t, len(users), 3)
	testing.expect_value(t, users[0].username, "admin1")
	testing.expect_value(t, users[1].username, "member")
	testing.expect_value(t, users[2].username, "admin2")

	admin_users_html := render_admin(&u1, stats, "", false, nil, true, "", false, "", "", false, users)
	testing.expect(t, strings.contains(admin_users_html, `id="admin-users-panel"`))
	testing.expect(t, strings.contains(admin_users_html, `id="admin-user-row-1"`))
	testing.expect(t, strings.contains(admin_users_html, `>You</span>`))
	testing.expect(t, strings.contains(admin_users_html, `action="/admin/users/2/delete"`))
	testing.expect(t, strings.contains(admin_users_html, `action="/admin/users/3/delete"`))
	testing.expect(t, !strings.contains(admin_users_html, `action="/admin/users/1/delete"`))

	_, self_err := delete_user(db, u1.id, u1.id)
	testing.expect_value(t, self_err, Auth_Error(Auth_Failure.Cannot_Delete_Self))

	_, missing_err := delete_user(db, 99999, u1.id)
	testing.expect_value(t, missing_err, Auth_Error(Auth_Failure.User_Not_Found))

	u2_tok, u2_tok_err := create_session(db, u2.id, context.allocator)
	testing.expect_value(t, u2_tok_err, nil)
	defer delete(u2_tok)

	del_u2_ok, del_u2_err := delete_user(db, u2.id, u1.id)
	testing.expect_value(t, del_u2_err, nil)
	testing.expect_value(t, del_u2_ok, true)

	_, u2_found, u2_find_err := get_user_by_id(db, u2.id)
	testing.expect_value(t, u2_find_err, nil)
	testing.expect_value(t, u2_found, false)

	_, sess_found, sess_find_err := get_user_by_session_token(db, u2_tok, context.allocator)
	testing.expect_value(t, sess_find_err, nil)
	testing.expect_value(t, sess_found, false)

	del_u3_ok, del_u3_err := delete_user(db, u3.id, u1.id)
	testing.expect_value(t, del_u3_err, nil)
	testing.expect_value(t, del_u3_ok, true)

	users_after, lua_err := list_users(db)
	testing.expect_value(t, lua_err, nil)
	defer destroy_users(users_after)
	testing.expect_value(t, len(users_after), 1)
	testing.expect_value(t, users_after[0].id, u1.id)
}
