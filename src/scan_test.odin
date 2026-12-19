package main

import "core:os"
import "core:strings"
import "core:testing"
import "../epub"
import "../sqlite3"

@(test)
test_scan_library :: proc(t: ^testing.T) {
	db, db_err := sqlite3.open(":memory:")
	testing.expect_value(t, db_err, nil)
	defer sqlite3.close(db)

	covers_dir := ".test_covers_scan"
	_ = os.remove_all(covers_dir)
	defer os.remove_all(covers_dir)

	added, err := scan_library(db, "library", covers_dir)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, added, 41)

	series_list, l_err := load_series(db)
	testing.expect_value(t, l_err, nil)
	defer destroy_series_list(series_list)

	testing.expect_value(t, len(series_list), 3)

	for s in series_list {
		testing.expect(t, len(s.volumes) > 0)
		testing.expect_value(t, s.volume_count, i64(len(s.volumes)))
		testing.expect(t, len(s.author) > 0)

		latest_cover := ""
		for v, i in s.volumes {
			if i > 0 {
				testing.expect(t, s.volumes[i - 1].name <= v.name)
			}
			testing.expect(t, os.exists(v.epub_path))
			if len(v.cover_path) > 0 {
				testing.expect(t, strings.has_prefix(v.cover_path, ".test_covers_scan/"))
				testing.expect(t, os.exists(v.cover_path))
				latest_cover = v.cover_path
			}
		}

		testing.expect_value(t, s.cover_path, latest_cover)
	}

	listed, ls_err := list_series(db)
	testing.expect_value(t, ls_err, nil)
	defer destroy_series_list(listed)
	testing.expect_value(t, len(listed), 3)
	for s, i in listed {
		testing.expect_value(t, len(s.volumes), 0)
		testing.expect_value(t, s.id, series_list[i].id)
		testing.expect_value(t, s.name, series_list[i].name)
		testing.expect_value(t, s.author, series_list[i].author)
		testing.expect_value(t, s.cover_path, series_list[i].cover_path)
		testing.expect_value(t, s.volume_count, series_list[i].volume_count)
	}

	cover_entries_before, dir_err1 := os.read_all_directory_by_path(covers_dir, context.allocator)
	testing.expect_value(t, dir_err1, nil)
	count_before := len(cover_entries_before)
	os.file_info_slice_delete(cover_entries_before, context.allocator)

	added_again, err2 := scan_library(db, "library", covers_dir)
	testing.expect_value(t, err2, nil)
	testing.expect_value(t, added_again, 0)

	cover_entries_after, dir_err2 := os.read_all_directory_by_path(covers_dir, context.allocator)
	testing.expect_value(t, dir_err2, nil)
	count_after := len(cover_entries_after)
	os.file_info_slice_delete(cover_entries_after, context.allocator)

	testing.expect_value(t, count_after, count_before)
}

