package main

import "base:runtime"
import "core:crypto"
import "core:encoding/hex"
import "core:fmt"
import "core:log"
import "core:os"
import "core:slice"
import "core:strings"
import "epub"
import "sqlite3"

Scan_Error :: union {
	sqlite3.Error,
	epub.Error,
	os.Error,
	runtime.Allocator_Error,
}

Volume :: struct {
	id:         i64,
	series_id:  i64,
	name:       string,
	author:     string,
	epub_path:  string,
	cover_path: string,
}

Volume_Detail :: struct {
	id:          i64,
	series_id:   i64,
	series_name: string,
	is_private:  bool,
	name:        string,
	author:      string,
	epub_path:   string,
	cover_path:  string,
}

Series :: struct {
	id:           i64,
	name:         string,
	author:       string,
	cover_path:   string,
	is_private:   bool,
	volume_count: i64,
	heart_count:  i64,
	hearted:      bool,
	volumes:      []Volume `sqlite:"-"`,
}

ensure_column :: proc(db: ^sqlite3.Sqlite3, table: string, column: string, definition: string) -> Scan_Error {
	Column_Info :: struct {
		name: string,
	}

	pragma_sql := fmt.aprintf("PRAGMA table_info(%s);", table)
	defer delete(pragma_sql)

	cols, q_err := sqlite3.query_all(db, Column_Info, pragma_sql)
	if q_err != nil {
		return q_err
	}
	defer {
		for col in cols {
			delete(col.name)
		}
		delete(cols)
	}

	for col in cols {
		if col.name == column {
			return nil
		}
	}

	alter_sql := fmt.aprintf("ALTER TABLE %s ADD COLUMN %s %s;", table, column, definition)
	defer delete(alter_sql)

	if exec_err := sqlite3.exec(db, alter_sql); exec_err != nil {
		return exec_err
	}
	return nil
}

init_db :: proc(db: ^sqlite3.Sqlite3) -> Scan_Error {
	err := sqlite3.exec(db, `
		PRAGMA foreign_keys = ON;
		CREATE TABLE IF NOT EXISTS series (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			name TEXT NOT NULL UNIQUE,
			author TEXT NOT NULL DEFAULT '',
			cover_path TEXT NOT NULL DEFAULT '',
			is_private INTEGER NOT NULL DEFAULT 0
		);
		CREATE TABLE IF NOT EXISTS volumes (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			series_id INTEGER NOT NULL,
			name TEXT NOT NULL,
			author TEXT NOT NULL DEFAULT '',
			epub_path TEXT NOT NULL UNIQUE,
			cover_path TEXT NOT NULL DEFAULT '',
			FOREIGN KEY (series_id) REFERENCES series(id) ON DELETE CASCADE
		);
		CREATE INDEX IF NOT EXISTS idx_volumes_series_name ON volumes(series_id, name ASC);
		CREATE TABLE IF NOT EXISTS users (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			email TEXT NOT NULL UNIQUE COLLATE NOCASE,
			username TEXT NOT NULL UNIQUE COLLATE NOCASE,
			password_hash TEXT NOT NULL,
			is_admin INTEGER NOT NULL DEFAULT 0,
			created_at INTEGER NOT NULL
		);
		CREATE TABLE IF NOT EXISTS sessions (
			token TEXT PRIMARY KEY,
			user_id INTEGER NOT NULL,
			created_at INTEGER NOT NULL,
			expires_at INTEGER NOT NULL,
			FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
		);
		CREATE INDEX IF NOT EXISTS idx_sessions_user_id ON sessions(user_id);
		CREATE TABLE IF NOT EXISTS user_hearts (
			user_id INTEGER NOT NULL,
			series_id INTEGER NOT NULL,
			created_at INTEGER NOT NULL,
			PRIMARY KEY (user_id, series_id),
			FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE,
			FOREIGN KEY (series_id) REFERENCES series(id) ON DELETE CASCADE
		);
		CREATE INDEX IF NOT EXISTS idx_user_hearts_series ON user_hearts(series_id);
		CREATE TABLE IF NOT EXISTS user_progress (
			user_id INTEGER NOT NULL,
			volume_id INTEGER NOT NULL,
			chapter INTEGER NOT NULL,
			chapter_label TEXT NOT NULL DEFAULT '',
			paragraph_id TEXT NOT NULL DEFAULT '',
			completed INTEGER NOT NULL DEFAULT 0,
			updated_at INTEGER NOT NULL,
			PRIMARY KEY (user_id, volume_id, chapter),
			FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE,
			FOREIGN KEY (volume_id) REFERENCES volumes(id) ON DELETE CASCADE
		);
		CREATE INDEX IF NOT EXISTS idx_user_progress_user_updated ON user_progress(user_id, updated_at DESC);
		CREATE INDEX IF NOT EXISTS idx_user_progress_user_volume ON user_progress(user_id, volume_id);
		CREATE TABLE IF NOT EXISTS settings (
			key TEXT PRIMARY KEY,
			value TEXT NOT NULL
		);
	`)
	if err != nil {
		return err
	}
	if col_err := ensure_column(db, "series", "author", "TEXT NOT NULL DEFAULT ''"); col_err != nil {
		return col_err
	}
	if col_err := ensure_column(db, "series", "is_private", "INTEGER NOT NULL DEFAULT 0"); col_err != nil {
		return col_err
	}
	if col_err := ensure_column(db, "volumes", "author", "TEXT NOT NULL DEFAULT ''"); col_err != nil {
		return col_err
	}
	return nil
}

