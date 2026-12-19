package main

import "core:os"
import "core:strings"
import "core:testing"
import "../epub"
import "../sqlite3"

@(test)
test_get_volume_detail :: proc(t: ^testing.T) {
	lib_dir := ".test_read_lib"
	series_dir := ".test_read_lib/Detail Series"
	covers_dir := ".test_read_covers"

	_ = os.remove_all(lib_dir)
	_ = os.remove_all(covers_dir)
	defer os.remove_all(lib_dir)
	defer os.remove_all(covers_dir)

	mk_err := os.make_directory_all(series_dir)
	testing.expect_value(t, mk_err, nil)

	epub_src := "library/By the Grace of the Gods/By the Grace of the Gods - Volume 01 [J-Novel Club][Premium].epub"
	epub_bytes, r_err := os.read_entire_file_from_path(epub_src, context.allocator)
	testing.expect_value(t, r_err, nil)
	defer delete(epub_bytes)

	w_err := os.write_entire_file(".test_read_lib/Detail Series/Vol 01.epub", epub_bytes)
	testing.expect_value(t, w_err, nil)

	db, db_err := sqlite3.open(":memory:")
	testing.expect_value(t, db_err, nil)
	defer sqlite3.close(db)

	added, scan_err := scan_library(db, lib_dir, covers_dir)
	testing.expect_value(t, scan_err, nil)
	testing.expect_value(t, added, 1)

	series_list, ls_err := load_series(db)
	testing.expect_value(t, ls_err, nil)
	defer destroy_series_list(series_list)
	testing.expect_value(t, len(series_list), 1)
	testing.expect_value(t, len(series_list[0].volumes), 1)
	vol_id := series_list[0].volumes[0].id

	vol, found, v_err := get_volume_detail(db, vol_id)
	testing.expect_value(t, v_err, nil)
	testing.expect_value(t, found, true)
	defer destroy_volume_detail(vol)

	testing.expect_value(t, vol.id, vol_id)
	testing.expect_value(t, vol.series_id, series_list[0].id)
	testing.expect_value(t, vol.series_name, "Detail Series")
	testing.expect_value(t, vol.name, "Vol 01")
	testing.expect_value(t, vol.author, "Roy")
	testing.expect(t, os.exists(vol.epub_path))

	_, not_found, nf_err := get_volume_detail(db, 99999)
	testing.expect_value(t, nf_err, nil)
	testing.expect_value(t, not_found, false)
}

@(test)
test_rewrite_chapter_html :: proc(t: ^testing.T) {
	raw_doc := `<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
<head><title>Ch 1</title><style>body{color:red;}</style><script>alert(1)</script></head>
<body class="main">
<style>.x{}</style>
<script>console.log(1)</script>
<p><span id="pg_9"/>Hello<br/></p>
<p>Second paragraph</p>
<p id="keep-me">Third paragraph</p>
<img alt="ins" src="../Images/Insert1.jpg"/>
<img src="../Images/my image.jpg"/>
<img src="https://example.com/a.png"/>
<img src="data:image/png;base64,AAAA"/>
<svg viewBox="0 0 100 100"><image width="100" height="100" xlink:href="../Images/cover.jpeg"/></svg>
<a href="chapter2.xhtml#sec">Next</a>
</body>
</html>`

	body := extract_body_inner_html(raw_doc)
	testing.expect(t, !strings.contains(body, "<head>"))
	testing.expect(t, !strings.contains(body, "</body>"))

	chapters := [2]Chapter_Entry{
		{label = "Ch 1", path = "OEBPS/Text/chapter1.xhtml"},
		{label = "Ch 2", path = "OEBPS/Text/chapter2.xhtml", fragment = "sec"},
	}

	out := rewrite_chapter_html(body, "OEBPS/Text/chapter1.xhtml", 7, chapters[:])

	testing.expect(t, !strings.contains(out, "<script"))
	testing.expect(t, !strings.contains(out, "<style"))
	testing.expect(t, !strings.contains(out, "alert(1)"))
	testing.expect(t, strings.contains(out, `<p id="para-1"><span id="pg_9"></span>Hello<br/></p>`))
	testing.expect(t, strings.contains(out, `<p id="para-2">Second paragraph</p>`))
	testing.expect(t, strings.contains(out, `<p id="keep-me">Third paragraph</p>`))
	testing.expect(t, !strings.contains(out, `id="keep-me" id="para-`))
	testing.expect(t, strings.contains(out, `src="/epub/7/OEBPS/Images/Insert1.jpg"`))
	testing.expect(t, strings.contains(out, `src="/epub/7/OEBPS/Images/my%20image.jpg"`))
	testing.expect(t, strings.contains(out, `src="https://example.com/a.png"`))
	testing.expect(t, strings.contains(out, `src="data:image/png;base64,AAAA"`))
	testing.expect(t, strings.contains(out, `<image width="100" height="100" xlink:href="/epub/7/OEBPS/Images/cover.jpeg"/>`))
	testing.expect(t, strings.contains(out, `href="/read/7/2#sec"`))
}

