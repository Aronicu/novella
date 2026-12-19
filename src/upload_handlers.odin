package main

import "core:encoding/json"
import "core:fmt"
import "core:log"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "core:time"
import http "core:http/server"

@(rodata)
UPLOAD_FILE_LIMITS := http.Limits{
	max_size = 2 * mem.Gigabyte,
	min      = 30 * time.Second,
	max      = 0,
	min_rate = 1024,
	rate_add = time.Second,
}

@(rodata)
UPLOAD_COVER_LIMITS := http.Limits{
	max_size = 20 * mem.Megabyte,
	min      = 20 * time.Second,
	max      = 0,
	min_rate = 1024,
	rate_add = time.Second,
}

UPLOAD_REVIEW_TEMPLATE :: #load("../views/admin_upload_review.html", string)
SERIES_EDIT_TEMPLATE :: #load("../views/admin_series_edit.html", string)

Stream_Upload_State :: struct {
	app:           ^App,
	upload_id:     string,
	orig_name:     string,
	content_type:  string,
	cover_target:  string,
	temp_path:     string,
	file:          ^os.File,
	bytes_written: i64,
	write_failed:  bool,
	is_cover:      bool,
	consumed:      bool,
}

require_admin_json :: proc(app: ^App, ctx: ^http.Ctx) -> (user: User, ok: bool) {
	u, has_user := get_current_user(app, ctx)
	if !has_user {
		ctx.res.status = .Unauthorized
		_ = http.respond_json(ctx, struct {
			ok:    bool   `json:"ok"`,
			error: string `json:"error"`,
		}{ok = false, error = "Unauthorized"})
		return {}, false
	}
	if !u.is_admin {
		ctx.res.status = .Forbidden
		_ = http.respond_json(ctx, struct {
			ok:    bool   `json:"ok"`,
			error: string `json:"error"`,
		}{ok = false, error = "Forbidden"})
		return {}, false
	}
	return u, true
}

require_admin_page :: proc(app: ^App, ctx: ^http.Ctx) -> (user: User, ok: bool) {
	u, has_user := get_current_user(app, ctx)
	if !has_user {
		redirect_to(ctx, "/login")
		return {}, false
	}
	if !u.is_admin {
		ctx.res.status = .Forbidden
		http.respond_plain(ctx, "Forbidden")
		return {}, false
	}
	return u, true
}

stream_upload_cleanup :: proc(ctx: ^http.Ctx, state: ^Stream_Upload_State) {
	if state == nil {
		return
	}
	if state.file != nil {
		_ = os.close(state.file)
		state.file = nil
	}
	if !state.consumed && len(state.temp_path) > 0 {
		_ = os.remove(state.temp_path)
	}
}

handle_admin_upload_create_post :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	app := (^App)(user_data)
	_, _ = http.body_parser_collect(ctx)

	if _, ok := require_admin_json(app, ctx); !ok {
		return
	}

	series_id := i64(0)
	if raw_sid, ok_sid, set_sid := http.query_get_int(ctx, "series_id", 10); set_sid {
		if !ok_sid || raw_sid <= 0 {
			ctx.res.status = .Bad_Request
			_ = http.respond_json(ctx, struct {
				ok:    bool   `json:"ok"`,
				error: string `json:"error"`,
			}{ok = false, error = "Invalid series_id."})
			return
		}
		series_id = i64(raw_sid)
	}

	if series_id > 0 {
		sync.mutex_lock(&app.mutex)
		_, found, g_err := get_series(app.db, series_id, context.temp_allocator)
		sync.mutex_unlock(&app.mutex)
		if g_err != nil {
			ctx.res.status = .Internal_Server_Error
			_ = http.respond_json(ctx, struct {
				ok:    bool   `json:"ok"`,
				error: string `json:"error"`,
			}{ok = false, error = "Failed to verify series."})
			return
		}
		if !found {
			ctx.res.status = .Not_Found
			_ = http.respond_json(ctx, struct {
				ok:    bool   `json:"ok"`,
				error: string `json:"error"`,
			}{ok = false, error = "Series not found."})
			return
		}
	}

	sync.mutex_lock(&app.upload_mutex)
	cleanup_stale_uploads(app.staging_dir)
	sess, err := create_upload_session(app.staging_dir, series_id, context.temp_allocator)
	sync.mutex_unlock(&app.upload_mutex)

	if err != nil {
		log.errorf("failed to create upload session: %v", err)
		ctx.res.status = .Internal_Server_Error
		_ = http.respond_json(ctx, struct {
			ok:    bool   `json:"ok"`,
			error: string `json:"error"`,
		}{ok = false, error = "Failed to create upload session."})
		return
	}

	review_url := fmt.tprintf("/admin/uploads/%s", sess.id)
	_ = http.respond_json(ctx, struct {
		ok:         bool   `json:"ok"`,
		id:         string `json:"id"`,
		review_url: string `json:"review_url"`,
	}{
		ok         = true,
		id         = sess.id,
		review_url = review_url,
	})
}

