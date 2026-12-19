package main

import "core:archive/zip"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"
import "../sqlite3"

@(test)
test_natural_sort_order :: proc(t: ^testing.T) {
	items := [?]string{
		"Volume 10",
		"Volume 2",
		"Volume 4.5",
		"Volume 01",
		"Volume 4",
		"Volume 5",
	}
	sorted := items
	slice.sort_by(sorted[:], natural_less)

	testing.expect_value(t, sorted[0], "Volume 01")
	testing.expect_value(t, sorted[1], "Volume 2")
	testing.expect_value(t, sorted[2], "Volume 4")
	testing.expect_value(t, sorted[3], "Volume 4.5")
	testing.expect_value(t, sorted[4], "Volume 5")
	testing.expect_value(t, sorted[5], "Volume 10")
}

@(test)
test_sanitize_fs_name :: proc(t: ^testing.T) {
	s1 := sanitize_fs_name("Re:Zero - Starting Life? ", "Fallback")
	defer delete(s1)
	testing.expect_value(t, s1, "Re Zero - Starting Life")

	s2 := sanitize_fs_name("CON", "Fallback")
	defer delete(s2)
	testing.expect_value(t, s2, "_CON")

	s3 := sanitize_fs_name("...   ", "Fallback")
	defer delete(s3)
	testing.expect_value(t, s3, "Fallback")
}