@(test)
test_load_chapter_content_real_epubs :: proc(t: ^testing.T) {
	book1, err1 := epub.open("library/Campfire Cooking in Another World/Campfire Cooking in Another World with My Absurd Skill Volume-1 Premium Ver.epub")
	testing.expect_value(t, err1, nil)
	defer epub.close(&book1)

	chapters1 := flatten_book_chapters(&book1)
	testing.expect(t, len(chapters1) >= 4)

	color_html, color_err := load_chapter_content(&book1, 42, chapters1, 2)
	testing.expect_value(t, color_err, nil)
	testing.expect(t, strings.contains(color_html, `src="/epub/42/`))

	ch1_html, ch1_err := load_chapter_content(&book1, 42, chapters1, 3)
	testing.expect_value(t, ch1_err, nil)
	testing.expect(t, strings.contains(ch1_html, "Mukouda Tsuyoshi"))
	testing.expect(t, strings.contains(ch1_html, `src="/epub/42/`))
	testing.expect(t, strings.contains(ch1_html, "According to the King:"))

	book3, err3 := epub.open("library/Campfire Cooking in Another World/Campfire Cooking in Another World with My Absurd Skill Volume-3 Premium Ver.epub")
	testing.expect_value(t, err3, nil)
	defer epub.close(&book3)

	chapters3 := flatten_book_chapters(&book3)
	testing.expect(t, len(chapters3) >= 2)

	cover_html, cover_err := load_chapter_content(&book3, 99, chapters3, 1)
	testing.expect_value(t, cover_err, nil)
	testing.expect(t, strings.contains(cover_html, `xlink:href="/epub/99/OEBPS/Images/cover.jpeg"`))
}

@(test)
test_render_read :: proc(t: ^testing.T) {
	vol := Volume_Detail{
		id          = 5,
		series_id   = 2,
		series_name = "Campfire <Cooking>",
		name        = "Volume 1 & More",
	}

	html_mid := render_read(vol, "Chapter 1: Start", "<p>Body text</p>", "/read/5/1", "/read/5/3")
	testing.expect(t, strings.contains(html_mid, `<a class="site-brand" href="/"><img class="site-logo" src="/static/logo.png" alt="Novella"></a>`))
	testing.expect(t, strings.contains(html_mid, `<link rel="icon" type="image/png" href="/static/icon.png">`))
	testing.expect(t, strings.contains(html_mid, `<a href="/series/2">Campfire &lt;Cooking&gt;</a>`))
	testing.expect(t, strings.contains(html_mid, `id="reader-sticky-bar"`))
	testing.expect(t, strings.contains(html_mid, `<a id="reader-sticky-back" class="reader-sticky-back" href="/series/2"`))
	testing.expect(t, strings.contains(html_mid, `<span class="reader-sticky-chapter">Chapter 1: Start</span>`))
	testing.expect(t, strings.contains(html_mid, `<p class="reader-volume">Volume 1 &amp; More</p>`))
	testing.expect(t, strings.contains(html_mid, `<h1>Chapter 1: Start</h1>`))
	testing.expect(t, strings.contains(html_mid, `<a class="reader-prev" href="/read/5/1">&lt;Prev</a>`))
	testing.expect(t, strings.contains(html_mid, `<a class="reader-top" href="#top">Top</a>`))
	testing.expect(t, strings.contains(html_mid, `<a class="reader-next" href="/read/5/3">Next&gt;</a>`))
	testing.expect(t, strings.contains(html_mid, `<p>Body text</p>`))

	html_first := render_read(vol, "Cover", "<img src=\"/epub/5/cover.jpg\"/>", "", "/read/5/2")
	testing.expect(t, !strings.contains(html_first, `&lt;Prev`))
	testing.expect(t, strings.contains(html_first, `<a class="reader-next" href="/read/5/2">Next&gt;</a>`))
}