begin_stream_upload :: proc(app: ^App, ctx: ^http.Ctx, is_cover: bool) {
	if _, ok := require_admin_json(app, ctx); !ok {
		return
	}

	upload_id := http.route_param(ctx, "id")
	if !is_valid_hex_id(upload_id) {
		ctx.res.status = .Bad_Request
		_ = http.respond_json(ctx, struct {
			ok:    bool   `json:"ok"`,
			error: string `json:"error"`,
		}{ok = false, error = "Invalid upload id."})
		return
	}

	orig_name, has_name := http.query_get(ctx, "name", context.temp_allocator)
	if !has_name || len(strings.trim_space(orig_name)) == 0 {
		orig_name = "cover.jpg" if is_cover else ""
	}
	base_name := os.base(orig_name)
	if !is_cover && !is_epub_file(base_name) && !is_zip_file(base_name) {
		ctx.res.status = .Bad_Request
		_ = http.respond_json(ctx, struct {
			ok:    bool   `json:"ok"`,
			error: string `json:"error"`,
		}{ok = false, error = "Only .epub and .zip files are supported."})
		return
	}

	sync.mutex_lock(&app.upload_mutex)
	sess, found, load_err := load_upload_session(app.staging_dir, upload_id, context.temp_allocator)
	sync.mutex_unlock(&app.upload_mutex)
	if load_err != nil || !found {
		ctx.res.status = .Not_Found
		_ = http.respond_json(ctx, struct {
			ok:    bool   `json:"ok"`,
			error: string `json:"error"`,
		}{ok = false, error = "Upload session not found."})
		return
	}
	_ = sess

	if is_cover {
		http.request_set_limits(&ctx.req, &UPLOAD_COVER_LIMITS)
	} else {
		http.request_set_limits(&ctx.req, &UPLOAD_FILE_LIMITS)
	}

	tx_alloc := http.transaction_allocator(ctx)
	tmp_hex, hex_err := generate_hex_id(context.temp_allocator)
	if hex_err != nil {
		ctx.res.status = .Internal_Server_Error
		_ = http.respond_json(ctx, struct {
			ok:    bool   `json:"ok"`,
			error: string `json:"error"`,
		}{ok = false, error = "Internal Server Error"})
		return
	}

	sess_dir := upload_session_dir(app.staging_dir, upload_id, context.temp_allocator)
	ext := os.ext(base_name)
	if len(ext) == 0 {
		ext = ".bin"
	}
	temp_path := fmt.aprintf("%s/incoming_%s%s", sess_dir, tmp_hex, ext, allocator = tx_alloc)

	f, open_err := os.open(temp_path, os.O_WRONLY | os.O_CREATE | os.O_TRUNC)
	if open_err != nil {
		log.errorf("failed to open temp upload file %s: %v", temp_path, open_err)
		ctx.res.status = .Internal_Server_Error
		_ = http.respond_json(ctx, struct {
			ok:    bool   `json:"ok"`,
			error: string `json:"error"`,
		}{ok = false, error = "Failed to create upload file."})
		return
	}

	ct, _ := http.get_header(ctx, .Content_Type)
	target, _ := http.query_get(ctx, "target", context.temp_allocator)
	state, add_err := http.context_add(ctx, Stream_Upload_State{
		app          = app,
		upload_id    = strings.clone(upload_id, tx_alloc),
		orig_name    = strings.clone(base_name, tx_alloc),
		content_type = strings.clone(ct, tx_alloc),
		cover_target = strings.clone(target, tx_alloc),
		temp_path    = temp_path,
		file         = f,
		is_cover     = is_cover,
	})
	if add_err != nil {
		_ = os.close(f)
		_ = os.remove(temp_path)
		ctx.res.status = .Internal_Server_Error
		_ = http.respond_json(ctx, struct {
			ok:    bool   `json:"ok"`,
			error: string `json:"error"`,
		}{ok = false, error = "Internal Server Error"})
		return
	}

	if def_err := http.response_defer(ctx, state, stream_upload_cleanup); def_err != nil {
		_ = os.close(f)
		state.file = nil
		_ = os.remove(temp_path)
		ctx.res.status = .Internal_Server_Error
		_ = http.respond_json(ctx, struct {
			ok:    bool   `json:"ok"`,
			error: string `json:"error"`,
		}{ok = false, error = "Internal Server Error"})
		return
	}

	http.body(ctx, stream_upload_on_body, retain = false)
}