@(test)
test_scan_incremental_updates_latest_cover :: proc(t: ^testing.T) {
	lib_dir := ".test_inc_lib"
	series_dir := ".test_inc_lib/Test Series"
	covers_dir := ".test_inc_covers"

	_ = os.remove_all(lib_dir)
	_ = os.remove_all(covers_dir)
	defer os.remove_all(lib_dir)
	defer os.remove_all(covers_dir)

	mk_err := os.make_directory_all(series_dir)
	testing.expect_value(t, mk_err, nil)

	v1_bytes, r1_err := os.read_entire_file_from_path(
		"library/By the Grace of the Gods/By the Grace of the Gods - Volume 01 [J-Novel Club][Premium].epub",
		context.allocator,
	)
	testing.expect_value(t, r1_err, nil)
	defer delete(v1_bytes)

	w1_err := os.write_entire_file(".test_inc_lib/Test Series/Vol 01.epub", v1_bytes)
	testing.expect_value(t, w1_err, nil)

	db, db_err := sqlite3.open(":memory:")
	testing.expect_value(t, db_err, nil)
	defer sqlite3.close(db)

	added1, err1 := scan_library(db, lib_dir, covers_dir)
	testing.expect_value(t, err1, nil)
	testing.expect_value(t, added1, 1)

	list1, l1_err := load_series(db)
	testing.expect_value(t, l1_err, nil)
	testing.expect_value(t, len(list1), 1)
	testing.expect_value(t, len(list1[0].volumes), 1)
	testing.expect_value(t, list1[0].volume_count, i64(1))
	testing.expect_value(t, list1[0].author, "Roy")
	testing.expect_value(t, list1[0].volumes[0].name, "Vol 01")
	testing.expect(t, len(list1[0].volumes[0].cover_path) > 0)
	testing.expect_value(t, list1[0].cover_path, list1[0].volumes[0].cover_path)
	vol1_cover := strings.clone(list1[0].volumes[0].cover_path)
	defer delete(vol1_cover)
	destroy_series_list(list1)

	v2_bytes, r2_err := os.read_entire_file_from_path(
		"library/By the Grace of the Gods/By the Grace of the Gods - Volume 02 [J-Novel Club][Premium].epub",
		context.allocator,
	)
	testing.expect_value(t, r2_err, nil)
	defer delete(v2_bytes)

	w2_err := os.write_entire_file(".test_inc_lib/Test Series/Vol 02.epub", v2_bytes)
	testing.expect_value(t, w2_err, nil)

	added2, err2 := scan_library(db, lib_dir, covers_dir)
	testing.expect_value(t, err2, nil)
	testing.expect_value(t, added2, 1)

	list2, l2_err := load_series(db)
	testing.expect_value(t, l2_err, nil)
	defer destroy_series_list(list2)

	testing.expect_value(t, len(list2), 1)
	testing.expect_value(t, len(list2[0].volumes), 2)
	testing.expect_value(t, list2[0].volume_count, i64(2))
	testing.expect_value(t, list2[0].author, "Roy")
	testing.expect_value(t, list2[0].volumes[0].name, "Vol 01")
	testing.expect_value(t, list2[0].volumes[1].name, "Vol 02")
	testing.expect_value(t, list2[0].volumes[0].cover_path, vol1_cover)
	testing.expect(t, len(list2[0].volumes[1].cover_path) > 0)
	testing.expect(t, list2[0].volumes[1].cover_path != vol1_cover)
	testing.expect_value(t, list2[0].cover_path, list2[0].volumes[1].cover_path)
}

@(test)
test_render_index :: proc(t: ^testing.T) {
	items := [2]Series{
		{
			id           = 1,
			name         = "First Series",
			author       = "Author One",
			cover_path   = "",
			volume_count = 1,
		},
		{
			id           = 2,
			name         = "Sample Series",
			author       = "Author Two",
			cover_path   = "static/covers/test.jpg",
			volume_count = 3,
		},
	}

	html := render_index(items[:])

	testing.expect(t, strings.contains(html, `id="series-1"`))
	testing.expect(t, strings.contains(html, `href="/series/1"`))
	testing.expect(t, strings.contains(html, `src="/static/cover-fallback.png"`))
	testing.expect(t, strings.contains(html, `<link rel="icon" type="image/png" href="/static/icon.png">`))
	testing.expect(t, strings.contains(html, `<img class="site-logo" src="/static/logo.png" alt="Novella">`))
	testing.expect(t, strings.contains(html, `<h2>First Series</h2>`))
	testing.expect(t, strings.contains(html, `<p>Author One</p>`))
	testing.expect(t, strings.contains(html, `<p>1 volumes</p>`))
	testing.expect(t, strings.contains(html, `id="series-2"`))
	testing.expect(t, strings.contains(html, `href="/series/2"`))
	testing.expect(t, strings.contains(html, `src="/static/covers/test.jpg"`))
	testing.expect(t, strings.contains(html, `<p>3 volumes</p>`))
}

