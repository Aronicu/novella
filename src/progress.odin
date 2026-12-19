package main

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:time"
import "../sqlite3"

Progress_Error :: union {
	sqlite3.Error,
	runtime.Allocator_Error,
}

Chapter_Key :: struct {
	volume_id: i64,
	chapter:   i64,
}

Chapter_Progress :: struct {
	volume_id:     i64,
	chapter:       i64,
	chapter_label: string,
	paragraph_id:  string,
	completed:     bool,
	updated_at:    i64,
}

History_Entry :: struct {
	series_id:     i64,
	series_name:   string,
	series_cover:  string,
	volume_id:     i64,
	volume_name:   string,
	volume_cover:  string,
	chapter:       i64,
	chapter_label: string,
	paragraph_id:  string,
	completed:     bool,
	updated_at:    i64,
}

destroy_chapter_progress :: proc(p: Chapter_Progress, allocator := context.allocator) {
	delete(p.chapter_label, allocator)
	delete(p.paragraph_id, allocator)
}

destroy_chapter_progress_list :: proc(items: []Chapter_Progress, allocator := context.allocator) {
	for item in items {
		destroy_chapter_progress(item, allocator)
	}
	delete(items, allocator)
}

destroy_history_entry :: proc(h: History_Entry, allocator := context.allocator) {
	delete(h.series_name, allocator)
	delete(h.series_cover, allocator)
	delete(h.volume_name, allocator)
	delete(h.volume_cover, allocator)
	delete(h.chapter_label, allocator)
	delete(h.paragraph_id, allocator)
}

destroy_history_list :: proc(items: []History_Entry, allocator := context.allocator) {
	for item in items {
		destroy_history_entry(item, allocator)
	}
	delete(items, allocator)
}