is_epub_file :: proc(name: string) -> bool {
	return strings.equal_fold(os.ext(name), ".epub")
}

cover_extension :: proc(media_type: string, data: []u8, item_path: string) -> string {
	if strings.equal_fold(media_type, "image/png") {
		return ".png"
	}
	if strings.equal_fold(media_type, "image/jpeg") || strings.equal_fold(media_type, "image/jpg") {
		return ".jpg"
	}
	if strings.equal_fold(media_type, "image/webp") {
		return ".webp"
	}
	if strings.equal_fold(media_type, "image/gif") {
		return ".gif"
	}
	if strings.equal_fold(media_type, "image/svg+xml") {
		return ".svg"
	}

	if len(data) >= 8 && data[0] == 0x89 && data[1] == 'P' && data[2] == 'N' && data[3] == 'G' {
		return ".png"
	}
	if len(data) >= 3 && data[0] == 0xFF && data[1] == 0xD8 && data[2] == 0xFF {
		return ".jpg"
	}
	if len(data) >= 4 && data[0] == 'G' && data[1] == 'I' && data[2] == 'F' && data[3] == '8' {
		return ".gif"
	}
	if len(data) >= 12 && string(data[0:4]) == "RIFF" && string(data[8:12]) == "WEBP" {
		return ".webp"
	}

	item_ext := os.ext(item_path)
	if strings.equal_fold(item_ext, ".png") {
		return ".png"
	}
	if strings.equal_fold(item_ext, ".jpg") || strings.equal_fold(item_ext, ".jpeg") {
		return ".jpg"
	}
	if strings.equal_fold(item_ext, ".webp") {
		return ".webp"
	}
	if strings.equal_fold(item_ext, ".gif") {
		return ".gif"
	}
	if strings.equal_fold(item_ext, ".svg") {
		return ".svg"
	}

	return ".jpg"
}

extract_author :: proc(book: ^epub.Book, allocator := context.allocator) -> string {
	names := make([dynamic]string, context.allocator)
	defer delete(names)

	for pass in 0 ..< 3 {
		for c in book.metadata.creators {
			trimmed := strings.trim_space(c.name)
			if len(trimmed) == 0 {
				continue
			}
			match := false
			switch pass {
			case 0:
				match = strings.equal_fold(c.role, "aut")
			case 1:
				match = len(c.role) == 0
			case 2:
				match = true
			}
			if !match {
				continue
			}
			duplicate := false
			for existing in names {
				if existing == trimmed {
					duplicate = true
					break
				}
			}
			if !duplicate {
				append(&names, trimmed)
			}
		}
		if len(names) > 0 {
			break
		}
	}

	if len(names) == 0 {
		return ""
	}
	return strings.join(names[:], ", ", allocator)
}