@(test)
test_upload_zip_stage_publish_and_rescan :: proc(t: ^testing.T) {
	root := ".test_upload_zip_root"
	lib_dir := ".test_upload_zip_root/library"
	covers_dir := ".test_upload_zip_root/covers"
	staging_dir := ".test_upload_zip_root/.novella_uploads"
	zip_path := ".test_upload_zip_root/My Test Novel.zip"

	_ = os.remove_all(root)
	defer os.remove_all(root)
	testing.expect_value(t, os.make_directory_all(lib_dir), nil)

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

	v3_bytes, r3_err := os.read_entire_file_from_path(
		"library/By the Grace of the Gods/By the Grace of the Gods - Volume 03 [J-Novel Club][Premium].epub",
		context.allocator,
	)
	testing.expect_value(t, r3_err, nil)
	defer delete(v3_bytes)

	zf, zf_err := os.open(zip_path, os.O_RDWR | os.O_CREATE | os.O_TRUNC)
	testing.expect_value(t, zf_err, nil)
	zw: zip.Writer
	testing.expect_value(t, zip.create_from_stream(&zw, os.to_stream(zf)), nil)
	testing.expect_value(t, zip.write_entry(&zw, "Nested/Vol 10.epub", v3_bytes), nil)
	testing.expect_value(t, zip.write_entry(&zw, "Nested/Vol 2.epub", v2_bytes), nil)
	testing.expect_value(t, zip.write_entry(&zw, "Nested/Vol 1.epub", v1_bytes), nil)
	testing.expect_value(t, zip.write_entry(&zw, "__MACOSX/Nested/._Vol 1.epub", v1_bytes), nil)
	testing.expect_value(t, zip.write_entry(&zw, "Nested/readme.txt", transmute([]u8)string("ignore me")), nil)
	testing.expect_value(t, zip.commit(&zw), nil)
	zip.close_writer(&zw)
	testing.expect_value(t, os.close(zf), nil)

	db, db_err := sqlite3.open(":memory:")
	testing.expect_value(t, db_err, nil)
	defer sqlite3.close(db)
	testing.expect_value(t, init_db(db), nil)

	sess, create_err := create_upload_session(staging_dir)
	testing.expect_value(t, create_err, nil)
	testing.expect_value(t, sess.is_private, true)
	upload_id := strings.clone(sess.id)
	defer delete(upload_id)
	destroy_upload_session(&sess)

	vols, skipped, z_err := stage_zip_file(staging_dir, upload_id, zip_path)
	testing.expect_value(t, z_err, nil)
	testing.expect_value(t, skipped, 0)
	testing.expect_value(t, len(vols), 3)
	defer {
		for v in vols {
			destroy_staged_volume(v)
		}
		delete(vols)
	}

	testing.expect_value(t, vols[0].display_name, "Vol 1")
	testing.expect_value(t, vols[1].display_name, "Vol 2")
	testing.expect_value(t, vols[2].display_name, "Vol 10")
	testing.expect(t, len(vols[0].cover_file) > 0)
	testing.expect_value(t, vols[0].author, "Roy")

	merged, found, m_err := merge_staged_volumes_into_session(staging_dir, upload_id, vols, "My Test Novel")
	testing.expect_value(t, m_err, nil)
	testing.expect_value(t, found, true)
	testing.expect_value(t, merged.series_name, "My Test Novel")
	testing.expect_value(t, len(merged.volumes), 3)
	destroy_upload_session(&merged)

	pub_vols := [3]Publish_Volume_Input{
		{id = vols[2].id, display_name = "Arc 1: Start"},
		{id = vols[0].id, display_name = "Arc 2: Middle"},
		{id = vols[1].id, display_name = "Arc 3: End"},
	}

	pub_res, pub_err := publish_upload_session(db, lib_dir, covers_dir, staging_dir, upload_id, Publish_Upload_Input{
		series_name = "My Test Novel: Special",
		is_private  = true,
		cover_mode  = "volume",
		cover_ref   = vols[0].id,
		volumes     = pub_vols[:],
	})
	testing.expect_value(t, pub_err, nil)
	testing.expect_value(t, pub_res.error_msg, "")
	testing.expect(t, pub_res.series_id > 0)

	sess_dir := upload_session_dir(staging_dir, upload_id)
	defer delete(sess_dir)
	testing.expect(t, !os.exists(sess_dir))

	loaded, l_found, l_err := get_series(db, pub_res.series_id)
	testing.expect_value(t, l_err, nil)
	testing.expect_value(t, l_found, true)
	testing.expect_value(t, loaded.name, "My Test Novel: Special")
	testing.expect_value(t, loaded.is_private, true)
	testing.expect_value(t, len(loaded.volumes), 3)
	testing.expect_value(t, loaded.volumes[0].name, "Arc 1: Start")
	testing.expect_value(t, loaded.volumes[1].name, "Arc 2: Middle")
	testing.expect_value(t, loaded.volumes[2].name, "Arc 3: End")
	testing.expect_value(t, loaded.cover_path, loaded.volumes[1].cover_path)
	destroy_series(loaded)

	added_after_scan, scan_err := scan_library(db, lib_dir, covers_dir)
	testing.expect_value(t, scan_err, nil)
	testing.expect_value(t, added_after_scan, 0)

	reloaded, r_found, rl_err := get_series(db, pub_res.series_id)
	testing.expect_value(t, rl_err, nil)
	testing.expect_value(t, r_found, true)
	testing.expect_value(t, reloaded.name, "My Test Novel: Special")
	testing.expect_value(t, reloaded.is_private, true)
	testing.expect_value(t, len(reloaded.volumes), 3)
	testing.expect_value(t, reloaded.volumes[0].name, "Arc 1: Start")
	testing.expect_value(t, reloaded.volumes[1].name, "Arc 2: Middle")
	testing.expect_value(t, reloaded.volumes[2].name, "Arc 3: End")
	destroy_series(reloaded)

	sess2, c2_err := create_upload_session(staging_dir)
	testing.expect_value(t, c2_err, nil)
	upload_id2 := strings.clone(sess2.id)
	defer delete(upload_id2)
	destroy_upload_session(&sess2)

	tmp_epub := ".test_upload_zip_root/tmp_dup.epub"
	testing.expect_value(t, os.write_entire_file(tmp_epub, v1_bytes), nil)
	sv2, ok2, se2_err := stage_single_epub_file(staging_dir, upload_id2, tmp_epub, "Vol 1.epub", i64(len(v1_bytes)))
	testing.expect_value(t, se2_err, nil)
	testing.expect_value(t, ok2, true)
	defer destroy_staged_volume(sv2)
	sv2_slice := [1]Staged_Volume{sv2}
	m2, _, m2_err := merge_staged_volumes_into_session(staging_dir, upload_id2, sv2_slice[:])
	testing.expect_value(t, m2_err, nil)
	destroy_upload_session(&m2)

	dup_vols := [1]Publish_Volume_Input{{id = sv2.id, display_name = "Vol 1"}}
	dup_res, dup_err := publish_upload_session(db, lib_dir, covers_dir, staging_dir, upload_id2, Publish_Upload_Input{
		series_name = "my test novel: special",
		is_private  = true,
		cover_mode  = "latest",
		volumes     = dup_vols[:],
	})
	testing.expect_value(t, dup_err, nil)
	testing.expect_value(t, dup_res.duplicate_series_id, pub_res.series_id)
	testing.expect(t, len(dup_res.error_msg) > 0)
	delete(dup_res.error_msg)
}

