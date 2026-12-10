package main

import "core:fmt"
import "core:log"
import "core:strings"
import "core:sync"
import "core:terminal"
import http "core:http/server"
import "epub"
import "sqlite3"

INDEX_TEMPLATE :: #load("views/index.html", string)
SERIES_TEMPLATE :: #load("views/components/series.html", string)
SERIES_PAGE_TEMPLATE :: #load("views/series.html", string)
VOLUME_TEMPLATE :: #load("views/components/volume.html", string)

App :: struct {
	db:    ^sqlite3.Sqlite3,
	mutex: sync.Mutex,
}

cover_url :: proc(cover_path: string) -> string {
	if len(cover_path) == 0 {
		return ""
	}
	if cover_path[0] == '/' {
		return cover_path
	}
	return fmt.tprintf("/%s", cover_path)
}

escape_html :: proc(s: string, allocator := context.temp_allocator) -> string {
	sb := strings.builder_make(allocator)
	for r in s {
		switch r {
		case '&':
			strings.write_string(&sb, "&amp;")
		case '<':
			strings.write_string(&sb, "&lt;")
		case '>':
			strings.write_string(&sb, "&gt;")
		case '"':
			strings.write_string(&sb, "&quot;")
		case '\'':
			strings.write_string(&sb, "&#39;")
		case:
			strings.write_rune(&sb, r)
		}
	}
	return strings.to_string(sb)
}

write_toc_html :: proc(sb: ^strings.Builder, volume_id: i64, entries: []epub.Toc_Entry, chapter_counter: ^int) {
	if len(entries) == 0 {
		return
	}
	strings.write_string(sb, "<ul class=\"toc\">")
	for entry in entries {
		strings.write_string(sb, "<li>")
		if len(entry.path) > 0 && !is_external_uri(entry.path) {
			chapter_counter^ += 1
			href := format_chapter_href(volume_id, chapter_counter^, entry.fragment, context.temp_allocator)
			strings.write_string(sb, "<a href=\"")
			strings.write_string(sb, escape_html(href))
			strings.write_string(sb, "\">")
			strings.write_string(sb, escape_html(entry.label))
			strings.write_string(sb, "</a>")
		} else {
			strings.write_string(sb, escape_html(entry.label))
		}
		if len(entry.children) > 0 {
			write_toc_html(sb, volume_id, entry.children, chapter_counter)
		}
		strings.write_string(sb, "</li>")
	}
	strings.write_string(sb, "</ul>")
}

render_index :: proc(series_list: []Series) -> string {
	cards := strings.builder_make(context.temp_allocator)
	for s in series_list {
		cover := cover_url(s.cover_path)
		escaped_name := escape_html(s.name)
		escaped_author := escape_html(s.author)
		fmt.sbprintf(&cards, SERIES_TEMPLATE, s.id, s.id, cover, escaped_name, escaped_name, escaped_author, s.volume_count)
	}
	return fmt.tprintf(INDEX_TEMPLATE, strings.to_string(cards))
}

render_series :: proc(s: Series, volume_tocs: [][]epub.Toc_Entry) -> string {
	volumes_html := strings.builder_make(context.temp_allocator)
	for v, i in s.volumes {
		toc_html := strings.builder_make(context.temp_allocator)
		if i < len(volume_tocs) {
			chapter_counter := 0
			write_toc_html(&toc_html, v.id, volume_tocs[i], &chapter_counter)
		}
		fmt.sbprintf(&volumes_html, VOLUME_TEMPLATE, v.id, escape_html(v.name), strings.to_string(toc_html))
	}
	escaped_name := escape_html(s.name)
	escaped_author := escape_html(s.author)
	cover := cover_url(s.cover_path)
	return fmt.tprintf(SERIES_PAGE_TEMPLATE, escaped_name, cover, escaped_name, escaped_name, escaped_author, strings.to_string(volumes_html))
}