extract_epub_info :: proc(epub_path: string, covers_dir: string, allocator := context.allocator) -> (cover_path: string, author: string, ok: bool, err: Scan_Error) {
	book, open_err := epub.open(epub_path)
	if open_err != nil {
		return "", "", false, open_err
	}
	defer epub.close(&book)

	author = extract_author(&book, allocator)

	cover_data, media_type, cover_err := epub.read_cover(&book)
	if cover_err != nil {
		if e, is_epub := cover_err.(epub.Epub_Error); is_epub && e == .Cover_Not_Found {
			return "", author, true, nil
		}
		delete(author, allocator)
		return "", "", false, cover_err
	}
	defer delete(cover_data)

	if len(cover_data) == 0 {
		return "", author, true, nil
	}

	item_path := ""
	if item, has_item := epub.cover_item(&book); has_item {
		item_path = item.path
	} else {
		item_path = book.cover_archive_path
	}

	ext := cover_extension(media_type, cover_data, item_path)
	clean_covers_dir := strings.trim_right(covers_dir, "/\\")

	for {
		rand_buf: [16]u8
		crypto.rand_bytes(rand_buf[:])

		hex_bytes, hex_err := hex.encode(rand_buf[:], context.allocator)
		if hex_err != nil {
			delete(author, allocator)
			return "", "", false, hex_err
		}

		candidate := fmt.aprintf("%s/%s%s", clean_covers_dir, string(hex_bytes), ext, allocator = allocator)
		delete(hex_bytes)

		if os.exists(candidate) {
			delete(candidate, allocator)
			continue
		}

		write_err := os.write_entire_file(candidate, cover_data)
		if write_err != nil {
			delete(candidate, allocator)
			delete(author, allocator)
			return "", "", false, write_err
		}

		return candidate, author, true, nil
	}
}

upsert_series :: proc(db: ^sqlite3.Sqlite3, series_name: string) -> (series_id: i64, err: Scan_Error) {
	ins_err := sqlite3.exec(db, "INSERT OR IGNORE INTO series (name) VALUES (?1);", series_name)
	if ins_err != nil {
		return 0, ins_err
	}

	id, found, q_err := sqlite3.query_one(db, i64, "SELECT id FROM series WHERE name = ?1;", series_name)
	if q_err != nil {
		return 0, q_err
	}
	if !found {
		return 0, sqlite3.Error(sqlite3.Result_Code.NOTFOUND)
	}
	return id, nil
}

update_series_metadata :: proc(db: ^sqlite3.Sqlite3, series_id: i64) -> Scan_Error {
	latest_cover, found_cover, q_err := sqlite3.query_one(
		db,
		string,
		"SELECT cover_path FROM volumes WHERE series_id = ?1 AND cover_path != '' ORDER BY name DESC LIMIT 1;",
		series_id,
	)
	if q_err != nil {
		return q_err
	}
	defer delete(latest_cover)

	cover_val := latest_cover if found_cover else ""
	if u_err := sqlite3.exec(db, "UPDATE series SET cover_path = ?1 WHERE id = ?2;", cover_val, series_id); u_err != nil {
		return u_err
	}

	latest_author, found_author, a_err := sqlite3.query_one(
		db,
		string,
		"SELECT author FROM volumes WHERE series_id = ?1 AND author != '' ORDER BY name DESC LIMIT 1;",
		series_id,
	)
	if a_err != nil {
		return a_err
	}
	defer delete(latest_author)

	author_val := latest_author if found_author else ""
	if u_err := sqlite3.exec(db, "UPDATE series SET author = ?1 WHERE id = ?2;", author_val, series_id); u_err != nil {
		return u_err
	}

	return nil
}