@(test)
test_get_series_and_toc :: proc(t: ^testing.T) {
	lib_dir := ".test_series_lib"
	series_dir := ".test_series_lib/Sample Series"
	covers_dir := ".test_series_covers"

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

	w_err := os.write_entire_file(".test_series_lib/Sample Series/Vol 01.epub", epub_bytes)
	testing.expect_value(t, w_err, nil)

	db, db_err := sqlite3.open(":memory:")
	testing.expect_value(t, db_err, nil)
	defer sqlite3.close(db)

	added, scan_err := scan_library(db, lib_dir, covers_dir)
	testing.expect_value(t, scan_err, nil)
	testing.expect_value(t, added, 1)

	listed, ls_err := list_series(db)
	testing.expect_value(t, ls_err, nil)
	testing.expect_value(t, len(listed), 1)
	series_id := listed[0].id
	destroy_series_list(listed)

	s, found, get_err := get_series(db, series_id)
	testing.expect_value(t, get_err, nil)
	testing.expect_value(t, found, true)
	defer destroy_series(s)

	testing.expect_value(t, s.id, series_id)
	testing.expect_value(t, s.name, "Sample Series")
	testing.expect_value(t, s.author, "Roy")
	testing.expect_value(t, s.volume_count, i64(1))
	testing.expect_value(t, len(s.volumes), 1)
	testing.expect_value(t, s.volumes[0].name, "Vol 01")

	_, not_found, nf_err := get_series(db, 99999)
	testing.expect_value(t, nf_err, nil)
	testing.expect_value(t, not_found, false)

	toc, toc_err := load_volume_toc(s.volumes[0].epub_path)
	testing.expect_value(t, toc_err, nil)
	defer destroy_toc(toc)
	testing.expect(t, len(toc) > 0)
}

@(test)
test_render_series :: proc(t: ^testing.T) {
	vols := [2]Volume{
		{
			id         = 10,
			series_id  = 3,
			name       = "Volume 01",
			cover_path = "static/covers/vol10.jpg",
		},
		{
			id        = 11,
			series_id = 3,
			name      = "Volume 02 & Extras",
		},
	}

	s := Series{
		id           = 3,
		name         = "My <Series> & More",
		author       = "Jane Doe",
		cover_path   = "static/covers/series3.jpg",
		volume_count = 2,
		volumes      = vols[:],
	}

	nested := [1]epub.Toc_Entry{
		{label = "Part 1.1", path = "OEBPS/Text/ch1.xhtml", fragment = "sec1"},
	}
	toc1 := [3]epub.Toc_Entry{
		{label = "Prologue", path = "OEBPS/Text/prologue.xhtml"},
		{label = "Chapter 1 & Start", path = "OEBPS/Text/ch1.xhtml", children = nested[:]},
		{label = "Divider"},
	}
	toc2 := [1]epub.Toc_Entry{
		{label = "Opening", path = "OEBPS/Text/open.xhtml", fragment = "start"},
	}
	tocs := [2][]epub.Toc_Entry{toc1[:], toc2[:]}

	html := render_series(s, tocs[:])

	testing.expect(t, strings.contains(html, `src="/static/covers/series3.jpg"`))
	testing.expect(t, strings.contains(html, `<h1>My &lt;Series&gt; &amp; More</h1>`))
	testing.expect(t, strings.contains(html, `<p>Jane Doe</p>`))
	testing.expect(t, strings.contains(html, `<h2>Volumes</h2>`))
	testing.expect(t, strings.contains(html, `<details>`))
	testing.expect(t, !strings.contains(html, `<details open`))
	testing.expect(t, strings.contains(html, `<summary><h3>Volume 01</h3></summary>`))
	testing.expect(t, strings.contains(html, `<img class="volume-cover" src="/static/covers/vol10.jpg" alt="Volume 01" loading="lazy">`))
	testing.expect(t, strings.contains(html, `<img class="volume-cover" src="/static/cover-fallback.png" alt="Volume 02 &amp; Extras" loading="lazy">`))
	testing.expect(t, strings.contains(html, `<summary><h3>Volume 02 &amp; Extras</h3></summary>`))
	testing.expect(t, strings.contains(html, `<ul class="toc">`))
	testing.expect(t, strings.contains(html, `<li><a href="/read/10/1">Prologue</a></li>`))
	testing.expect(t, strings.contains(html, `<li><a href="/read/10/2">Chapter 1 &amp; Start</a><ul class="toc"><li><a href="/read/10/3#sec1">Part 1.1</a></li></ul></li>`))
	testing.expect(t, strings.contains(html, `<li>Divider</li>`))
	testing.expect(t, strings.contains(html, `<li><a href="/read/11/1#start">Opening</a></li>`))
}

