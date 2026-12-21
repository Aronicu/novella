package main

import "core:fmt"
import "core:strings"

import "../epub"


INDEX_TEMPLATE :: #load("../views/index.html", string)
SERIES_TEMPLATE :: #load("../views/components/series.html", string)
SERIES_PAGE_TEMPLATE :: #load("../views/series.html", string)
VOLUME_TEMPLATE :: #load("../views/components/volume.html", string)
LOGIN_TEMPLATE :: #load("../views/login.html", string)
SIGNUP_TEMPLATE :: #load("../views/signup.html", string)
PROFILE_TEMPLATE :: #load("../views/profile.html", string)
ADMIN_TEMPLATE :: #load("../views/admin.html", string)
HISTORY_TEMPLATE :: #load("../views/history.html", string)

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