index_volume :: proc(db: ^sqlite3.Sqlite3, series_id: i64, vol_name: string, epub_path: string, covers_dir: string) -> (added: bool, err: Scan_Error) {
	Existing_Row :: struct {
		id:         i64,
		cover_path: string,
	}
	existing, exists, q_err := sqlite3.query_one(db, Existing_Row, "SELECT id, cover_path FROM volumes WHERE epub_path = ?1;", epub_path)
	if q_err != nil {
		return false, q_err
	}
	if exists {
		defer delete(existing.cover_path)
		if len(existing.cover_path) > 0 && os.exists(existing.cover_path) {
			return false, nil
		}
		cover_path, author, ok, cov_err := extract_epub_info(epub_path, covers_dir)
		if cov_err != nil || !ok {
			log.warnf("skipping cover refresh for %s: %v", epub_path, cov_err)
			return false, nil
		}
		defer delete(cover_path)
		defer delete(author)
		if len(cover_path) > 0 {
			if u_err := sqlite3.exec(db, "UPDATE volumes SET cover_path = ?1 WHERE id = ?2;", cover_path, existing.id); u_err != nil {
				_ = os.remove(cover_path)
				return false, u_err
			}
		}
		return false, nil
	}

	cover_path, author, ok, cov_err := extract_epub_info(epub_path, covers_dir)
	if cov_err != nil || !ok {
		log.warnf("skipping %s: %v", epub_path, cov_err)
		return false, nil
	}
	defer delete(cover_path)
	defer delete(author)

	ins_err := sqlite3.exec(
		db,
		"INSERT INTO volumes (series_id, name, author, epub_path, cover_path) VALUES (?1, ?2, ?3, ?4, ?5);",
		series_id,
		vol_name,
		author,
		epub_path,
		cover_path,
	)
	if ins_err != nil {
		if len(cover_path) > 0 {
			_ = os.remove(cover_path)
		}
		return false, ins_err
	}

	return true, nil
}

scan_series_dir :: proc(db: ^sqlite3.Sqlite3, clean_lib_dir: string, series_name: string, covers_dir: string) -> (added: int, err: Scan_Error) {
	series_dir := fmt.aprintf("%s/%s", clean_lib_dir, series_name)
	defer delete(series_dir)

	entries, read_err := os.read_all_directory_by_path(series_dir, context.allocator)
	if read_err != nil {
		return 0, read_err
	}
	defer os.file_info_slice_delete(entries, context.allocator)

	epub_files := make([dynamic]string, context.allocator)
	defer delete(epub_files)

	for fi in entries {
		if fi.type == .Regular && is_epub_file(fi.name) {
			append(&epub_files, fi.name)
		}
	}

	if len(epub_files) == 0 {
		return 0, nil
	}

	slice.sort_by(epub_files[:], proc(a, b: string) -> bool {
		return os.stem(a) < os.stem(b)
	})

	series_id, s_err := upsert_series(db, series_name)
	if s_err != nil {
		return 0, s_err
	}

	series_added := 0
	for filename in epub_files {
		vol_name := os.stem(filename)
		epub_path := fmt.aprintf("%s/%s/%s", clean_lib_dir, series_name, filename)
		was_added, vol_err := index_volume(db, series_id, vol_name, epub_path, covers_dir)
		delete(epub_path)
		if vol_err != nil {
			return series_added, vol_err
		}
		if was_added {
			series_added += 1
		}
	}

	if cov_err := update_series_metadata(db, series_id); cov_err != nil {
		return series_added, cov_err
	}

	return series_added, nil
}

scan_standalone_epub :: proc(db: ^sqlite3.Sqlite3, clean_lib_dir: string, filename: string, covers_dir: string) -> (added: int, err: Scan_Error) {
	vol_name := os.stem(filename)
	epub_path := fmt.aprintf("%s/%s", clean_lib_dir, filename)
	defer delete(epub_path)

	series_id, s_err := upsert_series(db, vol_name)
	if s_err != nil {
		return 0, s_err
	}

	was_added, vol_err := index_volume(db, series_id, vol_name, epub_path, covers_dir)
	if vol_err != nil {
		return 0, vol_err
	}

	if cov_err := update_series_metadata(db, series_id); cov_err != nil {
		return 1 if was_added else 0, cov_err
	}

	return 1 if was_added else 0, nil
}

