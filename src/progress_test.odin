package main

import "core:strings"
import "core:testing"
import "../epub"
import "../sqlite3"

@(test)
test_progress_db_lifecycle :: proc(t: ^testing.T) {
	testing.expect(t, is_valid_paragraph_id(""))
	testing.expect(t, is_valid_paragraph_id("para-1"))
	testing.expect(t, is_valid_paragraph_id("sec_2:sub.1"))
	testing.expect(t, !is_valid_paragraph_id("bad id"))
	testing.expect(t, !is_valid_paragraph_id(`bad"id`))
	testing.expect(t, !is_valid_paragraph_id("bad<id"))

	db, db_err := sqlite3.open(":memory:")
	testing.expect_value(t, db_err, nil)
	defer sqlite3.close(db)

	testing.expect_value(t, init_db(db), nil)

	pw_hash, h_err := hash_password("password123")
	testing.expect_value(t, h_err, nil)
	defer delete(pw_hash)

	u, u_err := create_user(db, "reader@example.com", "reader", pw_hash)
	testing.expect_value(t, u_err, nil)
	defer destroy_user(u)

	testing.expect_value(t, sqlite3.exec(db, "INSERT INTO series (name, author) VALUES ('Series One', 'Auth');"), nil)
	s1_id := sqlite3.last_insert_rowid(db)
	testing.expect_value(t, sqlite3.exec(db, "INSERT INTO series (name, author) VALUES ('Series Two', 'Auth');"), nil)
	s2_id := sqlite3.last_insert_rowid(db)

	testing.expect_value(t, sqlite3.exec(db, "INSERT INTO volumes (series_id, name, epub_path) VALUES (?1, 'Vol 1', 'lib/s1v1.epub');", s1_id), nil)
	v1_id := sqlite3.last_insert_rowid(db)
	testing.expect_value(t, sqlite3.exec(db, "INSERT INTO volumes (series_id, name, epub_path) VALUES (?1, 'Vol 2', 'lib/s1v2.epub');", s1_id), nil)
	v2_id := sqlite3.last_insert_rowid(db)
	testing.expect_value(t, sqlite3.exec(db, "INSERT INTO volumes (series_id, name, epub_path) VALUES (?1, 'Vol 1', 'lib/s2v1.epub');", s2_id), nil)
	v3_id := sqlite3.last_insert_rowid(db)

	testing.expect_value(t, touch_chapter_progress(db, u.id, v1_id, 1, "Chapter 1"), nil)
	testing.expect_value(t, save_chapter_progress(db, u.id, v1_id, 1, "", "para-7", false), nil)
	testing.expect_value(t, touch_chapter_progress(db, u.id, v1_id, 1, "Chapter 1"), nil)

	p1, found1, g1_err := get_chapter_progress(db, u.id, v1_id, 1)
	testing.expect_value(t, g1_err, nil)
	testing.expect_value(t, found1, true)
	defer destroy_chapter_progress(p1)
	testing.expect_value(t, p1.chapter_label, "Chapter 1")
	testing.expect_value(t, p1.paragraph_id, "para-7")
	testing.expect_value(t, p1.completed, false)

	testing.expect_value(t, save_chapter_progress(db, u.id, v1_id, 1, "", "para-20", true), nil)
	testing.expect_value(t, save_chapter_progress(db, u.id, v1_id, 1, "", "para-22", false), nil)

	p1_done, found1_done, g1d_err := get_chapter_progress(db, u.id, v1_id, 1)
	testing.expect_value(t, g1d_err, nil)
	testing.expect_value(t, found1_done, true)
	defer destroy_chapter_progress(p1_done)
	testing.expect_value(t, p1_done.paragraph_id, "para-22")
	testing.expect_value(t, p1_done.completed, true)

	tog_check, tog1_err := toggle_chapter_completed(db, u.id, v1_id, 2, "Chapter 2", context.allocator)
	testing.expect_value(t, tog1_err, nil)
	defer destroy_chapter_progress(tog_check)
	testing.expect_value(t, tog_check.completed, true)
	testing.expect_value(t, tog_check.paragraph_id, "")

	tog_uncheck, tog2_err := toggle_chapter_completed(db, u.id, v1_id, 2, "Chapter 2", context.allocator)
	testing.expect_value(t, tog2_err, nil)
	defer destroy_chapter_progress(tog_uncheck)
	testing.expect_value(t, tog_uncheck.completed, false)

	_, found2_after_uncheck, g2_err := get_chapter_progress(db, u.id, v1_id, 2)
	testing.expect_value(t, g2_err, nil)
	testing.expect_value(t, found2_after_uncheck, false)

	testing.expect_value(t, save_chapter_progress(db, u.id, v2_id, 3, "Chapter 3", "para-12", false), nil)
	tog_p3_on, tog3_err := toggle_chapter_completed(db, u.id, v2_id, 3, "Chapter 3", context.allocator)
	testing.expect_value(t, tog3_err, nil)
	defer destroy_chapter_progress(tog_p3_on)
	testing.expect_value(t, tog_p3_on.completed, true)
	testing.expect_value(t, tog_p3_on.paragraph_id, "para-12")

	tog_p3_off, tog4_err := toggle_chapter_completed(db, u.id, v2_id, 3, "Chapter 3", context.allocator)
	testing.expect_value(t, tog4_err, nil)
	defer destroy_chapter_progress(tog_p3_off)
	testing.expect_value(t, tog_p3_off.completed, false)
	testing.expect_value(t, tog_p3_off.paragraph_id, "para-12")

	testing.expect_value(t, save_chapter_progress(db, u.id, v3_id, 1, "Prologue", "para-4", false), nil)

	s1_prog, sp_err := list_series_progress(db, u.id, s1_id)
	testing.expect_value(t, sp_err, nil)
	defer destroy_chapter_progress_list(s1_prog)
	testing.expect_value(t, len(s1_prog), 2)

	hist, hist_err := list_reading_history(db, u.id)
	testing.expect_value(t, hist_err, nil)
	defer destroy_history_list(hist)
	testing.expect_value(t, len(hist), 3)

	cont, cont_err := list_continue_reading(db, u.id, 4)
	testing.expect_value(t, cont_err, nil)
	defer destroy_history_list(cont)
	testing.expect_value(t, len(cont), 2)
}