@(test)
test_edit_series_add_reorder_cover_and_delete :: proc(t: ^testing.T) {
	root := ".test_edit_series_root"
	lib_dir := ".test_edit_series_root/library"
	covers_dir := ".test_edit_series_root/covers"
	staging_dir := ".test_edit_series_root/.novella_uploads"

	_ = os.remove_all(root)
	defer os.remove_all(root)
	testing.expect_value(t, os.make_directory_all(lib_dir), nil)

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

	db, db_err := sqlite3.open(":memory:")
	testing.expect_value(t, db_err, nil)
	defer sqlite3.close(db)
	testing.expect_value(t, init_db(db), nil)

	s1, c1_err := create_upload_session(staging_dir)
	testing.expect_value(t, c1_err, nil)
	uid1 := strings.clone(s1.id)
	defer delete(uid1)
	destroy_upload_session(&s1)

	tmp1 := ".test_edit_series_root/v1.epub"
	testing.expect_value(t, os.write_entire_file(tmp1, v1_bytes), nil)
	sv1, ok1, e1 := stage_single_epub_file(staging_dir, uid1, tmp1, "Volume 01.epub", i64(len(v1_bytes)))
	testing.expect_value(t, e1, nil)
	testing.expect_value(t, ok1, true)
	defer destroy_staged_volume(sv1)
	sv1_arr := [1]Staged_Volume{sv1}
	m1, _, me1 := merge_staged_volumes_into_session(staging_dir, uid1, sv1_arr[:])
	testing.expect_value(t, me1, nil)
	destroy_upload_session(&m1)

	pub_vols := [1]Publish_Volume_Input{{id = sv1.id, display_name = "Volume 01"}}
	pub_res, pub_err := publish_upload_session(db, lib_dir, covers_dir, staging_dir, uid1, Publish_Upload_Input{
		series_name = "Edit Target",
		is_private  = true,
		cover_mode  = "latest",
		volumes     = pub_vols[:],
	})
	testing.expect_value(t, pub_err, nil)
	testing.expect(t, pub_res.series_id > 0)

	before, _, b_err := get_series(db, pub_res.series_id)
	testing.expect_value(t, b_err, nil)
	vol1_id := before.volumes[0].id
	vol1_epub := strings.clone(before.volumes[0].epub_path)
	defer delete(vol1_epub)
	destroy_series(before)

	es, ec_err := create_upload_session(staging_dir, pub_res.series_id)
	testing.expect_value(t, ec_err, nil)
	edit_uid := strings.clone(es.id)
	defer delete(edit_uid)
	destroy_upload_session(&es)

	tmp2 := ".test_edit_series_root/v2.epub"
	testing.expect_value(t, os.write_entire_file(tmp2, v2_bytes), nil)
	sv2, ok2, e2 := stage_single_epub_file(staging_dir, edit_uid, tmp2, "Volume 02.epub", i64(len(v2_bytes)))
	testing.expect_value(t, e2, nil)
	testing.expect_value(t, ok2, true)
	defer destroy_staged_volume(sv2)
	sv2_arr := [1]Staged_Volume{sv2}
	m2, _, me2 := merge_staged_volumes_into_session(staging_dir, edit_uid, sv2_arr[:])
	testing.expect_value(t, me2, nil)
	destroy_upload_session(&m2)

	png_stub := [?]u8{0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00}
	tmp_cov := ".test_edit_series_root/custom.png"
	testing.expect_value(t, os.write_entire_file(tmp_cov, png_stub[:]), nil)
	cov_file, cov_ok, cov_err := stage_custom_cover_file(staging_dir, edit_uid, tmp_cov, "custom.png", "image/png")
	testing.expect_value(t, cov_err, nil)
	testing.expect_value(t, cov_ok, true)
	defer delete(cov_file)
	_, set_cov_err := set_session_custom_cover(staging_dir, edit_uid, cov_file)
	testing.expect_value(t, set_cov_err, nil)

	edit_vols := [2]Edit_Volume_Input{
		{kind = "staged", staged_id = sv2.id, display_name = "Book Two First"},
		{kind = "existing", id = vol1_id, display_name = "Book One Second"},
	}
	edit_res, edit_err := save_series_edits(db, lib_dir, covers_dir, staging_dir, pub_res.series_id, Edit_Series_Input{
		series_name = "Edited: Novel Name",
		is_private  = false,
		cover_mode  = "custom",
		upload_id   = edit_uid,
		volumes     = edit_vols[:],
	})
	testing.expect_value(t, edit_err, nil)
	testing.expect_value(t, edit_res.found, true)
	testing.expect_value(t, edit_res.error_msg, "")

	after, a_found, a_err := get_series(db, pub_res.series_id)
	testing.expect_value(t, a_err, nil)
	testing.expect_value(t, a_found, true)
	testing.expect_value(t, after.name, "Edited: Novel Name")
	testing.expect_value(t, after.is_private, false)
	testing.expect_value(t, len(after.volumes), 2)
	testing.expect_value(t, after.volumes[0].name, "Book Two First")
	testing.expect_value(t, after.volumes[1].name, "Book One Second")
	testing.expect(t, len(after.custom_cover_path) > 0)
	testing.expect_value(t, after.cover_path, after.custom_cover_path)
	testing.expect(t, os.exists(after.custom_cover_path))
	vol2_epub := strings.clone(after.volumes[0].epub_path)
	defer delete(vol2_epub)
	custom_cov := strings.clone(after.custom_cover_path)
	defer delete(custom_cov)
	destroy_series(after)

	added_rescan, rescan_err := scan_library(db, lib_dir, covers_dir)
	testing.expect_value(t, rescan_err, nil)
	testing.expect_value(t, added_rescan, 0)

	del_found, del_err := delete_series_and_files(db, lib_dir, pub_res.series_id)
	testing.expect_value(t, del_err, nil)
	testing.expect_value(t, del_found, true)
	testing.expect(t, !os.exists(vol1_epub))
	testing.expect(t, !os.exists(vol2_epub))
	testing.expect(t, !os.exists(custom_cov))

	_, still_found, sf_err := get_series(db, pub_res.series_id)
	testing.expect_value(t, sf_err, nil)
	testing.expect_value(t, still_found, false)
}