stream_upload_on_body :: proc(ctx: ^http.Ctx, chunk: []byte, is_partial: bool) {
	state := http.context_get(ctx, Stream_Upload_State)
	if state == nil {
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return
	}

	if len(chunk) > 0 && !state.write_failed && state.file != nil {
		written := 0
		for written < len(chunk) {
			n, w_err := os.write(state.file, chunk[written:])
			if w_err != nil {
				log.errorf("upload write failed for %s: %v", state.temp_path, w_err)
				state.write_failed = true
				break
			}
			written += n
			state.bytes_written += i64(n)
		}
	}

	if is_partial {
		return
	}

	if state.file != nil {
		if c_err := os.close(state.file); c_err != nil {
			state.write_failed = true
		}
		state.file = nil
	}

	if state.write_failed || state.bytes_written <= 0 {
		ctx.res.status = .Bad_Request
		_ = http.respond_json(ctx, struct {
			ok:    bool   `json:"ok"`,
			error: string `json:"error"`,
		}{ok = false, error = "Empty or failed file upload."})
		return
	}

	app := state.app
	if state.is_cover {
		cover_file, ok, cov_err := stage_custom_cover_file(
			app.staging_dir,
			state.upload_id,
			state.temp_path,
			state.orig_name,
			state.content_type,
			context.temp_allocator,
		)
		if cov_err != nil {
			log.errorf("failed to stage custom cover: %v", cov_err)
			ctx.res.status = .Internal_Server_Error
			_ = http.respond_json(ctx, struct {
				ok:    bool   `json:"ok"`,
				error: string `json:"error"`,
			}{ok = false, error = "Failed to save cover image."})
			return
		}
		if !ok {
			ctx.res.status = .Bad_Request
			_ = http.respond_json(ctx, struct {
				ok:    bool   `json:"ok"`,
				error: string `json:"error"`,
			}{ok = false, error = "Unsupported image file. Use PNG, JPEG, WebP, or GIF."})
			return
		}
		state.consumed = true

		if state.cover_target != "volume" {
			sync.mutex_lock(&app.upload_mutex)
			found, set_err := set_session_custom_cover(app.staging_dir, state.upload_id, cover_file)
			sync.mutex_unlock(&app.upload_mutex)
			if set_err != nil || !found {
				ctx.res.status = .Internal_Server_Error
				_ = http.respond_json(ctx, struct {
					ok:    bool   `json:"ok"`,
					error: string `json:"error"`,
				}{ok = false, error = "Failed to update session cover."})
				return
			}
		}

		cover_url_str := fmt.tprintf("/admin/uploads/%s/cover/%s", state.upload_id, cover_file)
		_ = http.respond_json(ctx, struct {
			ok:         bool   `json:"ok"`,
			cover_file: string `json:"cover_file"`,
			cover_url:  string `json:"cover_url"`,
		}{
			ok         = true,
			cover_file = cover_file,
			cover_url  = cover_url_str,
		})
		return
	}

	Staged_Volume_Resp :: struct {
		id:           string `json:"id"`,
		filename:     string `json:"filename"`,
		display_name: string `json:"display_name"`,
		author:       string `json:"author"`,
		cover_url:    string `json:"cover_url"`,
		has_cover:    bool   `json:"has_cover"`,
		size:         i64    `json:"size"`,
	}

	added_vols := make([dynamic]Staged_Volume, context.temp_allocator)
	skipped := 0
	suggested_name := ""

	if is_zip_file(state.orig_name) {
		vols, skip_cnt, z_err := stage_zip_file(app.staging_dir, state.upload_id, state.temp_path, context.temp_allocator)
		_ = os.remove(state.temp_path)
		state.consumed = true
		if z_err != nil {
			log.errorf("failed to extract zip %s: %v", state.orig_name, z_err)
			ctx.res.status = .Bad_Request
			_ = http.respond_json(ctx, struct {
				ok:    bool   `json:"ok"`,
				error: string `json:"error"`,
			}{ok = false, error = "Invalid or corrupted zip archive."})
			return
		}
		skipped = skip_cnt
		for v in vols {
			append(&added_vols, v)
		}
		if len(added_vols) == 0 {
			ctx.res.status = .Bad_Request
			_ = http.respond_json(ctx, struct {
				ok:    bool   `json:"ok"`,
				error: string `json:"error"`,
			}{ok = false, error = "No valid .epub files found inside the zip archive."})
			return
		}
		suggested_name = os.stem(state.orig_name)
	} else {
		vol, ok, e_err := stage_single_epub_file(
			app.staging_dir,
			state.upload_id,
			state.temp_path,
			state.orig_name,
			state.bytes_written,
			context.temp_allocator,
		)
		state.consumed = true
		if e_err != nil {
			log.errorf("failed to stage epub %s: %v", state.orig_name, e_err)
			ctx.res.status = .Internal_Server_Error
			_ = http.respond_json(ctx, struct {
				ok:    bool   `json:"ok"`,
				error: string `json:"error"`,
			}{ok = false, error = "Failed to process EPUB file."})
			return
		}
		if !ok {
			ctx.res.status = .Bad_Request
			_ = http.respond_json(ctx, struct {
				ok:    bool   `json:"ok"`,
				error: string `json:"error"`,
			}{ok = false, error = fmt.tprintf("Invalid EPUB file: %s", state.orig_name)})
			return
		}
		append(&added_vols, vol)
	}

	sync.mutex_lock(&app.upload_mutex)
	sess, found, merge_err := merge_staged_volumes_into_session(app.staging_dir, state.upload_id, added_vols[:], suggested_name)
	sync.mutex_unlock(&app.upload_mutex)

	if merge_err != nil || !found {
		ctx.res.status = .Internal_Server_Error
		_ = http.respond_json(ctx, struct {
			ok:    bool   `json:"ok"`,
			error: string `json:"error"`,
		}{ok = false, error = "Failed to save uploaded volumes."})
		return
	}
	defer destroy_upload_session(&sess)

	resp_vols := make([]Staged_Volume_Resp, len(added_vols), context.temp_allocator)
	for v, i in added_vols {
		cov := COVER_FALLBACK_URL
		has_cov := len(v.cover_file) > 0
		if has_cov {
			cov = fmt.tprintf("/admin/uploads/%s/cover/%s", state.upload_id, v.cover_file)
		}
		resp_vols[i] = Staged_Volume_Resp{
			id           = v.id,
			filename     = v.filename,
			display_name = v.display_name,
			author       = v.author,
			cover_url    = cov,
			has_cover    = has_cov,
			size         = v.size,
		}
	}

	_ = http.respond_json(ctx, struct {
		ok:          bool                 `json:"ok"`,
		series_name: string               `json:"series_name"`,
		skipped:     int                  `json:"skipped"`,
		volumes:     []Staged_Volume_Resp `json:"volumes"`,
	}{
		ok          = true,
		series_name = sess.series_name,
		skipped     = skipped,
		volumes     = resp_vols,
	})
}