handle_index :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	app := (^App)(user_data)

	sync.mutex_lock(&app.mutex)
	series_list, err := list_series(app.db, context.temp_allocator)
	sync.mutex_unlock(&app.mutex)

	if err != nil {
		log.errorf("failed to list series: %v", err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return
	}

	http.respond_html(ctx, render_index(series_list))
}

handle_series :: proc(user_data: rawptr, ctx: ^http.Ctx) {
	id, ok := http.route_param_int(ctx, "id")
	if !ok || id <= 0 {
		ctx.res.status = .Bad_Request
		http.respond_plain(ctx, "Bad Request")
		return
	}

	app := (^App)(user_data)

	sync.mutex_lock(&app.mutex)
	series, found, err := get_series(app.db, i64(id), context.temp_allocator)
	sync.mutex_unlock(&app.mutex)

	if err != nil {
		log.errorf("failed to load series %d: %v", id, err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return
	}

	if !found {
		ctx.res.status = .Not_Found
		http.respond_plain(ctx, "Not Found")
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

	http.respond_html(ctx, render_series(series, volume_tocs))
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

	sync.mutex_lock(&app.mutex)
	vol, found, err := get_volume_detail(app.db, i64(volume_id), context.temp_allocator)
	sync.mutex_unlock(&app.mutex)

	if err != nil {
		log.errorf("failed to load volume %d: %v", volume_id, err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return
	}

	if !found {
		ctx.res.status = .Not_Found
		http.respond_plain(ctx, "Not Found")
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

	prev_href := ""
	if chapter > 1 {
		prev_href = format_chapter_href(vol.id, chapter - 1, chapters[chapter - 2].fragment, context.temp_allocator)
	}
	next_href := ""
	if chapter < len(chapters) {
		next_href = format_chapter_href(vol.id, chapter + 1, chapters[chapter].fragment, context.temp_allocator)
	}

	page_html := render_read(vol, chapters[chapter - 1].label, content_html, prev_href, next_href)
	http.respond_html(ctx, page_html)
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

	sync.mutex_lock(&app.mutex)
	vol, found, err := get_volume_detail(app.db, i64(volume_id), context.temp_allocator)
	sync.mutex_unlock(&app.mutex)

	if err != nil {
		log.errorf("failed to load volume %d: %v", volume_id, err)
		ctx.res.status = .Internal_Server_Error
		http.respond_plain(ctx, "Internal Server Error")
		return
	}

	if !found {
		ctx.res.status = .Not_Found
		http.respond_plain(ctx, "Not Found")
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

main :: proc() {
	context.logger = log.create_console_logger(opt = {.Level, .Terminal_Color})
	defer log.destroy_console_logger(context.logger)

	db, db_err := sqlite3.open("novella.db")
	fmt.assertf(db_err == nil, "db error: %v", db_err)
	defer sqlite3.close(db)

	added, scan_err := scan_library(db)
	fmt.assertf(scan_err == nil, "scan error: %v", scan_err)
	log.infof("library scan complete: %d volume(s) added", added)

	app := App{
		db = db,
	}

	r := http.router_make()
	defer http.router_destroy(r)

	http.route_get(&r, "/", http.handler(&app, handle_index))
	http.route_get(&r, "/series/:id", http.handler(&app, handle_series))
	http.route_get(&r, "/read/:volume_id/:chapter", http.handler(&app, handle_read))
	http.route_get(&r, "/epub/:volume_id/*", http.handler(&app, handle_epub_asset))
	http.route_get(&r, "/static/*", proc(ctx: ^http.Ctx) {
		http.respond_dir(ctx, "static", http.route_suffix(ctx))
	})

	fmt.println("Listening on http://127.0.0.1:3000")
	s := http.server_make({
		handlers = {http.logged, http.router(&r)},
		port     = 3000,
	})

	terminal.set_termination_handler(proc "contextless" (server: rawptr) -> bool {
		return http.shutdown_async((^http.Server)(server))
	}, rawptr(&s))
	defer terminal.set_termination_handler(nil, nil)

	err := http.listen_and_serve(&s)
	fmt.assertf(err == nil, "server error: %v", err)
}