destroy_found_epubs :: proc(found_epubs: ^map[string]struct{}) {
	for path in found_epubs {
		delete(path)
	}
	delete(found_epubs^)
}

collect_found_epubs :: proc(clean_lib_dir: string, entries: []os.File_Info) -> (found_epubs: map[string]struct{}, err: Scan_Error) {
	found_epubs = make(map[string]struct{}, context.allocator)
	for entry in entries {
		if entry.type == .Directory {
			series_dir := fmt.aprintf("%s/%s", clean_lib_dir, entry.name)
			sub_entries, read_err := os.read_all_directory_by_path(series_dir, context.allocator)
			delete(series_dir)
			if read_err != nil {
				destroy_found_epubs(&found_epubs)
				return nil, read_err
			}
			for fi in sub_entries {
				if fi.type == .Regular && is_epub_file(fi.name) {
					epub_path := fmt.aprintf("%s/%s/%s", clean_lib_dir, entry.name, fi.name)
					found_epubs[epub_path] = {}
				}
			}
			os.file_info_slice_delete(sub_entries, context.allocator)
		} else if entry.type == .Regular && is_epub_file(entry.name) {
			epub_path := fmt.aprintf("%s/%s", clean_lib_dir, entry.name)
			found_epubs[epub_path] = {}
		}
	}
	return found_epubs, nil
}

prune_removed_volumes :: proc(db: ^sqlite3.Sqlite3, found_epubs: map[string]struct{}) -> Scan_Error {
	Existing_Volume :: struct {
		id:         i64,
		epub_path:  string,
		cover_path: string,
	}

	existing_vols, q_err := sqlite3.query_all(
		db,
		Existing_Volume,
		"SELECT id, epub_path, cover_path FROM volumes;",
	)
	if q_err != nil {
		return q_err
	}
	defer {
		for v in existing_vols {
			delete(v.epub_path)
			delete(v.cover_path)
		}
		delete(existing_vols)
	}

	for v in existing_vols {
		if v.epub_path in found_epubs {
			continue
		}
		if del_err := sqlite3.exec(db, "DELETE FROM volumes WHERE id = ?1;", v.id); del_err != nil {
			return del_err
		}
		if len(v.cover_path) > 0 {
			_, still_used, c_err := sqlite3.query_one(
				db,
				i64,
				"SELECT id FROM volumes WHERE cover_path = ?1 LIMIT 1;",
				v.cover_path,
			)
			if c_err != nil {
				return c_err
			}
			if !still_used {
				_ = os.remove(v.cover_path)
			}
		}
	}

	return nil
}

scan_library :: proc(db: ^sqlite3.Sqlite3, library_dir := "library", covers_dir := "static/covers") -> (added: int, err: Scan_Error) {
	if init_err := init_db(db); init_err != nil {
		return 0, init_err
	}

	if mk_err := os.make_directory_all(covers_dir); mk_err != nil {
		return 0, mk_err
	}

	clean_lib_dir := strings.trim_right(library_dir, "/\\")
	entries, read_err := os.read_all_directory_by_path(library_dir, context.allocator)
	if read_err != nil {
		return 0, read_err
	}
	defer os.file_info_slice_delete(entries, context.allocator)

	found_epubs, collect_err := collect_found_epubs(clean_lib_dir, entries)
	if collect_err != nil {
		return 0, collect_err
	}
	defer destroy_found_epubs(&found_epubs)

	if prune_err := prune_removed_volumes(db, found_epubs); prune_err != nil {
		return 0, prune_err
	}

	slice.sort_by(entries, proc(a, b: os.File_Info) -> bool {
		return a.name < b.name
	})

	total_added := 0
	for entry in entries {
		if entry.type == .Directory {
			n, s_err := scan_series_dir(db, clean_lib_dir, entry.name, covers_dir)
			total_added += n
			if s_err != nil {
				return total_added, s_err
			}
		} else if entry.type == .Regular && is_epub_file(entry.name) {
			n, s_err := scan_standalone_epub(db, clean_lib_dir, entry.name, covers_dir)
			total_added += n
			if s_err != nil {
				return total_added, s_err
			}
		}
	}

	if clean_err := sqlite3.exec(
		db,
		"DELETE FROM series WHERE NOT EXISTS (SELECT 1 FROM volumes WHERE volumes.series_id = series.id);",
	); clean_err != nil {
		return total_added, clean_err
	}

	return total_added, nil
}