handle_admin_upload_file_post :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	app := (^App)(user_data)
	begin_stream_upload(app, ctx, false)
}

handle_admin_upload_cover_post :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	app := (^App)(user_data)
	begin_stream_upload(app, ctx, true)
}

handle_admin_upload_cover_get :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	app := (^App)(user_data)
	if _, ok := require_admin_page(app, ctx); !ok {
		return
	}

	upload_id := http.route_param(ctx, "id")
	filename := http.route_param(ctx, "filename")
	if !is_valid_hex_id(upload_id) || !is_valid_cover_filename(filename) {
		ctx.res.status = .Bad_Request
		http.respond_plain(ctx, "Bad Request")
		return
	}

	sess_dir := upload_session_dir(app.staging_dir, upload_id, context.temp_allocator)
	cover_path := fmt.tprintf("%s/covers/%s", sess_dir, filename)
	_ = http.set_header(ctx, .Cache_Control, "no-store")
	http.respond_file_path(ctx, cover_path)
}

handle_admin_upload_volume_delete_post :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	app := (^App)(user_data)
	_, _ = http.body_parser_collect(ctx)
	if _, ok := require_admin_json(app, ctx); !ok {
		return
	}

	upload_id := http.route_param(ctx, "id")
	vol_id := http.route_param(ctx, "vol_id")
	if !is_valid_hex_id(upload_id) || !is_valid_hex_id(vol_id) {
		ctx.res.status = .Bad_Request
		_ = http.respond_json(ctx, struct {
			ok:    bool   `json:"ok"`,
			error: string `json:"error"`,
		}{ok = false, error = "Invalid parameters."})
		return
	}

	sync.mutex_lock(&app.upload_mutex)
	removed, found, err := remove_staged_volume_from_session(app.staging_dir, upload_id, vol_id)
	sync.mutex_unlock(&app.upload_mutex)

	if err != nil {
		ctx.res.status = .Internal_Server_Error
		_ = http.respond_json(ctx, struct {
			ok:    bool   `json:"ok"`,
			error: string `json:"error"`,
		}{ok = false, error = "Failed to remove volume."})
		return
	}
	if !found || !removed {
		ctx.res.status = .Not_Found
		_ = http.respond_json(ctx, struct {
			ok:    bool   `json:"ok"`,
			error: string `json:"error"`,
		}{ok = false, error = "Volume not found."})
		return
	}

	_ = http.respond_json(ctx, struct {
		ok: bool `json:"ok"`,
	}{ok = true})
}

escape_json_for_script :: proc(raw_json: string, allocator := context.temp_allocator) -> string {
	s1, _ := strings.replace_all(raw_json, "</", `<\/`, allocator)
	return s1
}

render_upload_review_page :: proc(user: ^User, sess: Upload_Session, dup_series_id: i64) -> string {
	Review_Vol_JS :: struct {
		id:           string `json:"id"`,
		filename:     string `json:"filename"`,
		display_name: string `json:"display_name"`,
		author:       string `json:"author"`,
		cover_url:    string `json:"cover_url"`,
		has_cover:    bool   `json:"has_cover"`,
		size:         i64    `json:"size"`,
	}

	Review_Init_JS :: struct {
		upload_id:         string          `json:"upload_id"`,
		series_name:       string          `json:"series_name"`,
		is_private:        bool            `json:"is_private"`,
		cover_mode:        string          `json:"cover_mode"`,
		cover_ref:         string          `json:"cover_ref"`,
		cover_author:      string          `json:"cover_author"`,
		default_author:    string          `json:"default_author"`,
		custom_cover_url:  string          `json:"custom_cover_url"`,
		duplicate_id:      i64             `json:"duplicate_id"`,
		fallback_cover:    string          `json:"fallback_cover"`,
		volumes:           []Review_Vol_JS `json:"volumes"`,
	}

	default_author := ""
	vols := make([]Review_Vol_JS, len(sess.volumes), context.temp_allocator)
	for v, i in sess.volumes {
		cov := COVER_FALLBACK_URL
		has_cov := len(v.cover_file) > 0
		if has_cov {
			cov = fmt.tprintf("/admin/uploads/%s/cover/%s", sess.id, v.cover_file)
		}
		if len(strings.trim_space(v.author)) > 0 {
			default_author = v.author
		}
		vols[i] = Review_Vol_JS{
			id           = v.id,
			filename     = v.filename,
			display_name = v.display_name,
			author       = v.author,
			cover_url    = cov,
			has_cover    = has_cov,
			size         = v.size,
		}
	}

	custom_cov_url := ""
	if len(sess.custom_cover_file) > 0 {
		custom_cov_url = fmt.tprintf("/admin/uploads/%s/cover/%s", sess.id, sess.custom_cover_file)
	}

	init_data := Review_Init_JS{
		upload_id        = sess.id,
		series_name      = sess.series_name,
		is_private       = sess.is_private,
		cover_mode       = sess.cover_mode if len(sess.cover_mode) > 0 else "latest",
		cover_ref        = sess.cover_ref,
		cover_author     = "",
		default_author   = default_author,
		custom_cover_url = custom_cov_url,
		duplicate_id     = dup_series_id,
		fallback_cover   = COVER_FALLBACK_URL,
		volumes          = vols,
	}

	raw_json, _ := json.marshal(init_data, allocator = context.temp_allocator)
	safe_json := escape_json_for_script(string(raw_json), context.temp_allocator)

	return fmt.tprintf(
		UPLOAD_REVIEW_TEMPLATE,
		render_site_header(user),
		escape_html(sess.series_name),
		safe_json,
	)
}

