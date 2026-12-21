package main

import "core:fmt"
import "core:log"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:terminal"
import "core:time"
import http "core:http/server"
import "../epub"
import "../sqlite3"

NOVELLA_VERSION :: #config(NOVELLA_VERSION, "dev")

App :: struct {
	db:           ^sqlite3.Sqlite3,
	mutex:        sync.Mutex,
	upload_mutex: sync.Mutex,
	library_dir:  string,
	covers_dir:   string,
	staging_dir:  string,
}

COVER_FALLBACK_URL :: "/static/cover-fallback.png"

cover_url :: proc(cover_path: string) -> string {
	if len(cover_path) == 0 {
		return ""
	}
	if cover_path[0] == '/' {
		return cover_path
	}
	return fmt.tprintf("/%s", cover_path)
}

cover_url_or_fallback :: proc(cover_path: string) -> string {
	url := cover_url(cover_path)
	if len(url) == 0 {
		return COVER_FALLBACK_URL
	}
	return url
}

count_toc_chapters :: proc(entries: []epub.Toc_Entry) -> int {
	count := 0
	for entry in entries {
		if len(entry.path) > 0 && !is_external_uri(entry.path) {
			count += 1
		}
		if len(entry.children) > 0 {
			count += count_toc_chapters(entry.children)
		}
	}
	return count
}

parse_visibility_param :: proc(raw: string) -> (is_private: bool, ok: bool) {
	if strings.equal_fold(raw, "private") {
		return true, true
	}
	if strings.equal_fold(raw, "public") {
		return false, true
	}
	return false, false
}

parse_registration_param :: proc(raw: string) -> (enabled: bool, ok: bool) {
	if strings.equal_fold(raw, "enabled") {
		return true, true
	}
	if strings.equal_fold(raw, "disabled") {
		return false, true
	}
	return false, false
}

redirect_to :: proc(ctx: ^http.Ctx, location: string) {
	ctx.res.status = .See_Other
	_ = http.set_header(ctx, .Location, location)
	http.respond(ctx)
}

is_datastar_request :: proc(ctx: ^http.Ctx) -> bool {
	val, ok := http.get_header(ctx, "Datastar-Request")
	return ok && strings.equal_fold(val, "true")
}

// TODO(Aronic): Put on utils
respond_html_no_store :: proc(ctx: ^http.Ctx, html: string) {
	_ = http.set_header(ctx, .Cache_Control, "no-store")
	http.respond_html(ctx, html)
}

respond_sse :: proc(ctx: ^http.Ctx, payload: string) {
	_ = http.set_header(ctx, .Content_Type, "text/event-stream; charset=utf-8")
	_ = http.set_header(ctx, .Cache_Control, "no-cache")
	http.respond_bytes(ctx, transmute([]byte)payload)
}

set_session_cookie :: proc(ctx: ^http.Ctx, raw_token: string) {
	_ = http.set_cookie(ctx, http.Cookie{
		name         = SESSION_COOKIE_NAME,
		value        = raw_token,
		path         = "/",
		max_age_secs = SESSION_MAX_AGE_SECS,
		same_site    = .Lax,
		http_only    = true,
	})
}

clear_session_cookie :: proc(ctx: ^http.Ctx) {
	_ = http.set_cookie(ctx, http.Cookie{
		name         = SESSION_COOKIE_NAME,
		value        = "",
		path         = "/",
		max_age_secs = 0,
		same_site    = .Lax,
		http_only    = true,
	})
}

get_current_user :: proc(app: ^App, ctx: ^http.Ctx) -> (user: User, ok: bool) {
	token, has_cookie := http.get_cookie(ctx, SESSION_COOKIE_NAME)
	if !has_cookie || len(token) == 0 {
		return {}, false
	}

	sync.mutex_lock(&app.mutex)
	u, found, err := get_user_by_session_token(app.db, token, context.temp_allocator)
	sync.mutex_unlock(&app.mutex)

	if err != nil {
		log.errorf("failed to lookup session: %v", err)
		return {}, false
	}
	if !found {
		return {}, false
	}
	return u, true
}

get_app_registration_enabled :: proc(app: ^App) -> (bool, sqlite3.Error) {
	sync.mutex_lock(&app.mutex)
	enabled, err := get_registration_enabled(app.db)
	sync.mutex_unlock(&app.mutex)
	return enabled, err
}

handle_index :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	app := (^App)(user_data)
	user, has_user := get_current_user(app, ctx)
	user_id := user.id if has_user else 0

	sync.mutex_lock(&app.mutex)
	series_list, err := list_series_for_user(app.db, user_id, context.temp_allocator)
	allow_registration, reg_err := get_registration_enabled(app.db)
	continue_items: []History_Entry = nil
	cont_err: Progress_Error = nil
	if has_user && err == nil {
		continue_items, cont_err = list_continue_reading(app.db, user.id, 4, context.temp_allocator)
	}
	sync.mutex_unlock(&app.mutex)

	if err != nil || reg_err != nil || cont_err != nil {
		log.errorf("failed to list series: %v / %v / %v", err, reg_err, cont_err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return
	}

	user_ptr := &user if has_user else nil
	respond_html_no_store(ctx, render_index(series_list, user_ptr, continue_items, allow_registration))
}

handle_series :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	id, ok := http.route_param_int(ctx, "id")
	if !ok || id <= 0 {
		ctx.res.status = .Bad_Request
		http.respond_plain(ctx, "Bad Request")
		return
	}

	app := (^App)(user_data)
	user, has_user := get_current_user(app, ctx)
	user_id := user.id if has_user else 0

	sync.mutex_lock(&app.mutex)
	series, found, err := get_series(app.db, i64(id), context.temp_allocator)
	hearted, heart_count, heart_err := get_series_heart_info(app.db, i64(id), user_id)
	allow_registration, reg_err := get_registration_enabled(app.db)
	progress_items: []Chapter_Progress = nil
	prog_err: Progress_Error = nil
	if has_user && err == nil && found {
		progress_items, prog_err = list_series_progress(app.db, user.id, i64(id), context.temp_allocator)
	}
	sync.mutex_unlock(&app.mutex)

	if err != nil || heart_err != nil || reg_err != nil || prog_err != nil {
		log.errorf("failed to load series %d: %v / %v / %v / %v", id, err, heart_err, reg_err, prog_err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return
	}

	if !found {
		ctx.res.status = .Not_Found
		http.respond_plain(ctx, "Not Found")
		return
	}

	if !has_user && series.is_private {
		redirect_to(ctx, "/login")
		return
	}

	volume_tocs := make([][]epub.Toc_Entry, len(series.volumes), context.temp_allocator)
	for v, i in series.volumes {
		toc, toc_err := load_volume_toc(v.epub_path, context.temp_allocator)
		if toc_err != nil {
			log.warnf("failed to load toc for %s: %v", v.epub_path, toc_err)
			continue
		}
		volume_tocs[i] = toc
	}

	user_ptr := &user if has_user else nil
	respond_html_no_store(ctx, render_series(series, volume_tocs, user_ptr, hearted, heart_count, progress_items, allow_registration))
}