@(test)
test_scan_removes_deleted_books_and_series :: proc(t: ^testing.T) {
	lib_dir := ".test_rm_lib"
	series1_dir := ".test_rm_lib/Series One"
	series2_dir := ".test_rm_lib/Series Two"
	covers_dir := ".test_rm_covers"

	_ = os.remove_all(lib_dir)
	_ = os.remove_all(covers_dir)
	defer os.remove_all(lib_dir)
	defer os.remove_all(covers_dir)

	testing.expect_value(t, os.make_directory_all(series1_dir), nil)
	testing.expect_value(t, os.make_directory_all(series2_dir), nil)

	v1_bytes, r1_err := os.read_entire_file_from_path(
		"library/By the Grace of the Gods/By the Grace of the Gods - Volume 01 [J-Novel Club][Premium].epub",
		context.allocator,
	)
	testing.expect_value(t, r1_err, nil)
	defer delete(v1_bytes)

	v2_bytes, r2_err := os.read_entire_file_from_path(
		"library/By the Grace of the Gods/By the Grace of the Gods - Volume 02 [J-Novel Club][Premium].epub",
		context.allocator,
	)
	testing.expect_value(t, r2_err, nil)
	defer delete(v2_bytes)

	testing.expect_value(t, os.write_entire_file(".test_rm_lib/Series One/Vol 01.epub", v1_bytes), nil)
	testing.expect_value(t, os.write_entire_file(".test_rm_lib/Series One/Vol 02.epub", v2_bytes), nil)
	testing.expect_value(t, os.write_entire_file(".test_rm_lib/Series Two/Vol 01.epub", v1_bytes), nil)
	testing.expect_value(t, os.write_entire_file(".test_rm_lib/Standalone.epub", v1_bytes), nil)

	db, db_err := sqlite3.open(":memory:")
	testing.expect_value(t, db_err, nil)
	defer sqlite3.close(db)

	added1, err1 := scan_library(db, lib_dir, covers_dir)
	testing.expect_value(t, err1, nil)
	testing.expect_value(t, added1, 4)

	list1, l1_err := load_series(db)
	testing.expect_value(t, l1_err, nil)
	testing.expect_value(t, len(list1), 3)

	s1_v1_cover := strings.clone(list1[0].volumes[0].cover_path)
	s1_v2_cover := strings.clone(list1[0].volumes[1].cover_path)
	s2_v1_cover := strings.clone(list1[1].volumes[0].cover_path)
	standalone_cover := strings.clone(list1[2].volumes[0].cover_path)
	defer delete(s1_v1_cover)
	defer delete(s1_v2_cover)
	defer delete(s2_v1_cover)
	defer delete(standalone_cover)

	testing.expect_value(t, list1[0].name, "Series One")
	testing.expect_value(t, list1[0].cover_path, s1_v2_cover)
	testing.expect_value(t, list1[1].name, "Series Two")
	testing.expect_value(t, list1[2].name, "Standalone")
	destroy_series_list(list1)

	testing.expect_value(t, os.remove(".test_rm_lib/Series One/Vol 02.epub"), nil)
	testing.expect_value(t, os.remove(".test_rm_lib/Series Two/Vol 01.epub"), nil)
	testing.expect_value(t, os.remove(".test_rm_lib/Standalone.epub"), nil)

	added2, err2 := scan_library(db, lib_dir, covers_dir)
	testing.expect_value(t, err2, nil)
	testing.expect_value(t, added2, 0)

	testing.expect(t, os.exists(s1_v1_cover))
	testing.expect(t, !os.exists(s1_v2_cover))
	testing.expect(t, !os.exists(s2_v1_cover))
	testing.expect(t, !os.exists(standalone_cover))

	list2, l2_err := load_series(db)
	testing.expect_value(t, l2_err, nil)
	testing.expect_value(t, len(list2), 1)
	testing.expect_value(t, list2[0].name, "Series One")
	testing.expect_value(t, list2[0].volume_count, i64(1))
	testing.expect_value(t, len(list2[0].volumes), 1)
	testing.expect_value(t, list2[0].volumes[0].name, "Vol 01")
	testing.expect_value(t, list2[0].cover_path, s1_v1_cover)
	destroy_series_list(list2)

	testing.expect_value(t, os.remove_all(series1_dir), nil)

	added3, err3 := scan_library(db, lib_dir, covers_dir)
	testing.expect_value(t, err3, nil)
	testing.expect_value(t, added3, 0)

	testing.expect(t, !os.exists(s1_v1_cover))

	list3, l3_err := load_series(db)
	testing.expect_value(t, l3_err, nil)
	defer destroy_series_list(list3)
	testing.expect_value(t, len(list3), 0)
}

