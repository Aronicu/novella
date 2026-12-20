package main

import "core:fmt"
import "core:log"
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

INDEX_TEMPLATE :: #load("../views/index.html", string)
SERIES_TEMPLATE :: #load("../views/components/series.html", string)
SERIES_PAGE_TEMPLATE :: #load("../views/series.html", string)
VOLUME_TEMPLATE :: #load("../views/components/volume.html", string)
LOGIN_TEMPLATE :: #load("../views/login.html", string)
SIGNUP_TEMPLATE :: #load("../views/signup.html", string)
PROFILE_TEMPLATE :: #load("../views/profile.html", string)
ADMIN_TEMPLATE :: #load("../views/admin.html", string)
HISTORY_TEMPLATE :: #load("../views/history.html", string)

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

render_toc_row :: proc(
	volume_id: i64,
	chapter_num: int,
	label: string,
	fallback_fragment: string,
	progress: Chapter_Progress,
	has_progress: bool,
	logged_in: bool,
) -> string {
	if !logged_in {
		href := format_chapter_href(volume_id, chapter_num, fallback_fragment, context.temp_allocator)
		return fmt.tprintf(`<a href="%s">%s</a>`, escape_html(href), escape_html(label))
	}
	completed := has_progress && progress.completed
	para_id := progress.paragraph_id if has_progress else ""
	href := format_progress_href(volume_id, chapter_num, fallback_fragment, para_id, completed, context.temp_allocator)
	row_cls := " completed" if completed else ""
	btn_cls := " completed" if completed else ""
	link_cls := " completed" if completed else ""
	pressed := "true" if completed else "false"
	title := "Mark chapter unread" if completed else "Mark chapter completed"
	status_html := `<span class="toc-status">In progress</span>` if (!completed && len(para_id) > 0) else ""
	return fmt.tprintf(
		`<div id="toc-row-%d-%d" class="toc-row%s"><form class="chapter-check-form" method="post" action="/progress/%d/%d/toggle" data-on:submit__prevent="@post('/progress/%d/%d/toggle')"><button type="submit" class="chapter-check-btn%s" aria-pressed="%s" title="%s">&#10003;</button></form><a class="toc-link%s" href="%s">%s</a>%s</div>`,
		volume_id,
		chapter_num,
		row_cls,
		volume_id,
		chapter_num,
		volume_id,
		chapter_num,
		btn_cls,
		pressed,
		title,
		link_cls,
		escape_html(href),
		escape_html(label),
		status_html,
	)
}

write_toc_html :: proc(
	sb: ^strings.Builder,
	volume_id: i64,
	entries: []epub.Toc_Entry,
	chapter_counter: ^int,
	progress_map: ^map[Chapter_Key]Chapter_Progress = nil,
	logged_in := false,
) {
	if len(entries) == 0 {
		return
	}
	strings.write_string(sb, "<ul class=\"toc\">")
	for entry in entries {
		strings.write_string(sb, "<li>")
		if len(entry.path) > 0 && !is_external_uri(entry.path) {
			chapter_counter^ += 1
			prog := Chapter_Progress{}
			has_prog := false
			if progress_map != nil {
				prog, has_prog = progress_map[Chapter_Key{volume_id = volume_id, chapter = i64(chapter_counter^)}]
			}
			strings.write_string(sb, render_toc_row(volume_id, chapter_counter^, entry.label, entry.fragment, prog, has_prog, logged_in))
		} else {
			strings.write_string(sb, escape_html(entry.label))
		}
		if len(entry.children) > 0 {
			write_toc_html(sb, volume_id, entry.children, chapter_counter, progress_map, logged_in)
		}
		strings.write_string(sb, "</li>")
	}
	strings.write_string(sb, "</ul>")
}