handle_read :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	volume_id, vol_ok := http.route_param_int(ctx, "volume_id")
	chapter, ch_ok := http.route_param_int(ctx, "chapter")
	if !vol_ok || !ch_ok || volume_id <= 0 || chapter <= 0 {
		ctx.res.status = .Bad_Request
		http.respond_plain(ctx, "Bad Request")
		return
	}

	app := (^App)(user_data)
	user, has_user := get_current_user(app, ctx)

	sync.mutex_lock(&app.mutex)
	vol, found, err := get_volume_detail(app.db, i64(volume_id), context.temp_allocator)
	allow_registration, reg_err := get_registration_enabled(app.db)
	sync.mutex_unlock(&app.mutex)

	if err != nil || reg_err != nil {
		log.errorf("failed to load volume %d: %v / %v", volume_id, err, reg_err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return
	}

	if !found {
		ctx.res.status = .Not_Found
		http.respond_plain(ctx, "Not Found")
		return
	}

	if !has_user && vol.is_private {
		redirect_to(ctx, "/login")
		return
	}

	book, open_err := epub.open(vol.epub_path)
	if open_err != nil {
		log.errorf("failed to open epub %s: %v", vol.epub_path, open_err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return
	}
	defer epub.close(&book)

	chapters := flatten_book_chapters(&book, context.temp_allocator)
	if chapter > len(chapters) {
		ctx.res.status = .Not_Found
		http.respond_plain(ctx, "Not Found")
		return
	}

	content_html, content_err := load_chapter_content(&book, vol.id, chapters, chapter, context.temp_allocator)
	if content_err != nil {
		log.errorf("failed to load chapter %d of %s: %v", chapter, vol.epub_path, content_err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return
	}

	completed := false
	progress_items: []Chapter_Progress = nil
	if has_user {
		sync.mutex_lock(&app.mutex)
		if touch_err := touch_chapter_progress(app.db, user.id, vol.id, i64(chapter), chapters[chapter - 1].label); touch_err != nil {
			log.errorf("failed to touch progress: %v", touch_err)
		}
		prog, has_prog, prog_err := get_chapter_progress(app.db, user.id, vol.id, i64(chapter), context.temp_allocator)
		list_items, list_err := list_series_progress(app.db, user.id, vol.series_id, context.temp_allocator)
		sync.mutex_unlock(&app.mutex)
		if prog_err != nil {
			log.errorf("failed to load chapter progress: %v", prog_err)
		} else if has_prog {
			completed = prog.completed
		}
		if list_err != nil {
			log.errorf("failed to load series progress: %v", list_err)
		} else {
			progress_items = list_items
		}
	}

	prev_href := ""
	if chapter > 1 {
		prev_href = format_chapter_href(vol.id, chapter - 1, chapters[chapter - 2].fragment, context.temp_allocator)
	}
	next_href := ""
	if chapter < len(chapters) {
		next_href = format_chapter_href(vol.id, chapter + 1, chapters[chapter].fragment, context.temp_allocator)
	}

	user_ptr := &user if has_user else nil
	page_html := render_read(vol, chapters[chapter - 1].label, content_html, prev_href, next_href, user_ptr, chapter, completed, book.toc, chapters, progress_items, allow_registration)
	respond_html_no_store(ctx, page_html)
}

handle_login_get :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	app := (^App)(user_data)
	if _, ok := get_current_user(app, ctx); ok {
		redirect_to(ctx, "/profile")
		return
	}
	allow_registration, reg_err := get_app_registration_enabled(app)
	if reg_err != nil {
		log.errorf("failed to load registration setting: %v", reg_err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return
	}
	respond_html_no_store(ctx, render_login("", "", nil, allow_registration))
}

handle_login_post :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	app := (^App)(user_data)
	allow_registration, reg_err := get_app_registration_enabled(app)
	if reg_err != nil {
		log.errorf("failed to load registration setting: %v", reg_err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return
	}

	body, body_ok := http.body_parser_collect(ctx)
	if !body_ok {
		ctx.res.status = .Bad_Request
		respond_html_no_store(ctx, render_login("", "Invalid request body.", nil, allow_registration))
		return
	}

	form, form_ok := http.body_url_encoded(string(body))
	if !form_ok {
		ctx.res.status = .Bad_Request
		respond_html_no_store(ctx, render_login("", "Invalid form submission.", nil, allow_registration))
		return
	}

	identifier := strings.trim_space(form["identifier"])
	password := form["password"]

	if len(identifier) == 0 || len(password) == 0 {
		ctx.res.status = .Unauthorized
		respond_html_no_store(ctx, render_login(identifier, auth_failure_message(.Invalid_Credentials), nil, allow_registration))
		return
	}

	sync.mutex_lock(&app.mutex)
	user, found, lookup_err := get_user_by_identifier(app.db, identifier, context.temp_allocator)
	sync.mutex_unlock(&app.mutex)

	if lookup_err != nil {
		log.errorf("login lookup failed: %v", lookup_err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return
	}

	if !found || !verify_password(password, user.password_hash) {
		ctx.res.status = .Unauthorized
		respond_html_no_store(ctx, render_login(identifier, auth_failure_message(.Invalid_Credentials), nil, allow_registration))
		return
	}

	sync.mutex_lock(&app.mutex)
	token, sess_err := create_session(app.db, user.id, context.temp_allocator)
	sync.mutex_unlock(&app.mutex)

	if sess_err != nil {
		log.errorf("session creation failed: %v", sess_err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return
	}

	set_session_cookie(ctx, token)
	redirect_to(ctx, "/")
}

handle_signup_get :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	app := (^App)(user_data)
	if _, ok := get_current_user(app, ctx); ok {
		redirect_to(ctx, "/profile")
		return
	}
	allow_registration, reg_err := get_app_registration_enabled(app)
	if reg_err != nil {
		log.errorf("failed to load registration setting: %v", reg_err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return
	}
	if !allow_registration {
		ctx.res.status = .Forbidden
		respond_html_no_store(ctx, render_signup_disabled())
		return
	}
	respond_html_no_store(ctx, render_signup("", "", ""))
}

handle_signup_post :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	app := (^App)(user_data)
	body, body_ok := http.body_parser_collect(ctx)

	allow_registration, reg_err := get_app_registration_enabled(app)
	if reg_err != nil {
		log.errorf("failed to load registration setting: %v", reg_err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return
	}
	if !allow_registration {
		ctx.res.status = .Forbidden
		respond_html_no_store(ctx, render_signup_disabled())
		return
	}

	if !body_ok {
		ctx.res.status = .Bad_Request
		respond_html_no_store(ctx, render_signup("", "", "Invalid request body."))
		return
	}

	form, form_ok := http.body_url_encoded(string(body))
	if !form_ok {
		ctx.res.status = .Bad_Request
		respond_html_no_store(ctx, render_signup("", "", "Invalid form submission."))
		return
	}

	email := normalize_email(form["email"], context.temp_allocator)
	username := strings.trim_space(form["username"])
	password := form["password"]

	if !validate_email(email) {
		ctx.res.status = .Bad_Request
		respond_html_no_store(ctx, render_signup(email, username, auth_failure_message(.Invalid_Email)))
		return
	}
	if !validate_username(username) {
		ctx.res.status = .Bad_Request
		respond_html_no_store(ctx, render_signup(email, username, auth_failure_message(.Invalid_Username)))
		return
	}
	if !validate_password(password) {
		ctx.res.status = .Bad_Request
		respond_html_no_store(ctx, render_signup(email, username, auth_failure_message(.Invalid_Password)))
		return
	}

	pw_hash, hash_err := hash_password(password, context.temp_allocator)
	if hash_err != nil {
		log.errorf("password hashing failed: %v", hash_err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return
	}

	sync.mutex_lock(&app.mutex)
	still_allowed, recheck_err := get_registration_enabled(app.db)
	user: User
	create_err: Auth_Error = nil
	token := ""
	sess_err: Auth_Error = nil
	if recheck_err == nil && still_allowed {
		user, create_err = create_user(app.db, email, username, pw_hash, context.temp_allocator)
		if create_err == nil {
			token, sess_err = create_session(app.db, user.id, context.temp_allocator)
		}
	}
	sync.mutex_unlock(&app.mutex)

	if recheck_err != nil {
		log.errorf("failed to recheck registration setting: %v", recheck_err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return
	}
	if !still_allowed {
		ctx.res.status = .Forbidden
		respond_html_no_store(ctx, render_signup_disabled())
		return
	}

	if create_err != nil {
		if failure, is_failure := create_err.(Auth_Failure); is_failure {
			ctx.res.status = .Bad_Request
			respond_html_no_store(ctx, render_signup(email, username, auth_failure_message(failure)))
			return
		}
		log.errorf("create user failed: %v", create_err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return
	}

	if sess_err != nil {
		log.errorf("session creation failed: %v", sess_err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return
	}

	set_session_cookie(ctx, token)
	redirect_to(ctx, "/")
}

handle_logout_post :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	app := (^App)(user_data)
	_, _ = http.body_parser_collect(ctx)

	if token, ok := http.get_cookie(ctx, SESSION_COOKIE_NAME); ok && len(token) > 0 {
		sync.mutex_lock(&app.mutex)
		del_err := delete_session(app.db, token)
		sync.mutex_unlock(&app.mutex)
		if del_err != nil {
			log.errorf("failed to delete session: %v", del_err)
		}
	}

	clear_session_cookie(ctx)
	redirect_to(ctx, "/")
}

handle_profile_get :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	app := (^App)(user_data)
	user, ok := get_current_user(app, ctx)
	if !ok {
		redirect_to(ctx, "/login")
		return
	}

	sync.mutex_lock(&app.mutex)
	hearted_series, err := list_hearted_series(app.db, user.id, context.temp_allocator)
	sync.mutex_unlock(&app.mutex)

	if err != nil {
		log.errorf("failed to load hearted series for user %d: %v", user.id, err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return
	}

	respond_html_no_store(ctx, render_profile(user, hearted_series, "", false, "", false))
}

handle_profile_post :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	app := (^App)(user_data)
	user, ok := get_current_user(app, ctx)
	if !ok {
		redirect_to(ctx, "/login")
		return
	}

	body, body_ok := http.body_parser_collect(ctx)
	if !body_ok {
		ctx.res.status = .Bad_Request
		http.respond_plain(ctx, "Bad Request")
		return
	}

	form, form_ok := http.body_url_encoded(string(body))
	if !form_ok {
		ctx.res.status = .Bad_Request
		http.respond_plain(ctx, "Bad Request")
		return
	}

	new_email := normalize_email(form["email"], context.temp_allocator)
	new_username := strings.trim_space(form["username"])

	sync.mutex_lock(&app.mutex)
	upd_err := update_user_profile(app.db, user.id, new_email, new_username)
	updated_user, found, get_err := get_user_by_id(app.db, user.id, context.temp_allocator)
	hearted_series, hearts_err := list_hearted_series(app.db, user.id, context.temp_allocator)
	sync.mutex_unlock(&app.mutex)

	if get_err != nil || hearts_err != nil {
		log.errorf("profile reload failed: %v / %v", get_err, hearts_err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return
	}
	if !found {
		clear_session_cookie(ctx)
		redirect_to(ctx, "/login")
		return
	}

	if upd_err != nil {
		if failure, is_failure := upd_err.(Auth_Failure); is_failure {
			ctx.res.status = .Bad_Request
			respond_html_no_store(ctx, render_profile(updated_user, hearted_series, auth_failure_message(failure), true, "", false, new_username, new_email))
			return
		}
		log.errorf("profile update failed: %v", upd_err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return
	}

	respond_html_no_store(ctx, render_profile(updated_user, hearted_series, "Profile updated.", false, "", false))
}

handle_profile_password_post :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	app := (^App)(user_data)
	user, ok := get_current_user(app, ctx)
	if !ok {
		redirect_to(ctx, "/login")
		return
	}

	body, body_ok := http.body_parser_collect(ctx)
	if !body_ok {
		ctx.res.status = .Bad_Request
		http.respond_plain(ctx, "Bad Request")
		return
	}

	form, form_ok := http.body_url_encoded(string(body))
	if !form_ok {
		ctx.res.status = .Bad_Request
		http.respond_plain(ctx, "Bad Request")
		return
	}

	current_password := form["current_password"]
	new_password := form["new_password"]
	confirm_password := form["confirm_password"]

	sync.mutex_lock(&app.mutex)
	full_user, found, get_err := get_user_by_id(app.db, user.id, context.temp_allocator)
	hearted_series, hearts_err := list_hearted_series(app.db, user.id, context.temp_allocator)
	sync.mutex_unlock(&app.mutex)

	if get_err != nil || hearts_err != nil {
		log.errorf("password profile lookup failed: %v / %v", get_err, hearts_err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return
	}
	if !found {
		clear_session_cookie(ctx)
		redirect_to(ctx, "/login")
		return
	}

	if !verify_password(current_password, full_user.password_hash) {
		ctx.res.status = .Bad_Request
		respond_html_no_store(ctx, render_profile(full_user, hearted_series, "", false, "Current password is incorrect.", true))
		return
	}
	if !validate_password(new_password) {
		ctx.res.status = .Bad_Request
		respond_html_no_store(ctx, render_profile(full_user, hearted_series, "", false, auth_failure_message(.Invalid_Password), true))
		return
	}
	if new_password != confirm_password {
		ctx.res.status = .Bad_Request
		respond_html_no_store(ctx, render_profile(full_user, hearted_series, "", false, auth_failure_message(.Password_Mismatch), true))
		return
	}

	new_hash, hash_err := hash_password(new_password, context.temp_allocator)
	if hash_err != nil {
		log.errorf("password hashing failed: %v", hash_err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return
	}

	sync.mutex_lock(&app.mutex)
	upd_err := update_user_password(app.db, full_user.id, new_hash)
	sync.mutex_unlock(&app.mutex)

	if upd_err != nil {
		log.errorf("password update failed: %v", upd_err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return
	}

	respond_html_no_store(ctx, render_profile(full_user, hearted_series, "", false, "Password updated.", false))
}

handle_series_heart_post :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	id, ok := http.route_param_int(ctx, "id")
	if !ok || id <= 0 {
		ctx.res.status = .Bad_Request
		http.respond_plain(ctx, "Bad Request")
		return
	}

	app := (^App)(user_data)
	_, _ = http.body_parser_collect(ctx)

	user, has_user := get_current_user(app, ctx)
	if !has_user {
		if is_datastar_request(ctx) {
			sync.mutex_lock(&app.mutex)
			series, series_found, s_err := get_series(app.db, i64(id), context.temp_allocator)
			heart_count := i64(0)
			if s_err == nil && series_found && !series.is_private {
				_, heart_count, _ = get_series_heart_info(app.db, i64(id), 0)
			}
			sync.mutex_unlock(&app.mutex)

			if s_err == nil && series_found && series.is_private {
				ctx.res.status = .Unauthorized
				http.respond_plain(ctx, "Unauthorized")
				return
			}

			sb := strings.builder_make(context.temp_allocator)
			sse_patch_elements(&sb, render_heart_control(i64(id), false, heart_count, false))
			respond_sse(ctx, strings.to_string(sb))
			return
		}
		redirect_to(ctx, "/login")
		return
	}

	sync.mutex_lock(&app.mutex)
	hearted, heart_count, series_found, toggle_err := toggle_series_heart(app.db, user.id, i64(id))
	sync.mutex_unlock(&app.mutex)

	if toggle_err != nil {
		log.errorf("failed to toggle heart for series %d: %v", id, toggle_err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return
	}

	if !series_found {
		ctx.res.status = .Not_Found
		http.respond_plain(ctx, "Not Found")
		return
	}

	if is_datastar_request(ctx) {
		sb := strings.builder_make(context.temp_allocator)
		sse_patch_elements(&sb, render_heart_control(i64(id), hearted, heart_count, true))
		respond_sse(ctx, strings.to_string(sb))
		return
	}

	redirect_to(ctx, fmt.tprintf("/series/%d", id))
}

handle_history_get :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	app := (^App)(user_data)
	user, ok := get_current_user(app, ctx)
	if !ok {
		redirect_to(ctx, "/login")
		return
	}

	sync.mutex_lock(&app.mutex)
	items, err := list_reading_history(app.db, user.id, 100, context.temp_allocator)
	sync.mutex_unlock(&app.mutex)

	if err != nil {
		log.errorf("failed to load reading history for user %d: %v", user.id, err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return
	}

	respond_html_no_store(ctx, render_history(&user, items))
}

handle_progress_read_post :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	app := (^App)(user_data)
	body, body_ok := http.body_parser_collect(ctx)

	user, has_user := get_current_user(app, ctx)
	if !has_user {
		ctx.res.status = .Unauthorized
		http.respond_plain(ctx, "Unauthorized")
		return
	}

	if !body_ok {
		ctx.res.status = .Bad_Request
		http.respond_plain(ctx, "Bad Request")
		return
	}

	form, form_ok := http.body_url_encoded(string(body))
	if !form_ok {
		ctx.res.status = .Bad_Request
		http.respond_plain(ctx, "Bad Request")
		return
	}

	volume_id, vol_ok := strconv.parse_i64_of_base(strings.trim_space(form["volume_id"]), 10)
	chapter, ch_ok := strconv.parse_i64_of_base(strings.trim_space(form["chapter"]), 10)
	paragraph_id := strings.trim_space(form["paragraph_id"])
	completed_str := strings.trim_space(form["completed"])
	completed := completed_str == "1" || strings.equal_fold(completed_str, "true")

	if !vol_ok || !ch_ok || volume_id <= 0 || chapter <= 0 || !is_valid_paragraph_id(paragraph_id) {
		ctx.res.status = .Bad_Request
		http.respond_plain(ctx, "Bad Request")
		return
	}

	sync.mutex_lock(&app.mutex)
	_, found, v_err := get_volume_detail(app.db, volume_id, context.temp_allocator)
	save_err: Progress_Error = nil
	if v_err == nil && found {
		save_err = save_chapter_progress(app.db, user.id, volume_id, chapter, "", paragraph_id, completed)
	}
	sync.mutex_unlock(&app.mutex)

	if v_err != nil || save_err != nil {
		log.errorf("failed to save progress: %v / %v", v_err, save_err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return
	}

	if !found {
		ctx.res.status = .Not_Found
		http.respond_plain(ctx, "Not Found")
		return
	}

	ctx.res.status = .No_Content
	http.respond(ctx)
}

load_and_toggle_chapter :: proc(
	app: ^App,
	ctx: ^http.Ctx,
) -> (
	user: User,
	vol: Volume_Detail,
	chapters: []Chapter_Entry,
	chapter_num: int,
	progress: Chapter_Progress,
	ok: bool,
) {
	volume_id, vol_ok := http.route_param_int(ctx, "volume_id")
	chapter, ch_ok := http.route_param_int(ctx, "chapter")
	if !vol_ok || !ch_ok || volume_id <= 0 || chapter <= 0 {
		ctx.res.status = .Bad_Request
		http.respond_plain(ctx, "Bad Request")
		return {}, {}, nil, 0, {}, false
	}

	_, _ = http.body_parser_collect(ctx)

	u, has_user := get_current_user(app, ctx)
	if !has_user {
		if is_datastar_request(ctx) {
			ctx.res.status = .Unauthorized
			http.respond_plain(ctx, "Unauthorized")
		} else {
			redirect_to(ctx, "/login")
		}
		return {}, {}, nil, 0, {}, false
	}

	sync.mutex_lock(&app.mutex)
	v, found, v_err := get_volume_detail(app.db, i64(volume_id), context.temp_allocator)
	sync.mutex_unlock(&app.mutex)

	if v_err != nil {
		log.errorf("failed to load volume %d: %v", volume_id, v_err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return {}, {}, nil, 0, {}, false
	}
	if !found {
		ctx.res.status = .Not_Found
		http.respond_plain(ctx, "Not Found")
		return {}, {}, nil, 0, {}, false
	}

	book, open_err := epub.open(v.epub_path)
	if open_err != nil {
		log.errorf("failed to open epub %s: %v", v.epub_path, open_err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return {}, {}, nil, 0, {}, false
	}
	defer epub.close(&book)

	ch_list := flatten_book_chapters(&book, context.temp_allocator)
	if chapter > len(ch_list) {
		ctx.res.status = .Not_Found
		http.respond_plain(ctx, "Not Found")
		return {}, {}, nil, 0, {}, false
	}

	sync.mutex_lock(&app.mutex)
	prog, tog_err := toggle_chapter_completed(app.db, u.id, v.id, i64(chapter), ch_list[chapter - 1].label, context.temp_allocator)
	sync.mutex_unlock(&app.mutex)

	if tog_err != nil {
		log.errorf("failed to toggle chapter progress: %v", tog_err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return {}, {}, nil, 0, {}, false
	}

	return u, v, ch_list, chapter, prog, true
}

handle_progress_toggle_post :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	app := (^App)(user_data)
	user, vol, chapters, chapter, prog, ok := load_and_toggle_chapter(app, ctx)
	if !ok {
		return
	}

	if is_datastar_request(ctx) {
		sync.mutex_lock(&app.mutex)
		series_progress, list_err := list_series_progress(app.db, user.id, vol.series_id, context.temp_allocator)
		sync.mutex_unlock(&app.mutex)

		completed_count := 0
		if list_err == nil {
			for item in series_progress {
				if item.volume_id == vol.id && item.completed && item.chapter >= 1 && int(item.chapter) <= len(chapters) {
					completed_count += 1
				}
			}
		} else if prog.completed {
			completed_count = 1
		}

		ch_entry := chapters[chapter - 1]
		sb := strings.builder_make(context.temp_allocator)
		sse_patch_elements(&sb, render_toc_row(vol.id, chapter, ch_entry.label, ch_entry.fragment, prog, true, true))
		sse_patch_elements(&sb, render_volume_progress_badge(vol.id, completed_count, len(chapters), true))
		respond_sse(ctx, strings.to_string(sb))
		return
	}

	redirect_to(ctx, fmt.tprintf("/series/%d", vol.series_id))
}

handle_read_toggle_post :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	app := (^App)(user_data)
	_, vol, _, chapter, prog, ok := load_and_toggle_chapter(app, ctx)
	if !ok {
		return
	}

	if is_datastar_request(ctx) {
		sb := strings.builder_make(context.temp_allocator)
		sse_patch_elements(&sb, render_reader_complete_control(vol.id, chapter, prog.completed, true))
		respond_sse(ctx, strings.to_string(sb))
		return
	}

	redirect_to(ctx, fmt.tprintf("/read/%d/%d", vol.id, chapter))
}

handle_history_toggle_post :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	app := (^App)(user_data)
	_, vol, chapters, chapter, prog, ok := load_and_toggle_chapter(app, ctx)
	if !ok {
		return
	}

	if is_datastar_request(ctx) {
		ch_label := prog.chapter_label if len(prog.chapter_label) > 0 else chapters[chapter - 1].label
		updated := prog.updated_at if prog.updated_at > 0 else time.to_unix_seconds(time.now())
		entry := History_Entry{
			series_id     = vol.series_id,
			series_name   = vol.series_name,
			volume_id     = vol.id,
			volume_name   = vol.name,
			volume_cover  = vol.cover_path,
			chapter       = i64(chapter),
			chapter_label = ch_label,
			paragraph_id  = prog.paragraph_id,
			completed     = prog.completed,
			updated_at    = updated,
		}
		sb := strings.builder_make(context.temp_allocator)
		sse_patch_elements(&sb, render_history_row(entry))
		respond_sse(ctx, strings.to_string(sb))
		return
	}

	redirect_to(ctx, "/history")
}

handle_admin_get :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	app := (^App)(user_data)
	user, ok := get_current_user(app, ctx)
	if !ok {
		redirect_to(ctx, "/login")
		return
	}
	if !user.is_admin {
		ctx.res.status = .Forbidden
		http.respond_plain(ctx, "Forbidden")
		return
	}

	sync.mutex_lock(&app.mutex)
	stats, stats_err := get_admin_stats(app.db)
	series_list, series_err := list_series(app.db, context.temp_allocator)
	allow_registration, reg_err := get_registration_enabled(app.db)
	users, users_err := list_users(app.db, context.temp_allocator)
	sync.mutex_unlock(&app.mutex)

	if stats_err != nil || series_err != nil || reg_err != nil || users_err != nil {
		log.errorf("failed to load admin page data: %v / %v / %v / %v", stats_err, series_err, reg_err, users_err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return
	}

	respond_html_no_store(ctx, render_admin(&user, stats, "", false, series_list, allow_registration, "", false, "", "", false, users))
}

handle_admin_scan_post :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	app := (^App)(user_data)
	_, _ = http.body_parser_collect(ctx)

	user, ok := get_current_user(app, ctx)
	if !ok {
		if is_datastar_request(ctx) {
			ctx.res.status = .Unauthorized
			http.respond_plain(ctx, "Unauthorized")
			return
		}
		redirect_to(ctx, "/login")
		return
	}
	if !user.is_admin {
		ctx.res.status = .Forbidden
		http.respond_plain(ctx, "Forbidden")
		return
	}

	sync.mutex_lock(&app.mutex)
	added, scan_err := scan_library(app.db, app.library_dir, app.covers_dir)
	stats, stats_err := get_admin_stats(app.db)
	series_list, series_err := list_series(app.db, context.temp_allocator)
	allow_registration, reg_err := get_registration_enabled(app.db)
	users, users_err := list_users(app.db, context.temp_allocator)
	sync.mutex_unlock(&app.mutex)

	if stats_err != nil {
		log.errorf("failed to load admin stats after scan: %v", stats_err)
	}
	if series_err != nil {
		log.errorf("failed to load series list after scan: %v", series_err)
	}
	if reg_err != nil {
		log.errorf("failed to load registration setting after scan: %v", reg_err)
	}
	if users_err != nil {
		log.errorf("failed to load users after scan: %v", users_err)
	}

	msg := ""
	is_err := false
	if scan_err != nil {
		log.errorf("admin scan failed: %v", scan_err)
		msg = fmt.tprintf("Library scan failed: %v", scan_err)
		is_err = true
	} else {
		msg = fmt.tprintf("Library scan complete: %d volume(s) added.", added)
	}

	if is_datastar_request(ctx) {
		sb := strings.builder_make(context.temp_allocator)
		sse_patch_elements(&sb, render_admin_scan_panel(stats, msg, is_err))
		if series_err == nil {
			sse_patch_elements(&sb, render_admin_novels_panel(series_list))
		}
		respond_sse(ctx, strings.to_string(sb))
		return
	}

	respond_html_no_store(ctx, render_admin(&user, stats, msg, is_err, series_list, allow_registration, "", false, "", "", false, users))
}

handle_admin_registration_post :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	state_raw := http.route_param(ctx, "state")
	enabled, state_ok := parse_registration_param(state_raw)
	if !state_ok {
		ctx.res.status = .Bad_Request
		http.respond_plain(ctx, "Bad Request")
		return
	}

	app := (^App)(user_data)
	_, _ = http.body_parser_collect(ctx)

	user, has_user := get_current_user(app, ctx)
	if !has_user {
		if is_datastar_request(ctx) {
			ctx.res.status = .Unauthorized
			http.respond_plain(ctx, "Unauthorized")
		} else {
			redirect_to(ctx, "/login")
		}
		return
	}
	if !user.is_admin {
		ctx.res.status = .Forbidden
		http.respond_plain(ctx, "Forbidden")
		return
	}

	sync.mutex_lock(&app.mutex)
	set_err := set_registration_enabled(app.db, enabled)
	sync.mutex_unlock(&app.mutex)

	if set_err != nil {
		log.errorf("failed to update registration setting: %v", set_err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return
	}

	if is_datastar_request(ctx) {
		sb := strings.builder_make(context.temp_allocator)
		sse_patch_elements(&sb, render_admin_registration_panel(enabled))
		respond_sse(ctx, strings.to_string(sb))
		return
	}

	redirect_to(ctx, "/admin")
}

handle_admin_users_post :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	app := (^App)(user_data)
	body, body_ok := http.body_parser_collect(ctx)

	user, has_user := get_current_user(app, ctx)
	if !has_user {
		redirect_to(ctx, "/login")
		return
	}
	if !user.is_admin {
		ctx.res.status = .Forbidden
		http.respond_plain(ctx, "Forbidden")
		return
	}

	if !body_ok {
		ctx.res.status = .Bad_Request
		http.respond_plain(ctx, "Bad Request")
		return
	}

	form, form_ok := http.body_url_encoded(string(body))
	if !form_ok {
		ctx.res.status = .Bad_Request
		http.respond_plain(ctx, "Bad Request")
		return
	}

	email := normalize_email(form["email"], context.temp_allocator)
	username := strings.trim_space(form["username"])
	password := form["password"]
	is_admin_raw := strings.trim_space(form["is_admin"])
	make_admin := is_admin_raw == "1" || strings.equal_fold(is_admin_raw, "on") || strings.equal_fold(is_admin_raw, "true")

	validation_err := ""
	if !validate_email(email) {
		validation_err = auth_failure_message(.Invalid_Email)
	} else if !validate_username(username) {
		validation_err = auth_failure_message(.Invalid_Username)
	} else if !validate_password(password) {
		validation_err = auth_failure_message(.Invalid_Password)
	}

	if len(validation_err) > 0 {
		sync.mutex_lock(&app.mutex)
		stats, stats_err := get_admin_stats(app.db)
		series_list, series_err := list_series(app.db, context.temp_allocator)
		allow_registration, reg_err := get_registration_enabled(app.db)
		users, users_err := list_users(app.db, context.temp_allocator)
		sync.mutex_unlock(&app.mutex)

		if stats_err != nil || series_err != nil || reg_err != nil || users_err != nil {
			log.errorf("failed to load admin page data: %v / %v / %v / %v", stats_err, series_err, reg_err, users_err)
			ctx.res.status = .Internal_Server_Error
			http.respond_plain(ctx, "Internal Server Error")
			return
		}

		ctx.res.status = .Bad_Request
		respond_html_no_store(ctx, render_admin(&user, stats, "", false, series_list, allow_registration, validation_err, true, email, username, make_admin, users))
		return
	}

	pw_hash, hash_err := hash_password(password, context.temp_allocator)
	if hash_err != nil {
		log.errorf("password hashing failed: %v", hash_err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return
	}

	sync.mutex_lock(&app.mutex)
	created_user, create_err := create_user(app.db, email, username, pw_hash, context.temp_allocator, make_admin)
	stats, stats_err := get_admin_stats(app.db)
	series_list, series_err := list_series(app.db, context.temp_allocator)
	allow_registration, reg_err := get_registration_enabled(app.db)
	users, users_err := list_users(app.db, context.temp_allocator)
	sync.mutex_unlock(&app.mutex)

	if stats_err != nil || series_err != nil || reg_err != nil || users_err != nil {
		log.errorf("failed to reload admin page data: %v / %v / %v / %v", stats_err, series_err, reg_err, users_err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return
	}

	if create_err != nil {
		if failure, is_failure := create_err.(Auth_Failure); is_failure {
			ctx.res.status = .Bad_Request
			respond_html_no_store(ctx, render_admin(&user, stats, "", false, series_list, allow_registration, auth_failure_message(failure), true, email, username, make_admin, users))
			return
		}
		log.errorf("admin create user failed: %v", create_err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return
	}

	msg := fmt.tprintf("Account @%s created.", created_user.username)
	respond_html_no_store(ctx, render_admin(&user, stats, "", false, series_list, allow_registration, msg, false, "", "", false, users))
}

handle_admin_user_delete_post :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	target_id, id_ok := http.route_param_int(ctx, "id")
	if !id_ok || target_id <= 0 {
		ctx.res.status = .Bad_Request
		http.respond_plain(ctx, "Bad Request")
		return
	}

	app := (^App)(user_data)
	_, _ = http.body_parser_collect(ctx)

	user, has_user := get_current_user(app, ctx)
	if !has_user {
		if is_datastar_request(ctx) {
			ctx.res.status = .Unauthorized
			http.respond_plain(ctx, "Unauthorized")
		} else {
			redirect_to(ctx, "/login")
		}
		return
	}
	if !user.is_admin {
		ctx.res.status = .Forbidden
		http.respond_plain(ctx, "Forbidden")
		return
	}

	sync.mutex_lock(&app.mutex)
	_, del_err := delete_user(app.db, i64(target_id), user.id)
	stats, stats_err := get_admin_stats(app.db)
	series_list, series_err := list_series(app.db, context.temp_allocator)
	allow_registration, reg_err := get_registration_enabled(app.db)
	users, users_err := list_users(app.db, context.temp_allocator)
	sync.mutex_unlock(&app.mutex)

	if stats_err != nil || series_err != nil || reg_err != nil || users_err != nil {
		log.errorf("failed to reload admin page data after delete: %v / %v / %v / %v", stats_err, series_err, reg_err, users_err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return
	}

	msg := "Account deleted."
	is_err := false
	if del_err != nil {
		if failure, is_failure := del_err.(Auth_Failure); is_failure {
			msg = auth_failure_message(failure)
			is_err = true
		} else {
			log.errorf("admin delete user %d failed: %v", target_id, del_err)
			ctx.res.status = .Internal_Server_Error
			http.respond_plain(ctx, "Internal Server Error")
			return
		}
	}

	if is_datastar_request(ctx) {
		sb := strings.builder_make(context.temp_allocator)
		sse_patch_elements(&sb, render_admin_scan_panel(stats, "", false))
		sse_patch_elements(&sb, render_admin_users_panel(users, user.id, msg, is_err))
		respond_sse(ctx, strings.to_string(sb))
		return
	}

	if is_err {
		ctx.res.status = .Bad_Request
	}
	respond_html_no_store(ctx, render_admin(&user, stats, "", false, series_list, allow_registration, "", false, "", "", false, users, msg, is_err))
}

handle_visibility_update :: proc(app: ^App, ctx: ^http.Ctx) -> (series: Series, ok: bool) {
	id, id_ok := http.route_param_int(ctx, "id")
	vis_raw := http.route_param(ctx, "visibility")
	is_private, vis_ok := parse_visibility_param(vis_raw)
	if !id_ok || id <= 0 || !vis_ok {
		ctx.res.status = .Bad_Request
		http.respond_plain(ctx, "Bad Request")
		return {}, false
	}

	_, _ = http.body_parser_collect(ctx)

	user, has_user := get_current_user(app, ctx)
	if !has_user {
		if is_datastar_request(ctx) {
			ctx.res.status = .Unauthorized
			http.respond_plain(ctx, "Unauthorized")
		} else {
			redirect_to(ctx, "/login")
		}
		return {}, false
	}
	if !user.is_admin {
		ctx.res.status = .Forbidden
		http.respond_plain(ctx, "Forbidden")
		return {}, false
	}

	sync.mutex_lock(&app.mutex)
	found, set_err := set_series_visibility(app.db, i64(id), is_private)
	updated: Series
	get_found := false
	get_err: Scan_Error = nil
	if set_err == nil && found {
		updated, get_found, get_err = get_series(app.db, i64(id), context.temp_allocator)
	}
	sync.mutex_unlock(&app.mutex)

	if set_err != nil || get_err != nil {
		log.errorf("failed to update series %d visibility: %v / %v", id, set_err, get_err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return {}, false
	}
	if !found || !get_found {
		ctx.res.status = .Not_Found
		http.respond_plain(ctx, "Not Found")
		return {}, false
	}

	return updated, true
}

handle_admin_series_visibility_post :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	app := (^App)(user_data)
	series, ok := handle_visibility_update(app, ctx)
	if !ok {
		return
	}

	if is_datastar_request(ctx) {
		sb := strings.builder_make(context.temp_allocator)
		sse_patch_elements(&sb, render_admin_series_row(series))
		respond_sse(ctx, strings.to_string(sb))
		return
	}

	redirect_to(ctx, "/admin")
}

handle_series_visibility_post :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	app := (^App)(user_data)
	series, ok := handle_visibility_update(app, ctx)
	if !ok {
		return
	}

	if is_datastar_request(ctx) {
		sb := strings.builder_make(context.temp_allocator)
		sse_patch_elements(&sb, render_series_visibility_control(series.id, series.is_private, true))
		respond_sse(ctx, strings.to_string(sb))
		return
	}

	redirect_to(ctx, fmt.tprintf("/series/%d", series.id))
}

handle_epub_asset :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	volume_id, vol_ok := http.route_param_int(ctx, "volume_id")
	if !vol_ok || volume_id <= 0 {
		ctx.res.status = .Bad_Request
		http.respond_plain(ctx, "Bad Request")
		return
	}

	raw_suffix := http.route_suffix(ctx)
	asset_path := epub.normalize_archive_path(strings.trim_left(raw_suffix, "/"), context.temp_allocator)
	if len(asset_path) == 0 {
		ctx.res.status = .Not_Found
		http.respond_plain(ctx, "Not Found")
		return
	}

	app := (^App)(user_data)
	user, has_user := get_current_user(app, ctx)

	sync.mutex_lock(&app.mutex)
	vol, found, err := get_volume_detail(app.db, i64(volume_id), context.temp_allocator)
	allow_registration, reg_err := get_registration_enabled(app.db)
	sync.mutex_unlock(&app.mutex)

	if err != nil || reg_err != nil {
		log.errorf("failed to load volume %d: %v / %v", volume_id, err, reg_err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return
	}

	if !found {
		ctx.res.status = .Not_Found
		http.respond_plain(ctx, "Not Found")
		return
	}

	if !has_user && vol.is_private {
		ctx.res.status = .Unauthorized
		http.respond_plain(ctx, "Unauthorized")
		return
	}

	book, open_err := epub.open(vol.epub_path)
	if open_err != nil {
		log.errorf("failed to open epub %s: %v", vol.epub_path, open_err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return
	}
	defer epub.close(&book)

	data, read_err := epub.read_resource(&book, asset_path, context.temp_allocator)
	if read_err != nil {
		if e, is_epub := read_err.(epub.Epub_Error); is_epub && e == .Resource_Not_Found {
			ctx.res.status = .Not_Found
			http.respond_plain(ctx, "Not Found")
			return
		}
		log.errorf("failed to read asset %s from %s: %v", asset_path, vol.epub_path, read_err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return
	}

	if item, ok := epub.find_manifest_by_path(&book, asset_path); ok && len(item.media_type) > 0 {
		media_type := strings.clone(item.media_type, context.temp_allocator)
		_ = http.headers_set(&ctx.res.headers, "Content-Type", media_type)
	}

	http.respond_file_content(ctx, asset_path, data)
}

sse_patch_elements :: proc(sb: ^strings.Builder, html: string) {
	strings.write_string(sb, "event: datastar-patch-elements\n")
	it := html
	for line in strings.split_lines_iterator(&it) {
		strings.write_string(sb, "data: elements ")
		strings.write_string(sb, line)
		strings.write_string(sb, "\n")
	}
	strings.write_byte(sb, '\n')
}

sse_patch_signals :: proc(sb: ^strings.Builder, json_payload: string) {
	strings.write_string(sb, "event: datastar-patch-signals\n")
	strings.write_string(sb, "data: signals ")
	strings.write_string(sb, json_payload)
	strings.write_string(sb, "\n\n")
}

init_file_logger :: proc(exe_dir: string) -> (logger: log.Logger, is_file: bool) {
	log_path := log_file_path(exe_dir, context.temp_allocator)
	f, err := os.open(log_path, os.O_WRONLY | os.O_CREATE | os.O_APPEND)
	if err == nil {
		return log.create_file_logger(f, opt = {.Level, .Date, .Time}), true
	}
	return log.create_console_logger(opt = {.Level, .Date, .Time}), false
}

destroy_app_logger :: proc(logger: log.Logger, is_file: bool) {
	if is_file {
		log.destroy_file_logger(logger)
	} else {
		log.destroy_console_logger(logger)
	}
}

run_scan_mode :: proc() {
	startup_arena: mem.Dynamic_Arena
	mem.dynamic_arena_init(&startup_arena)
	defer mem.dynamic_arena_destroy(&startup_arena)
	startup_alloc := mem.dynamic_arena_allocator(&startup_arena)

	exe_dir, has_dir := get_exe_dir(startup_alloc)
	if has_dir {
		_ = os.change_directory(exe_dir)
	} else {
		exe_dir = strings.clone(".", startup_alloc)
	}

	logger, is_file := init_file_logger(exe_dir)
	context.logger = logger
	defer destroy_app_logger(logger, is_file)

	log.infof("Novella %s", NOVELLA_VERSION)

	cfg_path := config_file_path(exe_dir, context.temp_allocator)
	cfg, _ := load_config(cfg_path, startup_alloc)

	lib_dir := resolve_path_from_base(exe_dir, cfg.library_dir, startup_alloc)
	_ = ensure_dir_all(lib_dir)

	db, db_err := sqlite3.open("novella.db")
	if db_err != nil {
		log.errorf("db error: %v", db_err)
		ipc_write_line(fmt.tprintf("SCAN_ERR db error: %v", db_err))
		os.exit(1)
	}
	defer sqlite3.close(db)

	added, scan_err := scan_library(db, lib_dir, "static/covers")
	if scan_err != nil {
		log.errorf("scan error: %v", scan_err)
		ipc_write_line(fmt.tprintf("SCAN_ERR %v", scan_err))
		os.exit(1)
	}

	log.infof("standalone scan complete: %d volume(s) added", added)
	ipc_write_line(fmt.tprintf("SCAN_OK %d", added))
}

run_server_mode :: proc() {
	startup_arena: mem.Dynamic_Arena
	mem.dynamic_arena_init(&startup_arena)
	defer mem.dynamic_arena_destroy(&startup_arena)
	startup_alloc := mem.dynamic_arena_allocator(&startup_arena)

	exe_dir, has_dir := get_exe_dir(startup_alloc)
	if has_dir {
		_ = os.change_directory(exe_dir)
	} else {
		exe_dir = strings.clone(".", startup_alloc)
	}

	logger, is_file := init_file_logger(exe_dir)
	context.logger = logger
	defer destroy_app_logger(logger, is_file)

	log.infof("Novella %s", NOVELLA_VERSION)

	cfg_path := config_file_path(exe_dir, context.temp_allocator)
	cfg, _ := load_config(cfg_path, startup_alloc)

	lib_dir := resolve_path_from_base(exe_dir, cfg.library_dir, startup_alloc)
	_ = ensure_dir_all(lib_dir)

	out_lock: sync.Mutex

	db, db_err := sqlite3.open("novella.db")
	if db_err != nil {
		log.errorf("db error: %v", db_err)
		ipc_write_line(fmt.tprintf("ERR Failed to open database: %v", db_err), &out_lock)
		os.exit(1)
	}
	defer sqlite3.close(db)

	added, scan_err := scan_library(db, lib_dir, "static/covers")
	if scan_err != nil {
		log.errorf("scan error: %v", scan_err)
		ipc_write_line(fmt.tprintf("ERR Library scan failed: %v", scan_err), &out_lock)
		os.exit(1)
	}
	log.infof("library scan complete: %d volume(s) added", added)

	staging_dir := staging_root_dir(lib_dir, startup_alloc)
	cleanup_stale_uploads(staging_dir)

	app := App{
		db          = db,
		library_dir = lib_dir,
		covers_dir  = "static/covers",
		staging_dir = staging_dir,
	}

	r := http.router_make()
	defer http.router_destroy(r)

	http.route_get(&r, "/", http.handler(&app, handle_index))
	http.route_get(&r, "/series/:id", http.handler(&app, handle_series))
	http.route_post(&r, "/series/:id/heart", http.body_parser, http.handler(&app, handle_series_heart_post))
	http.route_post(&r, "/series/:id/visibility/:visibility", http.body_parser, http.handler(&app, handle_series_visibility_post))
	http.route_get(&r, "/read/:volume_id/:chapter", http.handler(&app, handle_read))
	http.route_post(&r, "/read/:volume_id/:chapter/toggle", http.body_parser, http.handler(&app, handle_read_toggle_post))
	http.route_get(&r, "/history", http.handler(&app, handle_history_get))
	http.route_post(&r, "/history/:volume_id/:chapter/toggle", http.body_parser, http.handler(&app, handle_history_toggle_post))
	http.route_post(&r, "/progress/read", http.body_parser, http.handler(&app, handle_progress_read_post))
	http.route_post(&r, "/progress/:volume_id/:chapter/toggle", http.body_parser, http.handler(&app, handle_progress_toggle_post))
	http.route_get(&r, "/epub/:volume_id/*", http.handler(&app, handle_epub_asset))
	http.route_get(&r, "/login", http.handler(&app, handle_login_get))
	http.route_post(&r, "/login", http.body_parser, http.handler(&app, handle_login_post))
	http.route_get(&r, "/signup", http.handler(&app, handle_signup_get))
	http.route_post(&r, "/signup", http.body_parser, http.handler(&app, handle_signup_post))
	http.route_post(&r, "/logout", http.body_parser, http.handler(&app, handle_logout_post))
	http.route_get(&r, "/profile", http.handler(&app, handle_profile_get))
	http.route_post(&r, "/profile", http.body_parser, http.handler(&app, handle_profile_post))
	http.route_post(&r, "/profile/password", http.body_parser, http.handler(&app, handle_profile_password_post))
	http.route_get(&r, "/admin", http.handler(&app, handle_admin_get))
	http.route_post(&r, "/admin/scan", http.body_parser, http.handler(&app, handle_admin_scan_post))
	http.route_post(&r, "/admin/settings/registration/:state", http.body_parser, http.handler(&app, handle_admin_registration_post))
	http.route_post(&r, "/admin/users", http.body_parser, http.handler(&app, handle_admin_users_post))
	http.route_post(&r, "/admin/users/:id/delete", http.body_parser, http.handler(&app, handle_admin_user_delete_post))
	http.route_post(&r, "/admin/series/:id/visibility/:visibility", http.body_parser, http.handler(&app, handle_admin_series_visibility_post))
	http.route_get(&r, "/admin/cover-preview", http.handler(&app, handle_admin_cover_preview_get))
	http.route_get(&r, "/admin/volumes/:vol_id/images", http.handler(&app, handle_admin_volume_images_get))
	http.route_get(&r, "/admin/volumes/:vol_id/image", http.handler(&app, handle_admin_volume_image_get))
	http.route_post(&r, "/admin/uploads", http.body_parser, http.handler(&app, handle_admin_upload_create_post))
	http.route_post(&r, "/admin/uploads/:id/file", http.handler(&app, handle_admin_upload_file_post))
	http.route_post(&r, "/admin/uploads/:id/cover", http.handler(&app, handle_admin_upload_cover_post))
	http.route_get(&r, "/admin/uploads/:id/cover/:filename", http.handler(&app, handle_admin_upload_cover_get))
	http.route_get(&r, "/admin/uploads/:id/volumes/:vol_id/images", http.handler(&app, handle_admin_upload_volume_images_get))
	http.route_get(&r, "/admin/uploads/:id/volumes/:vol_id/image", http.handler(&app, handle_admin_upload_volume_image_get))
	http.route_post(&r, "/admin/uploads/:id/volumes/:vol_id/delete", http.body_parser, http.handler(&app, handle_admin_upload_volume_delete_post))
	http.route_get(&r, "/admin/uploads/:id", http.handler(&app, handle_admin_upload_review_get))
	http.route_post(&r, "/admin/uploads/:id/publish", http.body_parser, http.handler(&app, handle_admin_upload_publish_post))
	http.route_post(&r, "/admin/uploads/:id/cancel", http.body_parser, http.handler(&app, handle_admin_upload_cancel_post))
	http.route_get(&r, "/admin/series/:id/edit", http.handler(&app, handle_admin_series_edit_get))
	http.route_post(&r, "/admin/series/:id/edit", http.body_parser, http.handler(&app, handle_admin_series_edit_post))
	http.route_post(&r, "/admin/series/:id/delete", http.body_parser, http.handler(&app, handle_admin_series_delete_post))
	http.route_get(&r, "/favicon.ico", proc(ctx: ^http.Ctx) {
		_ = http.set_header(ctx, .Cache_Control, "no-cache")
		http.respond_file_content(ctx, "icon.ico", STATIC_ICON_ICO)
	})
	http.route_get(&r, "/static/*", proc(ctx: ^http.Ctx) {
		_ = http.set_header(ctx, .Cache_Control, "no-cache")
		suffix := http.route_suffix(ctx)
		if name, data, ok := lookup_embedded_static_asset(suffix); ok {
			http.respond_file_content(ctx, name, data)
			return
		}
		if cover_path, is_cover := extract_cover_route_path(suffix); is_cover {
			http.respond_dir(ctx, "static/covers", cover_path)
			return
		}
		ctx.res.status = .Not_Found
		http.respond_plain(ctx, "Not Found")
	})

	s := http.server_make({
		address  = bind_address_to_ip4(cfg.bind_address),
		handlers = {http.logged, http.router(&r)},
		port     = cfg.port,
	})

	listen_err := http.listen(&s)
	if listen_err != nil {
		log.errorf("failed to listen on %s:%d: %v", cfg.bind_address, cfg.port, listen_err)
		ipc_write_line(fmt.tprintf("ERR Failed to listen on %s:%d (%v)", cfg.bind_address, cfg.port, listen_err), &out_lock)
		os.exit(1)
	}
	defer http.server_destroy(&s)

	terminal.set_termination_handler(proc "contextless" (server: rawptr) -> bool {
		return http.shutdown_async((^http.Server)(server))
	}, rawptr(&s))
	defer terminal.set_termination_handler(nil, nil)

	log.infof("listening on http://%s:%d", cfg.bind_address, cfg.port)

	ctl := Server_Control_Ctx{
		server   = &s,
		app      = &app,
		logger   = context.logger,
		out_lock = &out_lock,
	}
	start_server_control_thread(&ctl)

	ipc_write_line(fmt.tprintf("Novella %s", NOVELLA_VERSION), &out_lock)
	ipc_write_line("READY", &out_lock)

	serve_err := http.serve(&s)
	if serve_err != nil {
		log.errorf("server error: %v", serve_err)
		ipc_write_line(fmt.tprintf("ERR Server error: %v", serve_err), &out_lock)
		os.exit(1)
	}

	log.info("server stopped cleanly")
}

run_version_mode :: proc() {
	ipc_write_line(fmt.tprintf("Novella %s", NOVELLA_VERSION))
}

main :: proc() {
	portable := false
	force_install := false
	uninstall := false
	quiet := false
	for arg in os.args[1:] {
		if arg == "--version" || arg == "-v" || arg == "version" {
			run_version_mode()
			return
		}
		if arg == "--server" {
			run_server_mode()
			return
		}
		if arg == "--scan" {
			run_scan_mode()
			return
		}
		if arg == "--portable" {
			portable = true
		} else if arg == "--install" {
			force_install = true
		} else if arg == "--uninstall" {
			uninstall = true
		} else if arg == "--quiet" {
			quiet = true
		}
	}
	if uninstall {
		run_uninstaller(quiet)
		return
	}
	if !portable && should_run_installer(force_install) {
		action := run_installer()
		if action != .Run_Portable {
			return
		}
	}
	run_tray_app()
}