list_series_for_user :: proc(db: ^sqlite3.Sqlite3, user_id: i64, allocator := context.allocator) -> (series_list: []Series, err: Scan_Error) {
	series_rows, s_err := sqlite3.query_all(
		db,
		Series,
		`SELECT
			s.id,
			s.name,
			s.author,
			s.cover_path,
			s.is_private,
			(SELECT COUNT(*) FROM volumes v WHERE v.series_id = s.id) AS volume_count,
			(SELECT COUNT(*) FROM user_hearts uh WHERE uh.series_id = s.id) AS heart_count,
			EXISTS(SELECT 1 FROM user_hearts uh WHERE uh.series_id = s.id AND uh.user_id = ?1) AS hearted
		FROM series s
		WHERE (?1 > 0 OR s.is_private = 0)
		ORDER BY s.name ASC;`,
		user_id,
		allocator = allocator,
	)
	if s_err != nil {
		return nil, s_err
	}
	return series_rows, nil
}

list_series :: proc(db: ^sqlite3.Sqlite3, allocator := context.allocator) -> (series_list: []Series, err: Scan_Error) {
	series_rows, s_err := sqlite3.query_all(
		db,
		Series,
		`SELECT
			s.id,
			s.name,
			s.author,
			s.cover_path,
			s.is_private,
			(SELECT COUNT(*) FROM volumes v WHERE v.series_id = s.id) AS volume_count,
			(SELECT COUNT(*) FROM user_hearts uh WHERE uh.series_id = s.id) AS heart_count,
			0 AS hearted
		FROM series s
		ORDER BY s.name ASC;`,
		allocator = allocator,
	)
	if s_err != nil {
		return nil, s_err
	}
	return series_rows, nil
}

set_series_visibility :: proc(db: ^sqlite3.Sqlite3, series_id: i64, is_private: bool) -> (found: bool, err: Scan_Error) {
	_, exists, q_err := sqlite3.query_one(db, i64, "SELECT id FROM series WHERE id = ?1;", series_id)
	if q_err != nil {
		return false, q_err
	}
	if !exists {
		return false, nil
	}
	priv_val := i64(1) if is_private else i64(0)
	if u_err := sqlite3.exec(db, "UPDATE series SET is_private = ?1 WHERE id = ?2;", priv_val, series_id); u_err != nil {
		return true, u_err
	}
	return true, nil
}

load_series :: proc(db: ^sqlite3.Sqlite3, allocator := context.allocator) -> (series_list: []Series, err: Scan_Error) {
	series_rows, s_err := list_series(db, allocator)
	if s_err != nil {
		return nil, s_err
	}

	for &s in series_rows {
		vols, v_err := sqlite3.query_all(
			db,
			Volume,
			"SELECT id, series_id, name, author, epub_path, cover_path FROM volumes WHERE series_id = ?1 ORDER BY name ASC;",
			s.id,
			allocator = allocator,
		)
		if v_err != nil {
			destroy_series_list(series_rows, allocator)
			return nil, v_err
		}
		s.volumes = vols
	}

	return series_rows, nil
}