@(test)
test_cleanup_stale_uploads :: proc(t: ^testing.T) {
	staging_dir := ".test_stale_uploads"
	_ = os.remove_all(staging_dir)
	defer os.remove_all(staging_dir)

	old_sess, err1 := create_upload_session(staging_dir)
	testing.expect_value(t, err1, nil)
	old_id := strings.clone(old_sess.id)
	defer delete(old_id)
	old_sess.created_at = time.to_unix_seconds(time.now()) - (48 * 60 * 60)
	testing.expect_value(t, save_upload_session(staging_dir, &old_sess), nil)
	destroy_upload_session(&old_sess)

	fresh_sess, err2 := create_upload_session(staging_dir)
	testing.expect_value(t, err2, nil)
	fresh_id := strings.clone(fresh_sess.id)
	defer delete(fresh_id)
	destroy_upload_session(&fresh_sess)

	cleanup_stale_uploads(staging_dir)

	old_dir := upload_session_dir(staging_dir, old_id)
	defer delete(old_dir)
	fresh_dir := upload_session_dir(staging_dir, fresh_id)
	defer delete(fresh_dir)

	testing.expect(t, !os.exists(old_dir))
	testing.expect(t, os.exists(fresh_dir))
	_ = fmt.tprintf("")
}

build_test_no_cover_epub_bytes :: proc(t: ^testing.T, title: string, author: string, allocator := context.allocator) -> []u8 {
	tmp_path := fmt.tprintf(".test_nocover_%s.epub", sanitize_fs_name(title, "book", context.temp_allocator))
	_ = os.remove(tmp_path)
	defer os.remove(tmp_path)

	container_xml :: `<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>`

	opf_xml := fmt.tprintf(`<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="uid">urn:uuid:test-no-cover</dc:identifier>
    <dc:title>%s</dc:title>
    <dc:creator>%s</dc:creator>
    <dc:language>en</dc:language>
  </metadata>
  <manifest>
    <item id="ch1" href="Text/ch1.xhtml" media-type="application/xhtml+xml"/>
    <item id="img1" href="Images/illust_01.png" media-type="image/png"/>
    <item id="img2" href="Images/illust_02.jpg" media-type="image/jpeg"/>
  </manifest>
  <spine>
    <itemref idref="ch1"/>
  </spine>
</package>`, title, author)

	ch1_xhtml :: `<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>Ch 1</title></head><body><p>Hello world</p></body></html>`

	png_stub := [?]u8{0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A, 0x01, 0x02}
	jpg_stub := [?]u8{0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 'J', 'F', 'I', 'F'}
	extra_png := [?]u8{0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A, 0x09, 0x09}

	f, f_err := os.open(tmp_path, os.O_RDWR | os.O_CREATE | os.O_TRUNC)
	testing.expect_value(t, f_err, nil)
	zw: zip.Writer
	testing.expect_value(t, zip.create_from_stream(&zw, os.to_stream(f)), nil)
	testing.expect_value(t, zip.write_entry(&zw, "mimetype", transmute([]u8)string("application/epub+zip")), nil)
	testing.expect_value(t, zip.write_entry(&zw, "META-INF/container.xml", transmute([]u8)string(container_xml)), nil)
	testing.expect_value(t, zip.write_entry(&zw, "OEBPS/content.opf", transmute([]u8)opf_xml), nil)
	testing.expect_value(t, zip.write_entry(&zw, "OEBPS/Text/ch1.xhtml", transmute([]u8)string(ch1_xhtml)), nil)
	testing.expect_value(t, zip.write_entry(&zw, "OEBPS/Images/illust_01.png", png_stub[:]), nil)
	testing.expect_value(t, zip.write_entry(&zw, "OEBPS/Images/illust_02.jpg", jpg_stub[:]), nil)
	testing.expect_value(t, zip.write_entry(&zw, "OEBPS/Extras/bonus.png", extra_png[:]), nil)
	testing.expect_value(t, zip.write_entry(&zw, "__MACOSX/OEBPS/Images/._illust_01.png", png_stub[:]), nil)
	testing.expect_value(t, zip.commit(&zw), nil)
	zip.close_writer(&zw)
	testing.expect_value(t, os.close(f), nil)

	bytes, r_err := os.read_entire_file_from_path(tmp_path, allocator)
	testing.expect_value(t, r_err, nil)
	return bytes
}