@(test)
test_scan_cover_fallback_and_backfill :: proc(t: ^testing.T) {
	lib_dir := ".test_cover_fallback_lib"
	series_dir := ".test_cover_fallback_lib/Campfire Cooking"
	covers_dir := ".test_cover_fallback_covers"

	_ = os.remove_all(lib_dir)
	_ = os.remove_all(covers_dir)
	defer os.remove_all(lib_dir)
	defer os.remove_all(covers_dir)

	testing.expect_value(t, os.make_directory_all(series_dir), nil)

	src_paths := [4]string{
		"library/Campfire Cooking in Another World/Campfire Cooking in Another World with My Absurd Skill Volume-02 Premium Ver.epub",
		"library/Campfire Cooking in Another World/Campfire Cooking in Another World with My Absurd Skill Volume-11 Premium.epub",
		"library/Campfire Cooking in Another World/Campfire Cooking in Another World with My Absurd Skill Volume-12 Premium.epub",
		"library/Campfire Cooking in Another World/Campfire Cooking in Another World with My Absurd Skill Volume-13 Premium.epub",
	}
	dst_names := [4]string{
		".test_cover_fallback_lib/Campfire Cooking/Vol 02.epub",
		".test_cover_fallback_lib/Campfire Cooking/Vol 11.epub",
		".test_cover_fallback_lib/Campfire Cooking/Vol 12.epub",
		".test_cover_fallback_lib/Campfire Cooking/Vol 13.epub",
	}

	for i in 0 ..< len(src_paths) {
		bytes, r_err := os.read_entire_file_from_path(src_paths[i], context.allocator)
		testing.expect_value(t, r_err, nil)
		w_err := os.write_entire_file(dst_names[i], bytes)
		delete(bytes)
		testing.expect_value(t, w_err, nil)
	}

	db, db_err := sqlite3.open(":memory:")
	testing.expect_value(t, db_err, nil)
	defer sqlite3.close(db)

	testing.expect_value(t, init_db(db), nil)
	testing.expect_value(t, sqlite3.exec(db, "INSERT INTO series (name, cover_path) VALUES ('Campfire Cooking', '');"), nil)
	testing.expect_value(t, sqlite3.exec(db, "INSERT INTO volumes (series_id, name, epub_path, cover_path) VALUES (1, 'Vol 02', '.test_cover_fallback_lib/Campfire Cooking/Vol 02.epub', '');"), nil)

	added, scan_err := scan_library(db, lib_dir, covers_dir)
	testing.expect_value(t, scan_err, nil)
	testing.expect_value(t, added, 3)

	series_list, l_err := load_series(db)
	testing.expect_value(t, l_err, nil)
	defer destroy_series_list(series_list)

	testing.expect_value(t, len(series_list), 1)
	testing.expect_value(t, len(series_list[0].volumes), 4)
	testing.expect(t, len(series_list[0].cover_path) > 0)
	testing.expect(t, os.exists(series_list[0].cover_path))

	for v in series_list[0].volumes {
		testing.expect(t, len(v.cover_path) > 0)
		testing.expect(t, os.exists(v.cover_path))
	}
}