handle_admin_upload_review_get :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	app := (^App)(user_data)
	user, ok := require_admin_page(app, ctx)
	if !ok {
		return
	}

	upload_id := http.route_param(ctx, "id")
	if !is_valid_hex_id(upload_id) {
		redirect_to(ctx, "/admin")
		return
	}

	sync.mutex_lock(&app.upload_mutex)
	sess, found, load_err := load_upload_session(app.staging_dir, upload_id, context.temp_allocator)
	sync.mutex_unlock(&app.upload_mutex)

	if load_err != nil || !found || sess.series_id != 0 {
		redirect_to(ctx, "/admin")
		return
	}

	dup_id := i64(0)
	if len(strings.trim_space(sess.series_name)) > 0 {
		sync.mutex_lock(&app.mutex)
		id, exists, _ := find_series_by_name_ci(app.db, strings.trim_space(sess.series_name))
		sync.mutex_unlock(&app.mutex)
		if exists {
			dup_id = id
		}
	}

	respond_html_no_store(ctx, render_upload_review_page(&user, sess, dup_id))
}

handle_admin_upload_publish_post :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	app := (^App)(user_data)
	body, body_ok := http.body_parser_collect(ctx)

	if _, ok := require_admin_json(app, ctx); !ok {
		return
	}

	upload_id := http.route_param(ctx, "id")
	if !is_valid_hex_id(upload_id) || !body_ok {
		ctx.res.status = .Bad_Request
		_ = http.respond_json(ctx, struct {
			ok:    bool   `json:"ok"`,
			error: string `json:"error"`,
		}{ok = false, error = "Invalid request."})
		return
	}

	input: Publish_Upload_Input
	if u_err := json.unmarshal(body, &input, allocator = context.temp_allocator); u_err != nil {
		ctx.res.status = .Bad_Request
		_ = http.respond_json(ctx, struct {
			ok:    bool   `json:"ok"`,
			error: string `json:"error"`,
		}{ok = false, error = "Invalid JSON payload."})
		return
	}

	sync.mutex_lock(&app.mutex)
	sync.mutex_lock(&app.upload_mutex)
	res, err := publish_upload_session(
		app.db,
		app.library_dir,
		app.covers_dir,
		app.staging_dir,
		upload_id,
		input,
		context.temp_allocator,
	)
	sync.mutex_unlock(&app.upload_mutex)
	sync.mutex_unlock(&app.mutex)

	if err != nil {
		log.errorf("publish upload %s failed: %v", upload_id, err)
		ctx.res.status = .Internal_Server_Error
		_ = http.respond_json(ctx, struct {
			ok:    bool   `json:"ok"`,
			error: string `json:"error"`,
		}{ok = false, error = "Failed to publish novel."})
		return
	}

	if len(res.error_msg) > 0 {
		ctx.res.status = .Bad_Request
		_ = http.respond_json(ctx, struct {
			ok:                  bool   `json:"ok"`,
			error:               string `json:"error"`,
			duplicate_series_id: i64    `json:"duplicate_series_id"`,
		}{
			ok                  = false,
			error               = res.error_msg,
			duplicate_series_id = res.duplicate_series_id,
		})
		return
	}

	_ = http.respond_json(ctx, struct {
		ok:        bool   `json:"ok"`,
		series_id: i64    `json:"series_id"`,
		redirect:  string `json:"redirect"`,
	}{
		ok        = true,
		series_id = res.series_id,
		redirect  = fmt.tprintf("/series/%d", res.series_id),
	})
}

handle_admin_upload_cancel_post :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	app := (^App)(user_data)
	_, _ = http.body_parser_collect(ctx)

	if _, ok := require_admin_json(app, ctx); !ok {
		return
	}

	upload_id := http.route_param(ctx, "id")
	if is_valid_hex_id(upload_id) {
		sync.mutex_lock(&app.upload_mutex)
		delete_upload_session(app.staging_dir, upload_id)
		sync.mutex_unlock(&app.upload_mutex)
	}

	_ = http.respond_json(ctx, struct {
		ok:       bool   `json:"ok"`,
		redirect: string `json:"redirect"`,
	}{
		ok       = true,
		redirect = "/admin",
	})
}