render_site_header :: proc(user: ^User, allow_registration := true) -> string {
	nav := strings.builder_make(context.temp_allocator)
	strings.write_string(&nav, `<header class="site-header"><a class="site-brand" href="/"><img class="site-logo" src="/static/logo.png" alt="Novella"></a><nav class="site-nav">`)
	if user != nil {
		fmt.sbprintf(
			&nav,
			`<div class="user-menu" id="user-menu"><button type="button" id="user-menu-trigger" class="user-menu-trigger" aria-haspopup="true" aria-expanded="false" aria-controls="user-menu-panel"><span class="user-menu-avatar" aria-hidden="true"><svg width="16" height="16" viewBox="0 0 24 24" fill="currentColor"><path d="M12 12a4.5 4.5 0 1 0 0-9 4.5 4.5 0 0 0 0 9zm0 2c-4.42 0-8 2.24-8 5v1h16v-1c0-2.76-3.58-5-8-5z"/></svg></span><span class="user-menu-name">%s</span><span class="user-menu-caret" aria-hidden="true"></span></button><div id="user-menu-panel" class="user-menu-panel" role="menu" hidden>`,
			escape_html(user.username),
		)
		if user.is_admin {
			strings.write_string(&nav, `<a class="user-menu-item" href="/admin" role="menuitem">Admin</a>`)
		}
		strings.write_string(&nav, `<a class="user-menu-item" href="/history" role="menuitem">History</a>`)
		strings.write_string(&nav, `<div class="user-menu-item user-menu-theme-row" role="none"><label for="theme-select">Theme</label><select id="theme-select" class="user-menu-select" data-theme-select aria-label="Theme"><option value="mocha">Dark (Mocha)</option><option value="latte">Light (Latte)</option></select></div>`)
		strings.write_string(&nav, `<form method="post" action="/logout" class="user-menu-logout-form" role="none"><button type="submit" class="user-menu-item user-menu-logout-btn" role="menuitem">Log Out</button></form>`)
		strings.write_string(&nav, `</div></div>`)
	} else {
		strings.write_string(&nav, `<button type="button" class="nav-btn theme-toggle-btn" data-theme-toggle aria-label="Switch color theme" title="Switch color theme"><span class="theme-opt-latte" aria-hidden="true"><svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="12" cy="12" r="4"/><path d="M12 2v2m0 16v2M4.93 4.93l1.41 1.41m11.32 11.32 1.41 1.41M2 12h2m16 0h2M4.93 19.07l1.41-1.41m11.32-11.32 1.41-1.41"/></svg><span>Light</span></span><span class="theme-opt-mocha" aria-hidden="true"><svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M21 12.79A9 9 0 1 1 11.21 3 7 7 0 0 0 21 12.79z"/></svg><span>Dark</span></span></button>`)
		strings.write_string(&nav, `<a href="/login">Log In</a>`)
		if allow_registration {
			strings.write_string(&nav, `<a class="nav-primary" href="/signup">Sign Up</a>`)
		}
	}
	strings.write_string(&nav, `</nav></header>`)
	return strings.to_string(nav)
}

render_alert :: proc(kind: string, message: string) -> string {
	if len(message) == 0 {
		return ""
	}
	return fmt.tprintf(`<div class="alert alert-%s">%s</div>`, kind, escape_html(message))
}