@(test)
test_progress_rendering :: proc(t: ^testing.T) {
	u := User{
		id       = 10,
		email    = "u@example.com",
		username = "reader",
	}

	s := Series{
		id     = 4,
		name   = "Test Series",
		author = "Author",
		volumes = []Volume{
			{id = 28, series_id = 4, name = "Vol 1"},
		},
	}

	tocs := [1][]epub.Toc_Entry{
		{
			{label = "Ch 1", path = "ch1.xhtml"},
			{label = "Ch 2", path = "ch2.xhtml"},
		},
	}

	prog_items := [2]Chapter_Progress{
		{volume_id = 28, chapter = 2, chapter_label = "Ch 2", paragraph_id = "para-15", completed = false, updated_at = 200},
		{volume_id = 28, chapter = 1, chapter_label = "Ch 1", paragraph_id = "para-3", completed = true, updated_at = 100},
	}

	series_html := render_series(s, tocs[:], &u, false, 0, prog_items[:])
	testing.expect(t, strings.contains(series_html, `id="toc-row-28-1"`))
	testing.expect(t, strings.contains(series_html, `id="toc-row-28-2"`))
	testing.expect(t, strings.contains(series_html, `action="/progress/28/1/toggle"`))
	testing.expect(t, strings.contains(series_html, `aria-pressed="true"`))
	testing.expect(t, strings.contains(series_html, `href="/read/28/2#para-15"`))
	testing.expect(t, strings.contains(series_html, `id="volume-progress-28"`))
	testing.expect(t, strings.contains(series_html, `1 / 2`))
	testing.expect(t, strings.contains(series_html, `id="series-continue"`))
	testing.expect(t, strings.contains(series_html, `Continue: Ch 2`))
	testing.expect(t, strings.contains(series_html, `pageshow`))

	guest_series_html := render_series(s, tocs[:], nil, false, 0)
	testing.expect(t, !strings.contains(guest_series_html, `chapter-check-btn`))

	vol := Volume_Detail{id = 28, series_id = 4, series_name = "Test Series", name = "Vol 1"}
	read_html := render_read(vol, "Ch 2", `<p id="para-1">Hi</p>`, "/read/28/1", "", &u, 2, false)
	testing.expect(t, strings.contains(read_html, `data-volume-id="28"`))
	testing.expect(t, strings.contains(read_html, `data-chapter="2"`))
	testing.expect(t, strings.contains(read_html, `data-logged-in="true"`))
	testing.expect(t, strings.contains(read_html, `id="reader-complete-control"`))
	testing.expect(t, strings.contains(read_html, `/static/reader.js`))

	cont_items := [1]History_Entry{
		{
			series_id     = 4,
			series_name   = "Test Series",
			volume_id     = 28,
			volume_name   = "Vol 1",
			chapter       = 4,
			chapter_label = "Chapter 4",
			paragraph_id  = "para-9",
			completed     = false,
			updated_at    = 1700000000,
		},
	}

	idx_html := render_index(nil, &u, cont_items[:])
	testing.expect(t, strings.contains(idx_html, `id="continue-reading"`))
	testing.expect(t, strings.contains(idx_html, `src="/static/cover-fallback.png"`))
	testing.expect(t, strings.contains(idx_html, `href="/read/28/4#para-9"`))
	testing.expect(t, strings.contains(idx_html, `data-series-url="/series/4"`))
	testing.expect(t, strings.contains(idx_html, `href="/history"`))
	testing.expect(t, strings.contains(idx_html, `pageshow`))

	hist_html := render_history(&u, cont_items[:])
	testing.expect(t, strings.contains(hist_html, `id="history-row-28-4"`))
	testing.expect(t, strings.contains(hist_html, `src="/static/cover-fallback.png"`))
	testing.expect(t, strings.contains(hist_html, `action="/history/28/4/toggle"`))
	testing.expect(t, strings.contains(hist_html, `href="/read/28/4#para-9"`))
	testing.expect(t, strings.contains(hist_html, `data-series-url="/series/4"`))
	testing.expect(t, strings.contains(hist_html, `pageshow`))
}