render_series_edit_page :: proc(user: ^User, s: Series) -> string {
	Edit_Vol_JS :: struct {
		kind:         string `json:"kind"`,
		id:           i64    `json:"id"`,
		staged_id:    string `json:"staged_id"`,
		filename:     string `json:"filename"`,
		display_name: string `json:"display_name"`,
		author:       string `json:"author"`,
		cover_url:    string `json:"cover_url"`,
		has_cover:    bool   `json:"has_cover"`,
	}

	Edit_Init_JS :: struct {
		series_id:        i64           `json:"series_id"`,
		series_name:      string        `json:"series_name"`,
		is_private:       bool          `json:"is_private"`,
		cover_mode:       string        `json:"cover_mode"`,
		cover_ref:        string        `json:"cover_ref"`,
		cover_author:     string        `json:"cover_author"`,
		default_author:   string        `json:"default_author"`,
		custom_cover_url: string        `json:"custom_cover_url"`,
		fallback_cover:   string        `json:"fallback_cover"`,
		volumes:          []Edit_Vol_JS `json:"volumes"`,
	}

	default_author := s.author
	vols := make([]Edit_Vol_JS, len(s.volumes), context.temp_allocator)
	for v, i in s.volumes {
		if len(strings.trim_space(v.author)) > 0 {
			default_author = v.author
		}
		vols[i] = Edit_Vol_JS{
			kind         = "existing",
			id           = v.id,
			staged_id    = "",
			filename     = os.base(v.epub_path),
			display_name = v.name,
			author       = v.author,
			cover_url    = cover_url_or_fallback(v.cover_path),
			has_cover    = len(v.cover_path) > 0,
		}
	}

	cover_mode := "latest"
	cover_ref := ""
	custom_cover_url := ""
	if len(s.custom_cover_path) > 0 {
		custom_cover_url = cover_url(s.custom_cover_path)
		if s.cover_mode == "title_author" {
			cover_mode = "title_author"
		} else if s.cover_mode == "epub_image" {
			cover_mode = "epub_image"
		} else {
			cover_mode = "custom"
		}
	} else if s.cover_volume_id > 0 {
		cover_mode = "volume"
		cover_ref = fmt.tprintf("vol:%d", s.cover_volume_id)
	}

	init_data := Edit_Init_JS{
		series_id        = s.id,
		series_name      = s.name,
		is_private       = s.is_private,
		cover_mode       = cover_mode,
		cover_ref        = cover_ref,
		cover_author     = s.cover_author,
		default_author   = default_author,
		custom_cover_url = custom_cover_url,
		fallback_cover   = COVER_FALLBACK_URL,
		volumes          = vols,
	}

	raw_json, _ := json.marshal(init_data, allocator = context.temp_allocator)
	safe_json := escape_json_for_script(string(raw_json), context.temp_allocator)

	return fmt.tprintf(
		SERIES_EDIT_TEMPLATE,
		escape_html(s.name),
		render_site_header(user),
		s.id,
		escape_html(s.name),
		safe_json,
	)
}

handle_admin_series_edit_get :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	id, id_ok := http.route_param_int(ctx, "id")
	if !id_ok || id <= 0 {
		ctx.res.status = .Bad_Request
		http.respond_plain(ctx, "Bad Request")
		return
	}

	app := (^App)(user_data)
	user, ok := require_admin_page(app, ctx)
	if !ok {
		return
	}

	sync.mutex_lock(&app.mutex)
	s, found, g_err := get_series(app.db, i64(id), context.temp_allocator)
	sync.mutex_unlock(&app.mutex)

	if g_err != nil {
		log.errorf("failed to load series %d for edit: %v", id, g_err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return
	}
	if !found {
		ctx.res.status = .Not_Found
		http.respond_plain(ctx, "Not Found")
		return
	}

	respond_html_no_store(ctx, render_series_edit_page(&user, s))
}

handle_admin_series_edit_post :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	id, id_ok := http.route_param_int(ctx, "id")
	app := (^App)(user_data)
	body, body_ok := http.body_parser_collect(ctx)

	if _, ok := require_admin_json(app, ctx); !ok {
		return
	}
	if !id_ok || id <= 0 || !body_ok {
		ctx.res.status = .Bad_Request
		_ = http.respond_json(ctx, struct {
			ok:    bool   `json:"ok"`,
			error: string `json:"error"`,
		}{ok = false, error = "Invalid request."})
		return
	}

	input: Edit_Series_Input
	if u_err := json.unmarshal(body, &input, allocator = context.temp_allocator); u_err != nil {
		ctx.res.status = .Bad_Request
		_ = http.respond_json(ctx, struct {
			ok:    bool   `json:"ok"`,
			error: string `json:"error"`,
		}{ok = false, error = "Invalid JSON payload."})
		return
	}

	sync.mutex_lock(&app.mutex)
	sync.mutex_lock(&app.upload_mutex)
	res, err := save_series_edits(
		app.db,
		app.library_dir,
		app.covers_dir,
		app.staging_dir,
		i64(id),
		input,
		context.temp_allocator,
	)
	sync.mutex_unlock(&app.upload_mutex)
	sync.mutex_unlock(&app.mutex)

	if err != nil {
		log.errorf("failed to save edits for series %d: %v", id, err)
		ctx.res.status = .Internal_Server_Error
		_ = http.respond_json(ctx, struct {
			ok:    bool   `json:"ok"`,
			error: string `json:"error"`,
		}{ok = false, error = "Failed to save series changes."})
		return
	}
	if !res.found {
		ctx.res.status = .Not_Found
		_ = http.respond_json(ctx, struct {
			ok:    bool   `json:"ok"`,
			error: string `json:"error"`,
		}{ok = false, error = "Series not found."})
		return
	}
	if len(res.error_msg) > 0 {
		ctx.res.status = .Bad_Request
		_ = http.respond_json(ctx, struct {
			ok:    bool   `json:"ok"`,
			error: string `json:"error"`,
		}{ok = false, error = res.error_msg})
		return
	}

	_ = http.respond_json(ctx, struct {
		ok:       bool   `json:"ok"`,
		redirect: string `json:"redirect"`,
	}{
		ok       = true,
		redirect = fmt.tprintf("/series/%d", id),
	})
}