@(test)
test_rewrite_chapter_html_para_counter_continuity :: proc(t: ^testing.T) {
	chapters := [1]Chapter_Entry{
		{label = "Ch 1", path = "OEBPS/Text/chapter1.xhtml"},
	}
	counter := 0
	part1 := rewrite_chapter_html("<p>A</p><p>B</p>", "OEBPS/Text/chapter1.xhtml", 1, chapters[:], context.temp_allocator, &counter)
	part2 := rewrite_chapter_html("<p>C</p>", "OEBPS/Text/chapter2.xhtml", 1, chapters[:], context.temp_allocator, &counter)

	testing.expect_value(t, counter, 3)
	testing.expect(t, strings.contains(part1, `<p id="para-1">A</p>`))
	testing.expect(t, strings.contains(part1, `<p id="para-2">B</p>`))
	testing.expect(t, strings.contains(part2, `<p id="para-3">C</p>`))
}

@(test)
test_render_read_with_toc :: proc(t: ^testing.T) {
	vol := Volume_Detail{
		id          = 5,
		series_id   = 2,
		series_name = "Test Series",
		name        = "Volume 1",
	}
	nested := [1]epub.Toc_Entry{
		{label = "Part 1.1", path = "OEBPS/ch1.xhtml", fragment = "s1"},
	}
	toc := [3]epub.Toc_Entry{
		{label = "Part I"},
		{label = "Prologue", path = "OEBPS/prologue.xhtml"},
		{label = "Chapter 1", path = "OEBPS/ch1.xhtml", children = nested[:]},
	}
	chapters := [3]Chapter_Entry{
		{label = "Prologue", path = "OEBPS/prologue.xhtml"},
		{label = "Chapter 1", path = "OEBPS/ch1.xhtml"},
		{label = "Part 1.1", path = "OEBPS/ch1.xhtml", fragment = "s1"},
	}
	u := User{id = 1, username = "alice"}
	progress := [2]Chapter_Progress{
		{volume_id = 5, chapter = 1, completed = true},
		{volume_id = 5, chapter = 3, paragraph_id = "para-7", completed = false},
	}

	html := render_read(vol, "Chapter 1", "<p>Text</p>", "/read/5/1", "/read/5/3#s1", &u, 2, false, toc[:], chapters[:], progress[:])
	testing.expect(t, strings.contains(html, `<aside id="reader-toc" aria-label="Table of Contents"><details open><summary class="reader-toc-summary">`))
	testing.expect(t, strings.contains(html, `<span class="reader-toc-group">Part I</span>`))
	testing.expect(t, strings.contains(html, `id="reader-toc-link-1" class="reader-toc-link completed" href="/read/5/1"`))
	testing.expect(t, strings.contains(html, `id="reader-toc-link-2" class="reader-toc-link current" href="/read/5/2" aria-current="page"`))
	testing.expect(t, strings.contains(html, `id="reader-toc-toggle"`))
	testing.expect(t, strings.contains(html, `id="reader-toc-close"`))
	testing.expect(t, strings.contains(html, `id="reader-toc-backdrop"`))
	testing.expect(t, strings.contains(html, `id="reader-toc-fab"`))
	testing.expect(t, strings.contains(html, `id="reader-toc-link-3" class="reader-toc-link in-progress" href="/read/5/3#para-7"`))
}