is_valid_paragraph_id :: proc(raw: string) -> bool {
	if len(raw) == 0 {
		return true
	}
	if len(raw) > 128 {
		return false
	}
	for i := 0; i < len(raw); i += 1 {
		b := raw[i]
		is_alpha := (b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z')
		is_digit := b >= '0' && b <= '9'
		is_punct := b == '.' || b == '_' || b == ':' || b == '-'
		if !is_alpha && !is_digit && !is_punct {
			return false
		}
	}
	return true
}

format_progress_href :: proc(
	volume_id: i64,
	chapter: int,
	fallback_fragment: string,
	paragraph_id: string,
	completed: bool,
	allocator := context.temp_allocator,
) -> string {
	if !completed && len(paragraph_id) > 0 {
		return format_chapter_href(volume_id, chapter, paragraph_id, allocator)
	}
	return format_chapter_href(volume_id, chapter, fallback_fragment, allocator)
}

format_timestamp_utc :: proc(unix_secs: i64, allocator := context.temp_allocator) -> string {
	t := time.unix(unix_secs, 0)
	y, m, d := time.date(t)
	h, min, _ := time.clock(t)
	return fmt.aprintf("%04d-%02d-%02d %02d:%02d UTC", y, int(m), d, h, min, allocator = allocator)
}

touch_chapter_progress :: proc(
	db: ^sqlite3.Sqlite3,
	user_id: i64,
	volume_id: i64,
	chapter: i64,
	chapter_label: string,
) -> Progress_Error {
	now := time.to_unix_seconds(time.now())
	if err := sqlite3.exec(
		db,
		`INSERT INTO user_progress (user_id, volume_id, chapter, chapter_label, paragraph_id, completed, updated_at)
		VALUES (?1, ?2, ?3, ?4, '', 0, ?5)
		ON CONFLICT(user_id, volume_id, chapter) DO UPDATE SET
			chapter_label = CASE WHEN excluded.chapter_label != '' THEN excluded.chapter_label ELSE user_progress.chapter_label END,
			updated_at = excluded.updated_at;`,
		user_id,
		volume_id,
		chapter,
		chapter_label,
		now,
	); err != nil {
		return err
	}
	return nil
}

save_chapter_progress :: proc(
	db: ^sqlite3.Sqlite3,
	user_id: i64,
	volume_id: i64,
	chapter: i64,
	chapter_label: string,
	paragraph_id: string,
	completed: bool,
) -> Progress_Error {
	now := time.to_unix_seconds(time.now())
	completed_int := i64(1) if completed else i64(0)
	if err := sqlite3.exec(
		db,
		`INSERT INTO user_progress (user_id, volume_id, chapter, chapter_label, paragraph_id, completed, updated_at)
		VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)
		ON CONFLICT(user_id, volume_id, chapter) DO UPDATE SET
			chapter_label = CASE WHEN excluded.chapter_label != '' THEN excluded.chapter_label ELSE user_progress.chapter_label END,
			paragraph_id = excluded.paragraph_id,
			completed = CASE WHEN excluded.completed = 1 THEN 1 ELSE user_progress.completed END,
			updated_at = excluded.updated_at;`,
		user_id,
		volume_id,
		chapter,
		chapter_label,
		paragraph_id,
		completed_int,
		now,
	); err != nil {
		return err
	}
	return nil
}

get_chapter_progress :: proc(
	db: ^sqlite3.Sqlite3,
	user_id: i64,
	volume_id: i64,
	chapter: i64,
	allocator := context.allocator,
) -> (progress: Chapter_Progress, found: bool, err: Progress_Error) {
	p, ok, q_err := sqlite3.query_one(
		db,
		Chapter_Progress,
		"SELECT volume_id, chapter, chapter_label, paragraph_id, completed, updated_at FROM user_progress WHERE user_id = ?1 AND volume_id = ?2 AND chapter = ?3;",
		user_id,
		volume_id,
		chapter,
		allocator = allocator,
	)
	if q_err != nil {
		return {}, false, q_err
	}
	if !ok {
		return {}, false, nil
	}
	return p, true, nil
}

toggle_chapter_completed :: proc(
	db: ^sqlite3.Sqlite3,
	user_id: i64,
	volume_id: i64,
	chapter: i64,
	chapter_label: string,
	allocator := context.temp_allocator,
) -> (progress: Chapter_Progress, err: Progress_Error) {
	existing, found, g_err := get_chapter_progress(db, user_id, volume_id, chapter, context.allocator)
	if g_err != nil {
		return {}, g_err
	}
	defer if found {
		destroy_chapter_progress(existing, context.allocator)
	}

	now := time.to_unix_seconds(time.now())

	if found && existing.completed {
		if len(existing.paragraph_id) == 0 {
			if del_err := sqlite3.exec(
				db,
				"DELETE FROM user_progress WHERE user_id = ?1 AND volume_id = ?2 AND chapter = ?3;",
				user_id,
				volume_id,
				chapter,
			); del_err != nil {
				return {}, del_err
			}
			label_clone, l_err := strings.clone(chapter_label, allocator)
			if l_err != nil {
				return {}, l_err
			}
			return Chapter_Progress{
				volume_id     = volume_id,
				chapter       = chapter,
				chapter_label = label_clone,
				paragraph_id  = "",
				completed     = false,
				updated_at    = 0,
			}, nil
		}

		if upd_err := sqlite3.exec(
			db,
			"UPDATE user_progress SET completed = 0, chapter_label = CASE WHEN ?4 != '' THEN ?4 ELSE chapter_label END, updated_at = ?5 WHERE user_id = ?1 AND volume_id = ?2 AND chapter = ?3;",
			user_id,
			volume_id,
			chapter,
			chapter_label,
			now,
		); upd_err != nil {
			return {}, upd_err
		}

		final_label := chapter_label if len(chapter_label) > 0 else existing.chapter_label
		label_clone, l_err := strings.clone(final_label, allocator)
		if l_err != nil {
			return {}, l_err
		}
		para_clone, p_err := strings.clone(existing.paragraph_id, allocator)
		if p_err != nil {
			delete(label_clone, allocator)
			return {}, p_err
		}
		return Chapter_Progress{
			volume_id     = volume_id,
			chapter       = chapter,
			chapter_label = label_clone,
			paragraph_id  = para_clone,
			completed     = false,
			updated_at    = now,
		}, nil
	}

	existing_para := existing.paragraph_id if found else ""
	final_label := chapter_label if len(chapter_label) > 0 else (existing.chapter_label if found else "")

	if ins_err := sqlite3.exec(
		db,
		`INSERT INTO user_progress (user_id, volume_id, chapter, chapter_label, paragraph_id, completed, updated_at)
		VALUES (?1, ?2, ?3, ?4, ?5, 1, ?6)
		ON CONFLICT(user_id, volume_id, chapter) DO UPDATE SET
			chapter_label = CASE WHEN excluded.chapter_label != '' THEN excluded.chapter_label ELSE user_progress.chapter_label END,
			completed = 1,
			updated_at = excluded.updated_at;`,
		user_id,
		volume_id,
		chapter,
		final_label,
		existing_para,
		now,
	); ins_err != nil {
		return {}, ins_err
	}

	label_clone, l_err := strings.clone(final_label, allocator)
	if l_err != nil {
		return {}, l_err
	}
	para_clone, p_err := strings.clone(existing_para, allocator)
	if p_err != nil {
		delete(label_clone, allocator)
		return {}, p_err
	}
	return Chapter_Progress{
		volume_id     = volume_id,
		chapter       = chapter,
		chapter_label = label_clone,
		paragraph_id  = para_clone,
		completed     = true,
		updated_at    = now,
	}, nil
}

list_series_progress :: proc(
	db: ^sqlite3.Sqlite3,
	user_id: i64,
	series_id: i64,
	allocator := context.allocator,
) -> (items: []Chapter_Progress, err: Progress_Error) {
	rows, q_err := sqlite3.query_all(
		db,
		Chapter_Progress,
		`SELECT p.volume_id, p.chapter, p.chapter_label, p.paragraph_id, p.completed, p.updated_at
		FROM user_progress p
		JOIN volumes v ON v.id = p.volume_id
		WHERE p.user_id = ?1 AND v.series_id = ?2
		ORDER BY p.updated_at DESC, p.volume_id DESC, p.chapter DESC;`,
		user_id,
		series_id,
		allocator = allocator,
	)
	if q_err != nil {
		return nil, q_err
	}
	return rows, nil
}

list_reading_history :: proc(
	db: ^sqlite3.Sqlite3,
	user_id: i64,
	limit: i64 = 100,
	allocator := context.allocator,
) -> (items: []History_Entry, err: Progress_Error) {
	rows, q_err := sqlite3.query_all(
		db,
		History_Entry,
		`SELECT
			s.id AS series_id,
			s.name AS series_name,
			s.cover_path AS series_cover,
			v.id AS volume_id,
			v.name AS volume_name,
			v.cover_path AS volume_cover,
			p.chapter,
			p.chapter_label,
			p.paragraph_id,
			p.completed,
			p.updated_at
		FROM user_progress p
		JOIN volumes v ON v.id = p.volume_id
		JOIN series s ON s.id = v.series_id
		WHERE p.user_id = ?1
		ORDER BY p.updated_at DESC, p.volume_id DESC, p.chapter DESC
		LIMIT ?2;`,
		user_id,
		limit,
		allocator = allocator,
	)
	if q_err != nil {
		return nil, q_err
	}
	return rows, nil
}

list_continue_reading :: proc(
	db: ^sqlite3.Sqlite3,
	user_id: i64,
	limit: i64 = 4,
	allocator := context.allocator,
) -> (items: []History_Entry, err: Progress_Error) {
	rows, q_err := sqlite3.query_all(
		db,
		History_Entry,
		`SELECT
			s.id AS series_id,
			s.name AS series_name,
			s.cover_path AS series_cover,
			v.id AS volume_id,
			v.name AS volume_name,
			v.cover_path AS volume_cover,
			p.chapter,
			p.chapter_label,
			p.paragraph_id,
			p.completed,
			p.updated_at
		FROM user_progress p
		JOIN volumes v ON v.id = p.volume_id
		JOIN series s ON s.id = v.series_id
		WHERE p.user_id = ?1
			AND NOT EXISTS (
				SELECT 1
				FROM user_progress p2
				JOIN volumes v2 ON v2.id = p2.volume_id
				WHERE p2.user_id = p.user_id
					AND v2.series_id = s.id
					AND (
						p2.updated_at > p.updated_at
						OR (p2.updated_at = p.updated_at AND p2.volume_id > p.volume_id)
						OR (p2.updated_at = p.updated_at AND p2.volume_id = p.volume_id AND p2.chapter > p.chapter)
					)
			)
		ORDER BY p.updated_at DESC, p.volume_id DESC, p.chapter DESC
		LIMIT ?2;`,
		user_id,
		limit,
		allocator = allocator,
	)
	if q_err != nil {
		return nil, q_err
	}
	return rows, nil
}