handle_admin_series_delete_post :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	id, id_ok := http.route_param_int(ctx, "id")
	app := (^App)(user_data)
	_, _ = http.body_parser_collect(ctx)

	if _, ok := require_admin_json(app, ctx); !ok {
		return
	}
	if !id_ok || id <= 0 {
		ctx.res.status = .Bad_Request
		_ = http.respond_json(ctx, struct {
			ok:    bool   `json:"ok"`,
			error: string `json:"error"`,
		}{ok = false, error = "Invalid series id."})
		return
	}

	sync.mutex_lock(&app.mutex)
	found, err := delete_series_and_files(app.db, app.library_dir, i64(id))
	sync.mutex_unlock(&app.mutex)

	if err != nil {
		log.errorf("failed to delete series %d: %v", id, err)
		ctx.res.status = .Internal_Server_Error
		_ = http.respond_json(ctx, struct {
			ok:    bool   `json:"ok"`,
			error: string `json:"error"`,
		}{ok = false, error = "Failed to delete series."})
		return
	}
	if !found {
		ctx.res.status = .Not_Found
		_ = http.respond_json(ctx, struct {
			ok:    bool   `json:"ok"`,
			error: string `json:"error"`,
		}{ok = false, error = "Series not found."})
		return
	}

	_ = http.respond_json(ctx, struct {
		ok:       bool   `json:"ok"`,
		redirect: string `json:"redirect"`,
	}{
		ok       = true,
		redirect = "/admin",
	})
}

encode_query_value :: proc(s: string, allocator := context.temp_allocator) -> string {
	sb := strings.builder_make(0, len(s), allocator)
	for i := 0; i < len(s); i += 1 {
		b := s[i]
		is_safe := (b >= 'a' && b <= 'z') ||
			(b >= 'A' && b <= 'Z') ||
			(b >= '0' && b <= '9') ||
			b == '-' || b == '_' || b == '.' || b == '~'
		if is_safe {
			strings.write_byte(&sb, b)
		} else {
			fmt.sbprintf(&sb, "%%%02X", b)
		}
	}
	return strings.to_string(sb)
}

respond_epub_image :: proc(ctx: ^http.Ctx, epub_path: string, image_path: string) {
	data, media_type, found, err := read_epub_image_bytes(epub_path, image_path, context.temp_allocator)
	if err != nil {
		log.errorf("failed to read epub image %s from %s: %v", image_path, epub_path, err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return
	}
	if !found || len(data) == 0 {
		ctx.res.status = .Not_Found
		http.respond_plain(ctx, "Not Found")
		return
	}
	_ = http.set_header(ctx, .Cache_Control, "private, max-age=300")
	_ = http.headers_set(&ctx.res.headers, "X-Content-Type-Options", "nosniff")
	_ = http.headers_set(&ctx.res.headers, "Content-Security-Policy", "default-src 'none'; img-src 'self' data:; style-src 'unsafe-inline'")
	if len(media_type) > 0 {
		_ = http.headers_set(&ctx.res.headers, "Content-Type", media_type)
	}
	http.respond_file_content(ctx, archive_path_base(image_path), data)
}

handle_admin_cover_preview_get :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	app := (^App)(user_data)
	if _, ok := require_admin_page(app, ctx); !ok {
		return
	}

	title, _ := http.query_get(ctx, "title", context.temp_allocator)
	author, _ := http.query_get(ctx, "author", context.temp_allocator)
	svg := generate_title_author_cover_svg(title, author, context.temp_allocator)

	_ = http.set_header(ctx, .Cache_Control, "no-store")
	_ = http.headers_set(&ctx.res.headers, "X-Content-Type-Options", "nosniff")
	_ = http.headers_set(&ctx.res.headers, "Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'")
	_ = http.headers_set(&ctx.res.headers, "Content-Type", "image/svg+xml; charset=utf-8")
	http.respond_file_content(ctx, "cover.svg", transmute([]u8)svg)
}

handle_admin_upload_volume_images_get :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	app := (^App)(user_data)
	if _, ok := require_admin_json(app, ctx); !ok {
		return
	}

	upload_id := http.route_param(ctx, "id")
	vol_id := http.route_param(ctx, "vol_id")
	if !is_valid_hex_id(upload_id) || !is_valid_hex_id(vol_id) {
		ctx.res.status = .Bad_Request
		_ = http.respond_json(ctx, struct {
			ok:    bool   `json:"ok"`,
			error: string `json:"error"`,
		}{ok = false, error = "Invalid parameters."})
		return
	}

	sess_dir := upload_session_dir(app.staging_dir, upload_id, context.temp_allocator)
	epub_path := fmt.tprintf("%s/files/%s.epub", sess_dir, vol_id)
	if !os.exists(epub_path) {
		ctx.res.status = .Not_Found
		_ = http.respond_json(ctx, struct {
			ok:    bool   `json:"ok"`,
			error: string `json:"error"`,
		}{ok = false, error = "Volume not found."})
		return
	}

	images, err := list_epub_images(epub_path, context.temp_allocator)
	if err != nil {
		log.errorf("failed to list images for staged volume %s: %v", vol_id, err)
		ctx.res.status = .Internal_Server_Error
		_ = http.respond_json(ctx, struct {
			ok:    bool   `json:"ok"`,
			error: string `json:"error"`,
		}{ok = false, error = "Failed to read EPUB images."})
		return
	}

	Image_Item_Resp :: struct {
		path: string `json:"path"`,
		name: string `json:"name"`,
		url:  string `json:"url"`,
	}

	items := make([]Image_Item_Resp, len(images), context.temp_allocator)
	for img, i in images {
		items[i] = Image_Item_Resp{
			path = img.path,
			name = img.name,
			url  = fmt.tprintf("/admin/uploads/%s/volumes/%s/image?path=%s", upload_id, vol_id, encode_query_value(img.path, context.temp_allocator)),
		}
	}

	_ = http.respond_json(ctx, struct {
		ok:     bool              `json:"ok"`,
		images: []Image_Item_Resp `json:"images"`,
	}{
		ok     = true,
		images = items,
	})
}