render_heart_control :: proc(series_id: i64, hearted: bool, heart_count: i64, logged_in: bool) -> string {
	if logged_in {
		cls := " hearted" if hearted else ""
		pressed := "true" if hearted else "false"
		icon := "&#9829;" if hearted else "&#9825;"
		label := "Hearted" if hearted else "Heart"
		return fmt.tprintf(
			`<form id="heart-control" method="post" action="/series/%d/heart" data-on:submit__prevent="@post('/series/%d/heart')"><button type="submit" class="heart-btn%s" aria-pressed="%s"><span class="heart-icon">%s</span><span>%s</span><span class="heart-count">%d</span></button></form>`,
			series_id,
			series_id,
			cls,
			pressed,
			icon,
			label,
			heart_count,
		)
	}
	return fmt.tprintf(
		`<div id="heart-control"><a class="heart-btn" href="/login"><span class="heart-icon">&#9825;</span><span>Heart</span><span class="heart-count">%d</span></a></div>`,
		heart_count,
	)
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

render_visibility_selector :: proc(series_id: i64, is_private: bool, action_prefix: string) -> string {
	pub_cls := " active public" if !is_private else ""
	priv_cls := " active private" if is_private else ""
	pub_pressed := "true" if !is_private else "false"
	priv_pressed := "true" if is_private else "false"
	pub_label := "&#10003; Public" if !is_private else "Public"
	priv_label := "&#10003; Private" if is_private else "Private"
	pub_url := fmt.tprintf("%s/%d/visibility/public", action_prefix, series_id)
	priv_url := fmt.tprintf("%s/%d/visibility/private", action_prefix, series_id)
	return fmt.tprintf(
		`<div class="visibility-toggle" role="group" aria-label="Novel visibility"><form class="visibility-form" method="post" action="%s" data-on:submit__prevent="@post('%s')"><button type="submit" class="visibility-btn%s" aria-pressed="%s">%s</button></form><form class="visibility-form" method="post" action="%s" data-on:submit__prevent="@post('%s')"><button type="submit" class="visibility-btn%s" aria-pressed="%s">%s</button></form></div>`,
		pub_url,
		pub_url,
		pub_cls,
		pub_pressed,
		pub_label,
		priv_url,
		priv_url,
		priv_cls,
		priv_pressed,
		priv_label,
	)
}

render_series_visibility_control :: proc(series_id: i64, is_private: bool, is_admin: bool) -> string {
	if is_admin {
		return fmt.tprintf(
			`<div id="series-visibility-control" class="visibility-control">%s</div>`,
			render_visibility_selector(series_id, is_private, "/series"),
		)
	}
	return ""
}

render_series_cards :: proc(series_list: []Series) -> string {
	cards := strings.builder_make(context.temp_allocator)
	for s in series_list {
		cover := cover_url_or_fallback(s.cover_path)
		escaped_name := escape_html(s.name)
		escaped_author := escape_html(s.author)
		badges := strings.builder_make(context.temp_allocator)
		if s.heart_count > 0 || s.hearted {
			cls := " hearted" if s.hearted else ""
			fmt.sbprintf(&badges, `<span class="series-heart-badge%s">&#9829; %d</span>`, cls, s.heart_count)
		}
		fmt.sbprintf(&cards, SERIES_TEMPLATE, s.id, s.id, cover, escaped_name, escaped_name, escaped_author, s.volume_count, strings.to_string(badges))
	}
	return strings.to_string(cards)
}

render_continue_reading_section :: proc(items: []History_Entry) -> string {
	if len(items) == 0 {
		return ""
	}
	sb := strings.builder_make(context.temp_allocator)
	strings.write_string(&sb, `<section id="continue-reading"><h2>Continue Reading</h2><div class="continue-grid">`)
	for item in items {
		cover := cover_url(item.volume_cover)
		if len(cover) == 0 {
			cover = cover_url_or_fallback(item.series_cover)
		}
		href := format_progress_href(item.volume_id, int(item.chapter), "", item.paragraph_id, item.completed, context.temp_allocator)
		ch_label := item.chapter_label if len(item.chapter_label) > 0 else fmt.tprintf("Chapter %d", item.chapter)
		status_cls := " completed" if item.completed else ""
		status_text := "Completed" if item.completed else "In progress"
		fmt.sbprintf(
			&sb,
			`<a class="continue-card" href="%s" data-series-url="/series/%d"><img src="%s" alt="%s"><div class="continue-card-body"><h3>%s</h3><p class="continue-volume">%s</p><p class="continue-chapter">%s</p><span class="history-badge%s">%s</span></div></a>`,
			escape_html(href),
			item.series_id,
			escape_html(cover),
			escape_html(item.series_name),
			escape_html(item.series_name),
			escape_html(item.volume_name),
			escape_html(ch_label),
			status_cls,
			status_text,
		)
	}
	strings.write_string(&sb, `</div></section>`)
	return strings.to_string(sb)
}

render_index :: proc(series_list: []Series, user: ^User = nil, continue_items: []History_Entry = nil, allow_registration: bool = true) -> string {
	return fmt.tprintf(
		INDEX_TEMPLATE,
		render_site_header(user, allow_registration),
		render_continue_reading_section(continue_items),
		render_series_cards(series_list),
	)
}

render_volume_progress_badge :: proc(volume_id: i64, completed_count: int, total_count: int, logged_in: bool) -> string {
	if !logged_in || total_count <= 0 {
		return ""
	}
	if completed_count >= total_count {
		return fmt.tprintf(`<span id="volume-progress-%d" class="volume-progress completed">&#10003; %d / %d</span>`, volume_id, completed_count, total_count)
	}
	return fmt.tprintf(`<span id="volume-progress-%d" class="volume-progress">%d / %d</span>`, volume_id, completed_count, total_count)
}

render_series_continue :: proc(s: Series, volume_tocs: [][]epub.Toc_Entry, progress_items: []Chapter_Progress, logged_in: bool) -> string {
	if !logged_in || len(progress_items) == 0 {
		return `<div id="series-continue"></div>`
	}
	latest := progress_items[0]
	latest_label := latest.chapter_label if len(latest.chapter_label) > 0 else fmt.tprintf("Chapter %d", latest.chapter)
	if !latest.completed {
		href := format_progress_href(latest.volume_id, int(latest.chapter), "", latest.paragraph_id, false, context.temp_allocator)
		return fmt.tprintf(
			`<div id="series-continue"><a class="continue-btn" href="%s">Continue: %s</a></div>`,
			escape_html(href),
			escape_html(latest_label),
		)
	}

	vol_idx := -1
	for v, i in s.volumes {
		if v.id == latest.volume_id {
			vol_idx = i
			break
		}
	}

	if vol_idx >= 0 && vol_idx < len(volume_tocs) {
		ch_list := make([dynamic]Chapter_Entry, context.temp_allocator)
		collect_toc_chapters(volume_tocs[vol_idx], &ch_list)
		if latest.chapter >= 1 && int(latest.chapter) < len(ch_list) {
			next_ch := ch_list[int(latest.chapter)]
			href := format_chapter_href(s.volumes[vol_idx].id, int(latest.chapter) + 1, next_ch.fragment, context.temp_allocator)
			return fmt.tprintf(
				`<div id="series-continue"><a class="continue-btn" href="%s">Next: %s</a></div>`,
				escape_html(href),
				escape_html(next_ch.label),
			)
		}
		for k := vol_idx + 1; k < len(s.volumes) && k < len(volume_tocs); k += 1 {
			next_list := make([dynamic]Chapter_Entry, context.temp_allocator)
			collect_toc_chapters(volume_tocs[k], &next_list)
			if len(next_list) > 0 {
				href := format_chapter_href(s.volumes[k].id, 1, next_list[0].fragment, context.temp_allocator)
				return fmt.tprintf(
					`<div id="series-continue"><a class="continue-btn" href="%s">Next: %s</a></div>`,
					escape_html(href),
					escape_html(next_list[0].label),
				)
			}
		}
	}

	href := format_chapter_href(latest.volume_id, int(latest.chapter), "", context.temp_allocator)
	return fmt.tprintf(
		`<div id="series-continue"><a class="continue-btn" href="%s">Last Read: %s</a></div>`,
		escape_html(href),
		escape_html(latest_label),
	)
}

render_series :: proc(
	s: Series,
	volume_tocs: [][]epub.Toc_Entry,
	user: ^User = nil,
	hearted := false,
	heart_count: i64 = 0,
	progress_items: []Chapter_Progress = nil,
	allow_registration: bool = true,
) -> string {
	logged_in := user != nil
	progress_map := make(map[Chapter_Key]Chapter_Progress, context.temp_allocator)
	if logged_in {
		for item in progress_items {
			progress_map[Chapter_Key{volume_id = item.volume_id, chapter = item.chapter}] = item
		}
	}

	volumes_html := strings.builder_make(context.temp_allocator)
	for v, i in s.volumes {
		toc_html := strings.builder_make(context.temp_allocator)
		total_chapters := 0
		completed_chapters := 0
		if i < len(volume_tocs) {
			total_chapters = count_toc_chapters(volume_tocs[i])
			if logged_in {
				for item in progress_items {
					if item.volume_id == v.id && item.completed && item.chapter >= 1 && int(item.chapter) <= total_chapters {
						completed_chapters += 1
					}
				}
			}
			chapter_counter := 0
			write_toc_html(&toc_html, v.id, volume_tocs[i], &chapter_counter, &progress_map, logged_in)
		}
		escaped_vol_name := escape_html(v.name)
		badge_html := render_volume_progress_badge(v.id, completed_chapters, total_chapters, logged_in)
		vol_cover := cover_url_or_fallback(v.cover_path)
		cover_html := fmt.tprintf(`<img class="volume-cover" src="%s" alt="%s" loading="lazy">`, escape_html(vol_cover), escaped_vol_name)
		fmt.sbprintf(&volumes_html, VOLUME_TEMPLATE, v.id, escaped_vol_name, badge_html, cover_html, strings.to_string(toc_html))
	}
	escaped_name := escape_html(s.name)
	escaped_author := escape_html(s.author)
	cover := cover_url_or_fallback(s.cover_path)
	is_admin := user != nil && user.is_admin
	heart_html := render_heart_control(s.id, hearted, heart_count, logged_in)
	continue_html := render_series_continue(s, volume_tocs, progress_items, logged_in)
	visibility_html := render_series_visibility_control(s.id, s.is_private, is_admin)
	edit_html := fmt.tprintf(`<a class="btn btn-secondary" href="/admin/series/%d/edit">Edit</a>`, s.id) if is_admin else ""
	actions_html := fmt.tprintf(`<div class="series-actions">%s%s%s%s</div>`, heart_html, continue_html, visibility_html, edit_html)
	return fmt.tprintf(
		SERIES_PAGE_TEMPLATE,
		escaped_name,
		render_site_header(user, allow_registration),
		cover,
		escaped_name,
		escaped_name,
		escaped_author,
		actions_html,
		strings.to_string(volumes_html),
	)
}

render_history_row :: proc(item: History_Entry) -> string {
	cover := cover_url(item.volume_cover)
	if len(cover) == 0 {
		cover = cover_url_or_fallback(item.series_cover)
	}
	href := format_progress_href(item.volume_id, int(item.chapter), "", item.paragraph_id, item.completed, context.temp_allocator)
	ch_label := item.chapter_label if len(item.chapter_label) > 0 else fmt.tprintf("Chapter %d", item.chapter)
	row_cls := " completed" if item.completed else ""
	btn_cls := " completed" if item.completed else ""
	pressed := "true" if item.completed else "false"
	title := "Mark chapter unread" if item.completed else "Mark chapter completed"
	badge_cls := " completed" if item.completed else ""
	badge_text := "Completed" if item.completed else "In progress"
	ts := format_timestamp_utc(item.updated_at, context.temp_allocator)
	return fmt.tprintf(
		`<article id="history-row-%d-%d" class="history-row%s"><img class="history-cover" src="%s" alt="%s"><div class="history-info"><p class="history-series"><a href="/series/%d">%s</a></p><p class="history-volume">%s</p><p class="history-chapter"><a href="%s" data-series-url="/series/%d">%s</a></p><div class="history-meta"><span class="history-badge%s">%s</span><span class="history-time">%s</span></div></div><form class="chapter-check-form" method="post" action="/history/%d/%d/toggle" data-on:submit__prevent="@post('/history/%d/%d/toggle')"><button type="submit" class="chapter-check-btn%s" aria-pressed="%s" title="%s">&#10003;</button></form></article>`,
		item.volume_id,
		item.chapter,
		row_cls,
		escape_html(cover),
		escape_html(item.series_name),
		item.series_id,
		escape_html(item.series_name),
		escape_html(item.volume_name),
		escape_html(href),
		item.series_id,
		escape_html(ch_label),
		badge_cls,
		badge_text,
		escape_html(ts),
		item.volume_id,
		item.chapter,
		item.volume_id,
		item.chapter,
		btn_cls,
		pressed,
		title,
	)
}

render_history :: proc(user: ^User, items: []History_Entry) -> string {
	body_html := `<p class="empty-state">You have no reading history yet.</p>`
	if len(items) > 0 {
		sb := strings.builder_make(context.temp_allocator)
		strings.write_string(&sb, `<section class="history-list">`)
		for item in items {
			strings.write_string(&sb, render_history_row(item))
		}
		strings.write_string(&sb, `</section>`)
		body_html = strings.to_string(sb)
	}
	return fmt.tprintf(HISTORY_TEMPLATE, render_site_header(user), body_html)
}

render_login :: proc(identifier: string, error_msg: string, user: ^User = nil, allow_registration := true) -> string {
	switch_html := `<p class="auth-switch">Need an account? <a href="/signup">Sign up</a></p>` if allow_registration else ""
	return fmt.tprintf(
		LOGIN_TEMPLATE,
		render_site_header(user, allow_registration),
		render_alert("error", error_msg),
		escape_html(identifier),
		switch_html,
	)
}

render_signup :: proc(email: string, username: string, error_msg: string, user: ^User = nil) -> string {
	card_html := fmt.tprintf(
		`<h1>Create Account</h1>%s<form method="post" action="/signup"><div class="form-group"><label for="email">Email</label><input id="email" name="email" type="email" value="%s" autocomplete="email" required></div><div class="form-group"><label for="username">Username</label><input id="username" name="username" type="text" value="%s" autocomplete="username" required></div><div class="form-group"><label for="password">Password</label><input id="password" name="password" type="password" minlength="6" autocomplete="new-password" required></div><button type="submit" class="btn btn-primary">Create Account</button></form><p class="auth-switch">Already have an account? <a href="/login">Log in</a></p>`,
		render_alert("error", error_msg),
		escape_html(email),
		escape_html(username),
	)
	return fmt.tprintf(
		SIGNUP_TEMPLATE,
		render_site_header(user, true),
		card_html,
	)
}

render_signup_disabled :: proc(user: ^User = nil) -> string {
	card_html := `<h1>Registration Disabled</h1><div class="alert alert-error">New account registration is currently disabled by an administrator.</div><p class="auth-switch">Already have an account? <a href="/login">Log in</a></p>`
	return fmt.tprintf(
		SIGNUP_TEMPLATE,
		render_site_header(user, false),
		card_html,
	)
}

render_profile :: proc(
	user: User,
	hearted_series: []Series,
	profile_msg: string,
	profile_is_err: bool,
	pw_msg: string,
	pw_is_err: bool,
	edit_username: string = "",
	edit_email: string = "",
) -> string {
	u := user
	role_badge := `<span class="role-badge">Member</span>`
	if user.is_admin {
		role_badge = `<span class="role-badge role-badge-admin">Admin</span>`
	}

	profile_kind := "error" if profile_is_err else "success"
	pw_kind := "error" if pw_is_err else "success"
	profile_open := " open" if len(profile_msg) > 0 else ""
	pw_open := " open" if len(pw_msg) > 0 else ""

	form_username := edit_username if len(edit_username) > 0 else user.username
	form_email := edit_email if len(edit_email) > 0 else user.email

	hearts_html := `<p class="empty-state">You have not hearted any series yet.</p>`
	if len(hearted_series) > 0 {
		hearts_html = fmt.tprintf(`<section id="series-list">%s</section>`, render_series_cards(hearted_series))
	}

	return fmt.tprintf(
		PROFILE_TEMPLATE,
		render_site_header(&u),
		escape_html(user.username),
		role_badge,
		escape_html(user.email),
		profile_open,
		render_alert(profile_kind, profile_msg),
		escape_html(form_username),
		escape_html(form_email),
		pw_open,
		render_alert(pw_kind, pw_msg),
		hearts_html,
	)
}

render_admin_scan_panel :: proc(stats: Admin_Stats, status_msg: string, is_err: bool) -> string {
	kind := "error" if is_err else "success"
	return fmt.tprintf(
		`<section id="admin-scan-panel"><div class="stats-grid"><div class="stat-card"><span class="stat-value">%d</span><span class="stat-label">Series</span></div><div class="stat-card"><span class="stat-value">%d</span><span class="stat-label">Volumes</span></div><div class="stat-card"><span class="stat-value">%d</span><span class="stat-label">Users</span></div></div><div class="panel-card"><h2>Library</h2>%s<form method="post" action="/admin/scan" data-on:submit__prevent="@post('/admin/scan')"><button type="submit" class="btn btn-primary">Force Scan Library</button></form></div></section>`,
		stats.series_count,
		stats.volume_count,
		stats.user_count,
		render_alert(kind, status_msg),
	)
}

render_admin_upload_panel :: proc() -> string {
	return `<section id="admin-upload-panel" class="panel-card"><h2>Upload Novel</h2><p class="upload-hint">Drop a <code>.zip</code> archive (named after the novel) or multiple <code>.epub</code> files. Uploads start immediately and open a review page before publishing.</p><div id="admin-upload-dropzone" class="upload-dropzone" tabindex="0" role="button" aria-label="Upload novel files"><input id="admin-upload-input" type="file" accept=".zip,.epub" multiple hidden><div class="upload-dropzone-text"><strong>Drop .zip or .epub files here</strong><span>or click to choose files</span></div></div><div id="admin-upload-status" class="upload-status" hidden><div class="upload-progress-bar"><div id="admin-upload-progress-fill" class="upload-progress-fill"></div></div><div id="admin-upload-progress-meta" class="upload-progress-meta"></div></div><div id="admin-upload-error" class="alert alert-error" hidden></div></section>`
}

render_admin_series_row :: proc(s: Series) -> string {
	meta := fmt.tprintf("%d volume(s)", s.volume_count)
	if len(s.author) > 0 {
		meta = fmt.tprintf("%s · %d volume(s)", escape_html(s.author), s.volume_count)
	}
	return fmt.tprintf(
		`<div id="admin-series-row-%d" class="admin-series-row"><div class="admin-series-info"><div class="admin-series-title-row"><a class="admin-series-name" href="/series/%d">%s</a></div><span class="admin-series-meta">%s</span></div><div class="admin-series-actions"><a class="btn btn-secondary btn-sm" href="/admin/series/%d/edit">Edit</a>%s</div></div>`,
		s.id,
		s.id,
		escape_html(s.name),
		meta,
		s.id,
		render_visibility_selector(s.id, s.is_private, "/admin/series"),
	)
}

render_admin_novels_panel :: proc(series_list: []Series) -> string {
	sb := strings.builder_make(context.temp_allocator)
	strings.write_string(&sb, `<section id="admin-novels-panel" class="panel-card"><h2>Novels</h2>`)
	if len(series_list) == 0 {
		strings.write_string(&sb, `<p class="empty-state">No novels in library yet.</p>`)
	} else {
		strings.write_string(&sb, `<div class="admin-series-list">`)
		for s in series_list {
			strings.write_string(&sb, render_admin_series_row(s))
		}
		strings.write_string(&sb, `</div>`)
	}
	strings.write_string(&sb, `</section>`)
	return strings.to_string(sb)
}

render_registration_selector :: proc(allow_registration: bool) -> string {
	en_cls := " active public" if allow_registration else ""
	dis_cls := " active private" if !allow_registration else ""
	en_pressed := "true" if allow_registration else "false"
	dis_pressed := "true" if !allow_registration else "false"
	en_label := "&#10003; Enabled" if allow_registration else "Enabled"
	dis_label := "&#10003; Disabled" if !allow_registration else "Disabled"
	return fmt.tprintf(
		`<div class="visibility-toggle" role="group" aria-label="Site registration"><form class="visibility-form" method="post" action="/admin/settings/registration/enabled" data-on:submit__prevent="@post('/admin/settings/registration/enabled')"><button type="submit" class="visibility-btn%s" aria-pressed="%s">%s</button></form><form class="visibility-form" method="post" action="/admin/settings/registration/disabled" data-on:submit__prevent="@post('/admin/settings/registration/disabled')"><button type="submit" class="visibility-btn%s" aria-pressed="%s">%s</button></form></div>`,
		en_cls,
		en_pressed,
		en_label,
		dis_cls,
		dis_pressed,
		dis_label,
	)
}

render_admin_registration_panel :: proc(allow_registration: bool) -> string {
	desc := "Visitors can create new accounts on the Sign Up page." if allow_registration else "Public sign up is closed. Only admins can add new accounts."
	return fmt.tprintf(
		`<section id="admin-registration-panel" class="panel-card"><h2>Settings</h2><div class="admin-series-row"><div class="admin-series-info"><div class="admin-series-title-row"><span class="admin-series-name">Site Registration</span></div><span class="admin-series-meta">%s</span></div>%s</div></section>`,
		desc,
		render_registration_selector(allow_registration),
	)
}

render_admin_create_user_panel :: proc(
	user_msg: string = "",
	user_is_err: bool = false,
	form_email: string = "",
	form_username: string = "",
	form_is_admin: bool = false,
) -> string {
	kind := "error" if user_is_err else "success"
	open_attr := " open" if len(user_msg) > 0 else ""
	checked_attr := " checked" if form_is_admin else ""
	return fmt.tprintf(
		`<section id="admin-create-user-panel" class="panel-card panel-collapsible"><details%s><summary><h2>Add Account</h2></summary><div class="panel-collapsible-body">%s<form method="post" action="/admin/users"><div class="form-group"><label for="admin_user_email">Email</label><input id="admin_user_email" name="email" type="email" value="%s" autocomplete="off" required></div><div class="form-group"><label for="admin_user_username">Username</label><input id="admin_user_username" name="username" type="text" value="%s" autocomplete="off" required></div><div class="form-group"><label for="admin_user_password">Password</label><input id="admin_user_password" name="password" type="password" minlength="6" autocomplete="new-password" required></div><label class="form-checkbox"><input type="checkbox" name="is_admin" value="1"%s><span>Grant admin privileges</span></label><button type="submit" class="btn btn-primary">Create Account</button></form></div></details></section>`,
		open_attr,
		render_alert(kind, user_msg),
		escape_html(form_email),
		escape_html(form_username),
		checked_attr,
	)
}

render_admin_user_row :: proc(u: User, current_user_id: i64) -> string {
	role_badge := `<span class="role-badge role-badge-admin">Admin</span>` if u.is_admin else `<span class="role-badge">Member</span>`
	action_html := `<span class="role-badge">You</span>`
	if u.id != current_user_id {
		action_html = fmt.tprintf(
			`<form class="visibility-form" method="post" action="/admin/users/%d/delete" data-on:submit__prevent="@post('/admin/users/%d/delete')"><button type="submit" class="btn btn-danger">Delete</button></form>`,
			u.id,
			u.id,
		)
	}
	return fmt.tprintf(
		`<div id="admin-user-row-%d" class="admin-series-row"><div class="admin-series-info"><div class="admin-series-title-row"><span class="admin-series-name">@%s</span>%s</div><span class="admin-series-meta">%s</span></div>%s</div>`,
		u.id,
		escape_html(u.username),
		role_badge,
		escape_html(u.email),
		action_html,
	)
}

render_admin_users_panel :: proc(users: []User, current_user_id: i64, users_msg: string = "", users_is_err: bool = false) -> string {
	sb := strings.builder_make(context.temp_allocator)
	kind := "error" if users_is_err else "success"
	strings.write_string(&sb, `<section id="admin-users-panel" class="panel-card"><h2>Accounts</h2>`)
	strings.write_string(&sb, render_alert(kind, users_msg))
	if len(users) == 0 {
		strings.write_string(&sb, `<p class="empty-state">No accounts found.</p>`)
	} else {
		strings.write_string(&sb, `<div class="admin-series-list">`)
		for u in users {
			strings.write_string(&sb, render_admin_user_row(u, current_user_id))
		}
		strings.write_string(&sb, `</div>`)
	}
	strings.write_string(&sb, `</section>`)
	return strings.to_string(sb)
}

render_admin :: proc(
	user: ^User,
	stats: Admin_Stats,
	status_msg: string = "",
	is_err: bool = false,
	series_list: []Series = nil,
	allow_registration: bool = true,
	user_msg: string = "",
	user_is_err: bool = false,
	form_email: string = "",
	form_username: string = "",
	form_is_admin: bool = false,
	users: []User = nil,
	users_msg: string = "",
	users_is_err: bool = false,
) -> string {
	current_user_id := user.id if user != nil else 0
	return fmt.tprintf(
		ADMIN_TEMPLATE,
		render_site_header(user),
		render_admin_scan_panel(stats, status_msg, is_err),
		render_admin_upload_panel(),
		render_admin_registration_panel(allow_registration),
		render_admin_create_user_panel(user_msg, user_is_err, form_email, form_username, form_is_admin),
		render_admin_users_panel(users, current_user_id, users_msg, users_is_err),
		render_admin_novels_panel(series_list),
	)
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
	exe_dir, has_dir := get_exe_dir()
	defer delete(exe_dir)
	if has_dir {
		_ = os.change_directory(exe_dir)
	} else {
		exe_dir = strings.clone(".")
	}

	logger, is_file := init_file_logger(exe_dir)
	context.logger = logger
	defer destroy_app_logger(logger, is_file)

	log.infof("Novella %s", NOVELLA_VERSION)

	cfg_path := config_file_path(exe_dir, context.temp_allocator)
	cfg, _ := load_config(cfg_path)
	defer destroy_config(&cfg)

	lib_dir := resolve_path_from_base(exe_dir, cfg.library_dir)
	defer delete(lib_dir)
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
	exe_dir, has_dir := get_exe_dir()
	defer delete(exe_dir)
	if has_dir {
		_ = os.change_directory(exe_dir)
	} else {
		exe_dir = strings.clone(".")
	}

	logger, is_file := init_file_logger(exe_dir)
	context.logger = logger
	defer destroy_app_logger(logger, is_file)

	log.infof("Novella %s", NOVELLA_VERSION)

	cfg_path := config_file_path(exe_dir, context.temp_allocator)
	cfg, _ := load_config(cfg_path)
	defer destroy_config(&cfg)

	lib_dir := resolve_path_from_base(exe_dir, cfg.library_dir)
	defer delete(lib_dir)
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

	staging_dir := staging_root_dir(lib_dir)
	defer delete(staging_dir)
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