@(test)
test_no_cover_epub_images_and_title_author_cover :: proc(t: ^testing.T) {
	root := ".test_nocover_root"
	lib_dir := ".test_nocover_root/library"
	covers_dir := ".test_nocover_root/covers"
	staging_dir := ".test_nocover_root/.novella_uploads"

	_ = os.remove_all(root)
	defer os.remove_all(root)
	testing.expect_value(t, os.make_directory_all(lib_dir), nil)

	epub_bytes := build_test_no_cover_epub_bytes(t, "No Cover Story", "Jane Doe")
	defer delete(epub_bytes)

	svg := generate_title_author_cover_svg("Sword & Shield <Vol 1>", "Jane Doe")
	defer delete(svg)
	testing.expect(t, strings.contains(svg, "<svg"))
	testing.expect(t, strings.contains(svg, "Sword &amp; Shield"))
	testing.expect(t, strings.contains(svg, "&lt;Vol 1&gt;"))
	testing.expect(t, strings.contains(svg, "Jane Doe"))
	testing.expect(t, !strings.contains(svg, "<Vol 1>"))

	svg_no_author := generate_title_author_cover_svg("Solo Title", "")
	defer delete(svg_no_author)
	testing.expect(t, strings.contains(svg_no_author, "Solo Title"))

	db, db_err := sqlite3.open(":memory:")
	testing.expect_value(t, db_err, nil)
	defer sqlite3.close(db)
	testing.expect_value(t, init_db(db), nil)

	sess, c_err := create_upload_session(staging_dir)
	testing.expect_value(t, c_err, nil)
	uid := strings.clone(sess.id)
	defer delete(uid)
	destroy_upload_session(&sess)

	tmp_epub := ".test_nocover_root/vol1.epub"
	testing.expect_value(t, os.write_entire_file(tmp_epub, epub_bytes), nil)
	sv, sv_ok, sv_err := stage_single_epub_file(staging_dir, uid, tmp_epub, "Vol 1.epub", i64(len(epub_bytes)))
	testing.expect_value(t, sv_err, nil)
	testing.expect_value(t, sv_ok, true)
	testing.expect_value(t, sv.cover_file, "")
	testing.expect_value(t, sv.author, "Jane Doe")
	defer destroy_staged_volume(sv)

	sess_dir := upload_session_dir(staging_dir, uid)
	defer delete(sess_dir)
	staged_epub_path := fmt.tprintf("%s/files/%s.epub", sess_dir, sv.id)
	imgs, img_err := list_epub_images(staged_epub_path)
	testing.expect_value(t, img_err, nil)
	defer destroy_epub_image_entries(imgs)
	testing.expect_value(t, len(imgs), 3)
	testing.expect_value(t, imgs[0].path, "OEBPS/Images/illust_01.png")
	testing.expect_value(t, imgs[1].path, "OEBPS/Images/illust_02.jpg")
	testing.expect_value(t, imgs[2].path, "OEBPS/Extras/bonus.png")

	sv_arr := [1]Staged_Volume{sv}
	merged, _, m_err := merge_staged_volumes_into_session(staging_dir, uid, sv_arr[:], "No Cover Story")
	testing.expect_value(t, m_err, nil)
	destroy_upload_session(&merged)

	pub_vols := [1]Publish_Volume_Input{
		{
			id               = sv.id,
			display_name     = "Vol 1",
			cover_mode       = "epub_image",
			cover_image_path = "OEBPS/Images/illust_01.png",
		},
	}
	pub_res, pub_err := publish_upload_session(db, lib_dir, covers_dir, staging_dir, uid, Publish_Upload_Input{
		series_name      = "No Cover Story",
		is_private       = true,
		cover_mode       = "epub_image",
		cover_ref        = sv.id,
		cover_image_path = "OEBPS/Images/illust_02.jpg",
		volumes          = pub_vols[:],
	})
	testing.expect_value(t, pub_err, nil)
	testing.expect_value(t, pub_res.error_msg, "")
	testing.expect(t, pub_res.series_id > 0)

	loaded, found, l_err := get_series(db, pub_res.series_id)
	testing.expect_value(t, l_err, nil)
	testing.expect_value(t, found, true)
	testing.expect_value(t, loaded.cover_mode, "epub_image")
	testing.expect(t, strings.has_suffix(loaded.cover_path, ".jpg"))
	testing.expect(t, os.exists(loaded.cover_path))
	testing.expect_value(t, len(loaded.volumes), 1)
	testing.expect(t, strings.has_suffix(loaded.volumes[0].cover_path, ".png"))
	testing.expect(t, os.exists(loaded.volumes[0].cover_path))
	vol_id := loaded.volumes[0].id
	old_series_cover := strings.clone(loaded.cover_path)
	defer delete(old_series_cover)
	old_vol_cover := strings.clone(loaded.volumes[0].cover_path)
	defer delete(old_vol_cover)
	destroy_series(loaded)

	edit_vols := [1]Edit_Volume_Input{
		{
			kind         = "existing",
			id           = vol_id,
			display_name = "Vol 1 Revised",
			cover_mode   = "title_author",
			cover_author = "J. Doe",
		},
	}
	edit_res, edit_err := save_series_edits(db, lib_dir, covers_dir, staging_dir, pub_res.series_id, Edit_Series_Input{
		series_name  = "No Cover Story: Revised",
		is_private   = false,
		cover_mode   = "title_author",
		cover_author = "J. Doe",
		volumes      = edit_vols[:],
	})
	testing.expect_value(t, edit_err, nil)
	testing.expect_value(t, edit_res.found, true)
	testing.expect_value(t, edit_res.error_msg, "")

	testing.expect(t, !os.exists(old_series_cover))
	testing.expect(t, !os.exists(old_vol_cover))

	after, a_found, a_err := get_series(db, pub_res.series_id)
	testing.expect_value(t, a_err, nil)
	testing.expect_value(t, a_found, true)
	testing.expect_value(t, after.cover_mode, "title_author")
	testing.expect_value(t, after.cover_author, "J. Doe")
	testing.expect(t, strings.has_suffix(after.cover_path, ".svg"))
	testing.expect(t, os.exists(after.cover_path))
	testing.expect(t, strings.has_suffix(after.volumes[0].cover_path, ".svg"))
	testing.expect(t, os.exists(after.volumes[0].cover_path))

	series_svg_bytes, sr_err := os.read_entire_file_from_path(after.cover_path, context.allocator)
	testing.expect_value(t, sr_err, nil)
	defer delete(series_svg_bytes)
	testing.expect(t, strings.contains(string(series_svg_bytes), "No Cover Story:"))
	testing.expect(t, strings.contains(string(series_svg_bytes), "Revised"))
	testing.expect(t, strings.contains(string(series_svg_bytes), "J. Doe"))
	destroy_series(after)

	added_rescan, rescan_err := scan_library(db, lib_dir, covers_dir)
	testing.expect_value(t, rescan_err, nil)
	testing.expect_value(t, added_rescan, 0)
}