handle_admin_upload_volume_image_get :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	app := (^App)(user_data)
	if _, ok := require_admin_page(app, ctx); !ok {
		return
	}

	upload_id := http.route_param(ctx, "id")
	vol_id := http.route_param(ctx, "vol_id")
	image_path, has_path := http.query_get(ctx, "path", context.temp_allocator)
	if !is_valid_hex_id(upload_id) || !is_valid_hex_id(vol_id) || !has_path || len(image_path) == 0 {
		ctx.res.status = .Bad_Request
		http.respond_plain(ctx, "Bad Request")
		return
	}

	sess_dir := upload_session_dir(app.staging_dir, upload_id, context.temp_allocator)
	epub_path := fmt.tprintf("%s/files/%s.epub", sess_dir, vol_id)
	if !os.exists(epub_path) {
		ctx.res.status = .Not_Found
		http.respond_plain(ctx, "Not Found")
		return
	}

	respond_epub_image(ctx, epub_path, image_path)
}

handle_admin_volume_images_get :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	app := (^App)(user_data)
	if _, ok := require_admin_json(app, ctx); !ok {
		return
	}

	vol_id, id_ok := http.route_param_int(ctx, "vol_id")
	if !id_ok || vol_id <= 0 {
		ctx.res.status = .Bad_Request
		_ = http.respond_json(ctx, struct {
			ok:    bool   `json:"ok"`,
			error: string `json:"error"`,
		}{ok = false, error = "Invalid volume id."})
		return
	}

	sync.mutex_lock(&app.mutex)
	vol, found, v_err := get_volume_detail(app.db, i64(vol_id), context.temp_allocator)
	sync.mutex_unlock(&app.mutex)

	if v_err != nil {
		ctx.res.status = .Internal_Server_Error
		_ = http.respond_json(ctx, struct {
			ok:    bool   `json:"ok"`,
			error: string `json:"error"`,
		}{ok = false, error = "Failed to load volume."})
		return
	}
	if !found || !os.exists(vol.epub_path) {
		ctx.res.status = .Not_Found
		_ = http.respond_json(ctx, struct {
			ok:    bool   `json:"ok"`,
			error: string `json:"error"`,
		}{ok = false, error = "Volume not found."})
		return
	}

	images, err := list_epub_images(vol.epub_path, context.temp_allocator)
	if err != nil {
		log.errorf("failed to list images for volume %d: %v", vol_id, err)
		ctx.res.status = .Internal_Server_Error
		_ = http.respond_json(ctx, struct {
			ok:    bool   `json:"ok"`,
			error: string `json:"error"`,
		}{ok = false, error = "Failed to read EPUB images."})
		return
	}

	Image_Item_Resp :: struct {
		path: string `json:"path"`,
		name: string `json:"name"`,
		url:  string `json:"url"`,
	}

	items := make([]Image_Item_Resp, len(images), context.temp_allocator)
	for img, i in images {
		items[i] = Image_Item_Resp{
			path = img.path,
			name = img.name,
			url  = fmt.tprintf("/admin/volumes/%d/image?path=%s", vol_id, encode_query_value(img.path, context.temp_allocator)),
		}
	}

	_ = http.respond_json(ctx, struct {
		ok:     bool              `json:"ok"`,
		images: []Image_Item_Resp `json:"images"`,
	}{
		ok     = true,
		images = items,
	})
}

handle_admin_volume_image_get :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	app := (^App)(user_data)
	if _, ok := require_admin_page(app, ctx); !ok {
		return
	}

	vol_id, id_ok := http.route_param_int(ctx, "vol_id")
	image_path, has_path := http.query_get(ctx, "path", context.temp_allocator)
	if !id_ok || vol_id <= 0 || !has_path || len(image_path) == 0 {
		ctx.res.status = .Bad_Request
		http.respond_plain(ctx, "Bad Request")
		return
	}

	sync.mutex_lock(&app.mutex)
	vol, found, v_err := get_volume_detail(app.db, i64(vol_id), context.temp_allocator)
	sync.mutex_unlock(&app.mutex)

	if v_err != nil {
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return
	}
	if !found || !os.exists(vol.epub_path) {
		ctx.res.status = .Not_Found
		http.respond_plain(ctx, "Not Found")
		return
	}

	respond_epub_image(ctx, vol.epub_path, image_path)
}