get_series :: proc(db: ^sqlite3.Sqlite3, id: i64, allocator := context.allocator) -> (series: Series, found: bool, err: Scan_Error) {
	s, s_found, s_err := sqlite3.query_one(
		db,
		Series,
		"SELECT id, name, author, cover_path, is_private FROM series WHERE id = ?1;",
		id,
		allocator = allocator,
	)
	if s_err != nil {
		return {}, false, s_err
	}
	if !s_found {
		return {}, false, nil
	}

	vols, v_err := sqlite3.query_all(
		db,
		Volume,
		"SELECT id, series_id, name, author, epub_path, cover_path FROM volumes WHERE series_id = ?1 ORDER BY name ASC;",
		s.id,
		allocator = allocator,
	)
	if v_err != nil {
		destroy_series(s, allocator)
		return {}, false, v_err
	}

	s.volumes = vols
	s.volume_count = i64(len(vols))
	return s, true, nil
}

destroy_volume_detail :: proc(v: Volume_Detail, allocator := context.allocator) {
	delete(v.series_name, allocator)
	delete(v.name, allocator)
	delete(v.author, allocator)
	delete(v.epub_path, allocator)
	delete(v.cover_path, allocator)
}

get_volume_detail :: proc(db: ^sqlite3.Sqlite3, id: i64, allocator := context.allocator) -> (vol: Volume_Detail, found: bool, err: Scan_Error) {
	v, v_found, v_err := sqlite3.query_one(
		db,
		Volume_Detail,
		"SELECT v.id, v.series_id, s.name AS series_name, s.is_private, v.name, v.author, v.epub_path, v.cover_path FROM volumes v JOIN series s ON s.id = v.series_id WHERE v.id = ?1;",
		id,
		allocator = allocator,
	)
	if v_err != nil {
		return {}, false, v_err
	}
	if !v_found {
		return {}, false, nil
	}
	return v, true, nil
}

destroy_series :: proc(s: Series, allocator := context.allocator) {
	for v in s.volumes {
		delete(v.name, allocator)
		delete(v.author, allocator)
		delete(v.epub_path, allocator)
		delete(v.cover_path, allocator)
	}
	delete(s.volumes, allocator)
	delete(s.name, allocator)
	delete(s.author, allocator)
	delete(s.cover_path, allocator)
}

destroy_series_list :: proc(series_list: []Series, allocator := context.allocator) {
	for s in series_list {
		destroy_series(s, allocator)
	}
	delete(series_list, allocator)
}

clone_toc :: proc(entries: []epub.Toc_Entry, allocator := context.allocator) -> []epub.Toc_Entry {
	if len(entries) == 0 {
		return nil
	}
	out := make([]epub.Toc_Entry, len(entries), allocator)
	for e, i in entries {
		out[i] = epub.Toc_Entry{
			label      = strings.clone(e.label, allocator) if len(e.label) > 0 else "",
			href       = strings.clone(e.href, allocator) if len(e.href) > 0 else "",
			path       = strings.clone(e.path, allocator) if len(e.path) > 0 else "",
			fragment   = strings.clone(e.fragment, allocator) if len(e.fragment) > 0 else "",
			play_order = e.play_order,
			children   = clone_toc(e.children, allocator),
		}
	}
	return out
}

destroy_toc :: proc(entries: []epub.Toc_Entry, allocator := context.allocator) {
	if len(entries) == 0 {
		return
	}
	for e in entries {
		destroy_toc(e.children, allocator)
		delete(e.label, allocator)
		delete(e.href, allocator)
		delete(e.path, allocator)
		delete(e.fragment, allocator)
	}
	delete(entries, allocator)
}

load_volume_toc :: proc(epub_path: string, allocator := context.allocator) -> (toc: []epub.Toc_Entry, err: epub.Error) {
	book, open_err := epub.open(epub_path)
	if open_err != nil {
		return nil, open_err
	}
	defer epub.close(&book)
	if len(book.toc) > 0 {
		return clone_toc(book.toc, allocator), nil
	}
	entries := make([dynamic]epub.Toc_Entry, allocator)
	for _, i in book.spine {
		item, ok := epub.spine_manifest_item(&book, i)
		if !ok || len(item.path) == 0 {
			continue
		}
		append(&entries, epub.Toc_Entry{
			label = fmt.aprintf("Section %d", len(entries) + 1, allocator = allocator),
			path  = strings.clone(item.path, allocator),
		})
	}
	return entries[:], nil
}
