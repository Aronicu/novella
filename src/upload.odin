package main

import "base:runtime"
import "core:archive"
import _ "core:archive/zip"
import "core:crypto"
import "core:encoding/hex"
import "core:encoding/json"
import "core:fmt"
import "core:io"
import "core:log"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import "../epub"
import "../sqlite3"

Upload_Error :: union {
	Scan_Error,
	archive.Error,
	json.Marshal_Error,
	json.Unmarshal_Error,
	os.Error,
	io.Error,
	runtime.Allocator_Error,
}

Staged_Volume :: struct {
	id:           string `json:"id"`,
	filename:     string `json:"filename"`,
	display_name: string `json:"display_name"`,
	author:       string `json:"author"`,
	cover_file:   string `json:"cover_file"`,
	size:         i64    `json:"size"`,
}

Upload_Session :: struct {
	id:                string          `json:"id"`,
	series_id:         i64             `json:"series_id"`,
	series_name:       string          `json:"series_name"`,
	is_private:        bool            `json:"is_private"`,
	cover_mode:        string          `json:"cover_mode"`,
	cover_ref:         string          `json:"cover_ref"`,
	custom_cover_file: string          `json:"custom_cover_file"`,
	created_at:        i64             `json:"created_at"`,
	volumes:           []Staged_Volume `json:"volumes"`,
}

Publish_Volume_Input :: struct {
	id:               string `json:"id"`,
	display_name:     string `json:"display_name"`,
	cover_mode:       string `json:"cover_mode"`,
	cover_image_path: string `json:"cover_image_path"`,
	cover_file:       string `json:"cover_file"`,
	cover_author:     string `json:"cover_author"`,
}

Publish_Upload_Input :: struct {
	series_name:      string                 `json:"series_name"`,
	is_private:       bool                   `json:"is_private"`,
	cover_mode:       string                 `json:"cover_mode"`,
	cover_ref:        string                 `json:"cover_ref"`,
	cover_image_path: string                 `json:"cover_image_path"`,
	cover_author:     string                 `json:"cover_author"`,
	volumes:          []Publish_Volume_Input `json:"volumes"`,
}

Edit_Volume_Input :: struct {
	kind:             string `json:"kind"`,
	id:               i64    `json:"id"`,
	staged_id:        string `json:"staged_id"`,
	display_name:     string `json:"display_name"`,
	cover_mode:       string `json:"cover_mode"`,
	cover_image_path: string `json:"cover_image_path"`,
	cover_file:       string `json:"cover_file"`,
	cover_author:     string `json:"cover_author"`,
}

Edit_Series_Input :: struct {
	series_name:      string              `json:"series_name"`,
	is_private:       bool                `json:"is_private"`,
	cover_mode:       string              `json:"cover_mode"`,
	cover_ref:        string              `json:"cover_ref"`,
	cover_image_path: string              `json:"cover_image_path"`,
	cover_author:     string              `json:"cover_author"`,
	upload_id:        string              `json:"upload_id"`,
	volumes:          []Edit_Volume_Input `json:"volumes"`,
}

STALE_UPLOAD_MAX_AGE_SECS :: i64(24 * 60 * 60)

generate_hex_id :: proc(allocator := context.allocator) -> (string, runtime.Allocator_Error) {
	rand_buf: [16]u8
	crypto.rand_bytes(rand_buf[:])
	encoded, err := hex.encode(rand_buf[:], allocator)
	if err != nil {
		return "", err
	}
	return string(encoded), nil
}

is_valid_hex_id :: proc(s: string) -> bool {
	if len(s) != 32 {
		return false
	}
	for i := 0; i < len(s); i += 1 {
		c := s[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			return false
		}
	}
	return true
}

is_valid_cover_filename :: proc(name: string) -> bool {
	if len(name) == 0 || len(name) > 128 {
		return false
	}
	if strings.contains(name, "/") || strings.contains(name, "\\") || strings.contains(name, "..") {
		return false
	}
	ext := os.ext(name)
	if !strings.equal_fold(ext, ".jpg") &&
	   !strings.equal_fold(ext, ".jpeg") &&
	   !strings.equal_fold(ext, ".png") &&
	   !strings.equal_fold(ext, ".webp") &&
	   !strings.equal_fold(ext, ".gif") &&
	   !strings.equal_fold(ext, ".svg") {
		return false
	}
	for i := 0; i < len(name); i += 1 {
		c := name[i]
		ok := (c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '.' || c == '_' || c == '-'
		if !ok {
			return false
		}
	}
	return true
}

is_zip_file :: proc(name: string) -> bool {
	return strings.equal_fold(os.ext(name), ".zip")
}

is_windows_reserved_name :: proc(name: string) -> bool {
	upper := strings.to_upper(name, context.temp_allocator)
	if upper == "CON" || upper == "PRN" || upper == "AUX" || upper == "NUL" {
		return true
	}
	if len(upper) == 4 {
		prefix := upper[:3]
		last := upper[3]
		if (prefix == "COM" || prefix == "LPT") && last >= '1' && last <= '9' {
			return true
		}
	}
	return false
}

sanitize_fs_name :: proc(raw: string, fallback: string, allocator := context.allocator) -> string {
	sb := strings.builder_make(context.temp_allocator)
	prev_space := false
	for r in raw {
		if r < 32 || r == 127 {
			continue
		}
		if r == '<' || r == '>' || r == ':' || r == '"' || r == '/' || r == '\\' || r == '|' || r == '?' || r == '*' {
			if !prev_space && strings.builder_len(sb) > 0 {
				strings.write_byte(&sb, ' ')
				prev_space = true
			}
			continue
		}
		if r == ' ' || r == '\t' || r == '\r' || r == '\n' {
			if !prev_space && strings.builder_len(sb) > 0 {
				strings.write_byte(&sb, ' ')
				prev_space = true
			}
			continue
		}
		strings.write_rune(&sb, r)
		prev_space = false
	}

	cleaned := strings.trim_right(strings.trim_space(strings.to_string(sb)), ". ")
	if len(cleaned) == 0 {
		return strings.clone(fallback, allocator)
	}
	if is_windows_reserved_name(cleaned) {
		return fmt.aprintf("_%s", cleaned, allocator = allocator)
	}
	return strings.clone(cleaned, allocator)
}

unique_dir_name :: proc(library_dir: string, desired_name: string, allocator := context.allocator) -> string {
	clean_lib := strings.trim_right(library_dir, "/\\")
	base := sanitize_fs_name(desired_name, "Untitled Novel", context.temp_allocator)

	candidate := base
	suffix := 2
	for {
		full := fmt.tprintf("%s/%s", clean_lib, candidate)
		if !os.exists(full) {
			return strings.clone(candidate, allocator)
		}
		candidate = fmt.tprintf("%s (%d)", base, suffix)
		suffix += 1
	}
}

unique_epub_filename :: proc(series_dir: string, desired_filename: string, allocator := context.allocator) -> string {
	clean_dir := strings.trim_right(series_dir, "/\\")
	stem := os.stem(desired_filename)
	base := sanitize_fs_name(stem, "Volume", context.temp_allocator)

	candidate := fmt.tprintf("%s.epub", base)
	suffix := 2
	for {
		full := fmt.tprintf("%s/%s", clean_dir, candidate)
		if !os.exists(full) {
			return strings.clone(candidate, allocator)
		}
		candidate = fmt.tprintf("%s (%d).epub", base, suffix)
		suffix += 1
	}
}

staging_root_dir :: proc(library_dir: string, allocator := context.allocator) -> string {
	clean := strings.trim_right(library_dir, "/\\")
	last_sep := -1
	for i := len(clean) - 1; i >= 0; i -= 1 {
		if clean[i] == '/' || clean[i] == '\\' {
			last_sep = i
			break
		}
	}
	if last_sep < 0 {
		return strings.clone(".novella_uploads", allocator)
	}
	if last_sep == 0 {
		return strings.clone("/.novella_uploads", allocator)
	}
	parent := clean[:last_sep]
	return fmt.aprintf("%s/.novella_uploads", parent, allocator = allocator)
}

upload_session_dir :: proc(staging_root: string, upload_id: string, allocator := context.allocator) -> string {
	clean_root := strings.trim_right(staging_root, "/\\")
	return fmt.aprintf("%s/%s", clean_root, upload_id, allocator = allocator)
}

move_file_fast :: proc(src: string, dst: string) -> os.Error {
	if err := os.rename(src, dst); err == nil {
		return nil
	}

	in_file, open_err := os.open(src, os.O_RDONLY)
	if open_err != nil {
		return open_err
	}
	defer os.close(in_file)

	out_file, create_err := os.open(dst, os.O_WRONLY | os.O_CREATE | os.O_TRUNC)
	if create_err != nil {
		return create_err
	}

	buf := make([]u8, 256 * 1024)
	defer delete(buf)

	copy_err: os.Error = nil
	for {
		n, r_err := os.read(in_file, buf)
		if n > 0 {
			written := 0
			for written < n {
				w, w_err := os.write(out_file, buf[written:n])
				if w_err != nil {
					copy_err = w_err
					break
				}
				written += w
			}
			if copy_err != nil {
				break
			}
		}
		if r_err != nil {
			if r_err != .EOF {
				copy_err = r_err
			}
			break
		}
		if n == 0 {
			break
		}
	}

	close_err := os.close(out_file)
	if copy_err != nil {
		_ = os.remove(dst)
		return copy_err
	}
	if close_err != nil {
		_ = os.remove(dst)
		return close_err
	}
	_ = os.remove(src)
	return nil
}

destroy_staged_volume :: proc(v: Staged_Volume, allocator := context.allocator) {
	delete(v.id, allocator)
	delete(v.filename, allocator)
	delete(v.display_name, allocator)
	delete(v.author, allocator)
	delete(v.cover_file, allocator)
}

destroy_upload_session :: proc(sess: ^Upload_Session, allocator := context.allocator) {
	delete(sess.id, allocator)
	delete(sess.series_name, allocator)
	delete(sess.cover_mode, allocator)
	delete(sess.cover_ref, allocator)
	delete(sess.custom_cover_file, allocator)
	for v in sess.volumes {
		destroy_staged_volume(v, allocator)
	}
	delete(sess.volumes, allocator)
	sess^ = {}
}

save_upload_session :: proc(staging_root: string, sess: ^Upload_Session) -> Upload_Error {
	sess_dir := upload_session_dir(staging_root, sess.id, context.temp_allocator)

	data, m_err := json.marshal(sess^, allocator = context.temp_allocator)
	if m_err != nil {
		return m_err
	}

	meta_path := fmt.tprintf("%s/meta.json", sess_dir)
	tmp_path := fmt.tprintf("%s/meta.json.tmp", sess_dir)

	if w_err := os.write_entire_file(tmp_path, data); w_err != nil {
		return w_err
	}
	if r_err := os.rename(tmp_path, meta_path); r_err != nil {
		_ = os.remove(meta_path)
		if r2_err := os.rename(tmp_path, meta_path); r2_err != nil {
			_ = os.remove(tmp_path)
			return r2_err
		}
	}
	return nil
}

load_upload_session :: proc(staging_root: string, upload_id: string, allocator := context.allocator) -> (sess: Upload_Session, found: bool, err: Upload_Error) {
	if !is_valid_hex_id(upload_id) {
		return {}, false, nil
	}

	sess_dir := upload_session_dir(staging_root, upload_id, context.temp_allocator)
	meta_path := fmt.tprintf("%s/meta.json", sess_dir)

	if !os.exists(meta_path) {
		return {}, false, nil
	}

	data, r_err := os.read_entire_file_from_path(meta_path, context.temp_allocator)
	if r_err != nil {
		return {}, false, r_err
	}

	if u_err := json.unmarshal(data, &sess, allocator = allocator); u_err != nil {
		return {}, false, u_err
	}
	return sess, true, nil
}

create_upload_session :: proc(staging_root: string, series_id: i64 = 0, allocator := context.allocator) -> (sess: Upload_Session, err: Upload_Error) {
	if mk_err := ensure_dir_all(staging_root); mk_err != nil {
		return {}, mk_err
	}

	id_tmp, id_err := generate_hex_id(context.temp_allocator)
	if id_err != nil {
		return {}, id_err
	}

	sess_dir := upload_session_dir(staging_root, id_tmp, context.temp_allocator)
	files_dir := fmt.tprintf("%s/files", sess_dir)
	covers_dir := fmt.tprintf("%s/covers", sess_dir)

	if mk_err := ensure_dir_all(files_dir); mk_err != nil {
		return {}, mk_err
	}
	if mk_err := ensure_dir_all(covers_dir); mk_err != nil {
		_ = os.remove_all(sess_dir)
		return {}, mk_err
	}

	sess = Upload_Session{
		id          = strings.clone(id_tmp, allocator),
		series_id   = series_id,
		series_name = strings.clone("", allocator),
		is_private  = true,
		cover_mode  = strings.clone("latest", allocator),
		cover_ref   = strings.clone("", allocator),
		created_at  = time.to_unix_seconds(time.now()),
	}

	if s_err := save_upload_session(staging_root, &sess); s_err != nil {
		destroy_upload_session(&sess, allocator)
		_ = os.remove_all(sess_dir)
		return {}, s_err
	}

	return sess, nil
}

delete_upload_session :: proc(staging_root: string, upload_id: string) {
	if !is_valid_hex_id(upload_id) {
		return
	}
	sess_dir := upload_session_dir(staging_root, upload_id)
	defer delete(sess_dir)
	_ = os.remove_all(sess_dir)
}

cleanup_stale_uploads :: proc(staging_root: string, max_age_secs: i64 = STALE_UPLOAD_MAX_AGE_SECS) {
	if !os.exists(staging_root) {
		return
	}

	arena: mem.Dynamic_Arena
	mem.dynamic_arena_init(&arena)
	defer mem.dynamic_arena_destroy(&arena)
	arena_alloc := mem.dynamic_arena_allocator(&arena)

	entries, err := os.read_all_directory_by_path(staging_root, arena_alloc)
	if err != nil {
		return
	}

	iter_arena: mem.Dynamic_Arena
	mem.dynamic_arena_init(&iter_arena)
	defer mem.dynamic_arena_destroy(&iter_arena)
	iter_alloc := mem.dynamic_arena_allocator(&iter_arena)

	now_secs := time.to_unix_seconds(time.now())
	for fi in entries {
		if fi.type != .Directory {
			continue
		}
		if !is_valid_hex_id(fi.name) {
			continue
		}
		mem.dynamic_arena_reset(&iter_arena)
		created_at := time.to_unix_seconds(fi.modification_time)
		sess, found, load_err := load_upload_session(staging_root, fi.name, iter_alloc)
		if load_err == nil && found {
			if sess.created_at > 0 {
				created_at = sess.created_at
			}
		}
		if now_secs - created_at >= max_age_secs {
			delete_upload_session(staging_root, fi.name)
		}
	}
}

infer_series_name_from_volumes :: proc(vols: []Staged_Volume, allocator := context.allocator) -> string {
	if len(vols) == 0 {
		return strings.clone("", allocator)
	}
	if len(vols) == 1 {
		base := strip_volume_suffix(vols[0].display_name)
		if len(base) > 0 {
			return strings.clone(base, allocator)
		}
		return strings.clone(vols[0].display_name, allocator)
	}

	prefix := vols[0].display_name
	for i := 1; i < len(vols); i += 1 {
		cur := vols[i].display_name
		limit := min(len(prefix), len(cur))
		matched := 0
		for matched < limit && to_lower_ascii(prefix[matched]) == to_lower_ascii(cur[matched]) {
			matched += 1
		}
		prefix = prefix[:matched]
	}

	cleaned := strip_volume_suffix(prefix)
	if len(cleaned) >= 2 {
		return strings.clone(cleaned, allocator)
	}
	fallback := strip_volume_suffix(vols[0].display_name)
	if len(fallback) > 0 {
		return strings.clone(fallback, allocator)
	}
	return strings.clone(vols[0].display_name, allocator)
}

strip_volume_suffix :: proc(s: string) -> string {
	trimmed := strings.trim_space(s)
	lower := strings.to_lower(trimmed, context.temp_allocator)
	markers := [?]string{
		" - volume",
		" - vol.",
		" - vol",
		" volume ",
		" volume-",
		" vol.",
		" vol ",
		" vol-",
		" v0",
		" v1",
		" v2",
		" v3",
		" v4",
		" v5",
		" v6",
		" v7",
		" v8",
		" v9",
		" #",
	}
	cut := len(trimmed)
	for m in markers {
		idx := strings.index(lower, m)
		if idx >= 0 && idx < cut {
			cut = idx
		}
	}
	res := strings.trim_right(trimmed[:cut], " -_.:([")
	return strings.trim_space(res)
}

Extract_Job :: struct {
	id:           string,
	filename:     string,
	display_name: string,
	epub_path:    string,
	covers_dir:   string,
	size:         i64,
	author:       string,
	cover_file:   string,
	ok:           bool,
}

Extract_Worker_State :: struct {
	jobs:     []Extract_Job,
	next_idx: int,
}

Extract_Worker_Arg :: struct {
	state:        ^Extract_Worker_State,
	result_arena: ^mem.Dynamic_Arena,
}

extract_worker_proc :: proc(raw: rawptr) {
	arg := (^Extract_Worker_Arg)(raw)
	state := arg.state
	result_alloc := mem.dynamic_arena_allocator(arg.result_arena)

	job_scratch: mem.Dynamic_Arena
	mem.dynamic_arena_init(&job_scratch)
	defer mem.dynamic_arena_destroy(&job_scratch)
	scratch_alloc := mem.dynamic_arena_allocator(&job_scratch)

	for {
		idx := sync.atomic_add(&state.next_idx, 1)
		if idx >= len(state.jobs) {
			return
		}
		mem.dynamic_arena_reset(&job_scratch)
		job := &state.jobs[idx]
		cover_path, author, ok, err := extract_epub_info(job.epub_path, job.covers_dir, scratch_alloc)
		if err != nil || !ok {
			job.ok = false
			free_all(context.temp_allocator)
			continue
		}
		if len(author) > 0 {
			job.author = strings.clone(author, result_alloc)
		}
		if len(cover_path) > 0 {
			job.cover_file = strings.clone(os.base(cover_path), result_alloc)
		}
		job.ok = true
		free_all(context.temp_allocator)
	}
}

run_parallel_epub_extract :: proc(jobs: []Extract_Job, worker_arenas: []mem.Dynamic_Arena, scratch_alloc: mem.Allocator) {
	if len(jobs) == 0 || len(worker_arenas) == 0 {
		return
	}
	if len(jobs) == 1 || len(worker_arenas) == 1 {
		state := Extract_Worker_State{jobs = jobs, next_idx = 0}
		arg := Extract_Worker_Arg{state = &state, result_arena = &worker_arenas[0]}
		extract_worker_proc(&arg)
		return
	}

	worker_count := min(len(jobs), len(worker_arenas))

	state := Extract_Worker_State{
		jobs     = jobs,
		next_idx = 0,
	}

	args := make([]Extract_Worker_Arg, worker_count, scratch_alloc)
	workers := make([]^thread.Thread, worker_count, scratch_alloc)

	for i := 0; i < worker_count; i += 1 {
		args[i] = Extract_Worker_Arg{
			state        = &state,
			result_arena = &worker_arenas[i],
		}
		workers[i] = thread.create_and_start_with_data(&args[i], extract_worker_proc)
	}
	for i := 0; i < worker_count; i += 1 {
		if workers[i] != nil {
			thread.join(workers[i])
			thread.destroy(workers[i])
		}
	}
}

should_skip_zip_entry :: proc(entry_path: string) -> bool {
	if len(entry_path) == 0 {
		return true
	}
	normalized := strings.clone(entry_path, context.temp_allocator)
	parts := strings.split(normalized, "/", context.temp_allocator)
	for p in parts {
		if p == "__MACOSX" || strings.has_prefix(p, "._") || strings.has_prefix(p, ".") {
			return true
		}
	}
	base := os.base(entry_path)
	if !is_epub_file(base) {
		return true
	}
	return false
}

stage_single_epub_file :: proc(
	staging_root: string,
	upload_id: string,
	temp_file_path: string,
	orig_filename: string,
	file_size: i64,
	allocator := context.allocator,
) -> (vol: Staged_Volume, ok: bool, err: Upload_Error) {
	sess_dir := upload_session_dir(staging_root, upload_id, context.temp_allocator)
	covers_dir := fmt.tprintf("%s/covers", sess_dir)

	vol_id_tmp, id_err := generate_hex_id(context.temp_allocator)
	if id_err != nil {
		return {}, false, id_err
	}

	final_epub_path := fmt.tprintf("%s/files/%s.epub", sess_dir, vol_id_tmp)

	if mv_err := move_file_fast(temp_file_path, final_epub_path); mv_err != nil {
		return {}, false, mv_err
	}

	cover_path, author_tmp, info_ok, info_err := extract_epub_info(final_epub_path, covers_dir, context.temp_allocator)
	if info_err != nil || !info_ok {
		_ = os.remove(final_epub_path)
		return {}, false, nil
	}

	cover_file := ""
	if len(cover_path) > 0 {
		cover_file = strings.clone(os.base(cover_path), allocator)
	}

	base_name := os.base(orig_filename)
	vol = Staged_Volume{
		id           = strings.clone(vol_id_tmp, allocator),
		filename     = strings.clone(base_name, allocator),
		display_name = strings.clone(os.stem(base_name), allocator),
		author       = strings.clone(author_tmp, allocator) if len(author_tmp) > 0 else "",
		cover_file   = cover_file,
		size         = file_size,
	}
	return vol, true, nil
}

stage_zip_file :: proc(
	staging_root: string,
	upload_id: string,
	temp_zip_path: string,
	allocator := context.allocator,
) -> (vols: []Staged_Volume, skipped: int, err: Upload_Error) {
	arena: mem.Dynamic_Arena
	mem.dynamic_arena_init(&arena)
	defer mem.dynamic_arena_destroy(&arena)
	arena_alloc := mem.dynamic_arena_allocator(&arena)

	sess_dir := upload_session_dir(staging_root, upload_id, arena_alloc)
	covers_dir := fmt.aprintf("%s/covers", sess_dir, allocator = arena_alloc)

	a, open_err := archive.open_from_path(temp_zip_path, allocator = arena_alloc)
	if open_err != nil {
		return nil, 0, open_err
	}
	defer archive.close(&a)

	jobs := make([dynamic]Extract_Job, arena_alloc)

	it := archive.iterator_create(&a)
	defer archive.iterator_destroy(&it)

	for fi, _ in archive.iterate(&it) {
		if fi.type != .Regular {
			continue
		}
		if should_skip_zip_entry(fi.path) {
			continue
		}

		vol_id, id_err := generate_hex_id(arena_alloc)
		if id_err != nil {
			return nil, skipped, id_err
		}

		out_path := fmt.aprintf("%s/files/%s.epub", sess_dir, vol_id, allocator = arena_alloc)
		out_f, f_err := os.open(out_path, os.O_WRONLY | os.O_CREATE | os.O_TRUNC)
		if f_err != nil {
			return nil, skipped, f_err
		}

		ext_err := archive.extract_current(&it, os.to_writer(out_f))
		close_err := os.close(out_f)
		if ext_err != nil || close_err != nil {
			_ = os.remove(out_path)
			skipped += 1
			continue
		}

		size := fi.size
		if stat_fi, stat_err := os.stat(out_path, context.temp_allocator); stat_err == nil {
			size = stat_fi.size
		}

		base_name := os.base(fi.path)
		append(&jobs, Extract_Job{
			id           = vol_id,
			filename     = strings.clone(base_name, arena_alloc),
			display_name = strings.clone(os.stem(base_name), arena_alloc),
			epub_path    = out_path,
			covers_dir   = covers_dir,
			size         = size,
		})
	}

	_, it_err := archive.iterator_error(&it)
	if it_err != nil {
		return nil, skipped, it_err
	}

	cpu_count := os.get_processor_core_count()
	worker_count := min(len(jobs), max(1, min(8, cpu_count)))
	worker_arenas := make([]mem.Dynamic_Arena, worker_count, arena_alloc)
	worker_backing := runtime.heap_allocator()
	for i := 0; i < worker_count; i += 1 {
		mem.dynamic_arena_init(&worker_arenas[i], block_allocator = worker_backing, array_allocator = worker_backing)
	}
	defer {
		for i := 0; i < worker_count; i += 1 {
			mem.dynamic_arena_destroy(&worker_arenas[i])
		}
	}

	run_parallel_epub_extract(jobs[:], worker_arenas, arena_alloc)

	out := make([dynamic]Staged_Volume, allocator)
	for j in jobs {
		if !j.ok {
			_ = os.remove(j.epub_path)
			skipped += 1
			continue
		}
		append(&out, Staged_Volume{
			id           = strings.clone(j.id, allocator),
			filename     = strings.clone(j.filename, allocator),
			display_name = strings.clone(j.display_name, allocator),
			author       = strings.clone(j.author, allocator),
			cover_file   = strings.clone(j.cover_file, allocator),
			size         = j.size,
		})
	}

	slice.sort_by(out[:], proc(a, b: Staged_Volume) -> bool {
		return natural_less(a.display_name, b.display_name)
	})

	return out[:], skipped, nil
}

stage_custom_cover_file :: proc(
	staging_root: string,
	upload_id: string,
	temp_file_path: string,
	orig_filename: string,
	content_type: string,
	allocator := context.allocator,
) -> (cover_file: string, ok: bool, err: Upload_Error) {
	arena: mem.Dynamic_Arena
	mem.dynamic_arena_init(&arena)
	defer mem.dynamic_arena_destroy(&arena)
	arena_alloc := mem.dynamic_arena_allocator(&arena)

	data, r_err := os.read_entire_file_from_path(temp_file_path, arena_alloc)
	if r_err != nil {
		return "", false, r_err
	}

	if len(data) == 0 {
		return "", false, nil
	}

	is_img := false
	if len(data) >= 8 && data[0] == 0x89 && data[1] == 'P' && data[2] == 'N' && data[3] == 'G' {
		is_img = true
	} else if len(data) >= 3 && data[0] == 0xFF && data[1] == 0xD8 && data[2] == 0xFF {
		is_img = true
	} else if len(data) >= 4 && data[0] == 'G' && data[1] == 'I' && data[2] == 'F' && data[3] == '8' {
		is_img = true
	} else if len(data) >= 12 && string(data[0:4]) == "RIFF" && string(data[8:12]) == "WEBP" {
		is_img = true
	}
	if !is_img {
		return "", false, nil
	}

	ext := cover_extension(content_type, data, orig_filename)
	hex_id, id_err := generate_hex_id(context.temp_allocator)
	if id_err != nil {
		return "", false, id_err
	}

	sess_dir := upload_session_dir(staging_root, upload_id, arena_alloc)
	cover_name := fmt.aprintf("%s%s", hex_id, ext, allocator = arena_alloc)
	dst_path := fmt.aprintf("%s/covers/%s", sess_dir, cover_name, allocator = arena_alloc)

	if mv_err := move_file_fast(temp_file_path, dst_path); mv_err != nil {
		return "", false, mv_err
	}
	return strings.clone(cover_name, allocator), true, nil
}

clone_upload_session :: proc(src: Upload_Session, allocator := context.allocator) -> Upload_Session {
	vols := make([]Staged_Volume, len(src.volumes), allocator)
	for v, i in src.volumes {
		vols[i] = Staged_Volume{
			id           = strings.clone(v.id, allocator),
			filename     = strings.clone(v.filename, allocator),
			display_name = strings.clone(v.display_name, allocator),
			author       = strings.clone(v.author, allocator),
			cover_file   = strings.clone(v.cover_file, allocator),
			size         = v.size,
		}
	}
	return Upload_Session{
		id                = strings.clone(src.id, allocator),
		series_id         = src.series_id,
		series_name       = strings.clone(src.series_name, allocator),
		is_private        = src.is_private,
		cover_mode        = strings.clone(src.cover_mode, allocator),
		cover_ref         = strings.clone(src.cover_ref, allocator),
		custom_cover_file = strings.clone(src.custom_cover_file, allocator),
		created_at        = src.created_at,
		volumes           = vols,
	}
}

merge_staged_volumes_into_session :: proc(
	staging_root: string,
	upload_id: string,
	new_vols: []Staged_Volume,
	suggested_series_name: string = "",
	allocator := context.allocator,
) -> (sess: Upload_Session, found: bool, err: Upload_Error) {
	s, s_found, l_err := load_upload_session(staging_root, upload_id, context.temp_allocator)
	if l_err != nil || !s_found {
		return {}, s_found, l_err
	}

	combined := make([dynamic]Staged_Volume, 0, len(s.volumes) + len(new_vols), context.temp_allocator)
	for v in s.volumes {
		append(&combined, v)
	}

	for nv in new_vols {
		append(&combined, Staged_Volume{
			id           = strings.clone(nv.id, context.temp_allocator),
			filename     = strings.clone(nv.filename, context.temp_allocator),
			display_name = strings.clone(nv.display_name, context.temp_allocator),
			author       = strings.clone(nv.author, context.temp_allocator),
			cover_file   = strings.clone(nv.cover_file, context.temp_allocator),
			size         = nv.size,
		})
	}

	if s.series_id == 0 {
		slice.sort_by(combined[:], proc(a, b: Staged_Volume) -> bool {
			return natural_less(a.display_name, b.display_name)
		})
	}
	s.volumes = combined[:]

	if len(s.series_name) == 0 && s.series_id == 0 {
		if len(suggested_series_name) > 0 {
			s.series_name = strings.clone(suggested_series_name, context.temp_allocator)
		} else if len(s.volumes) > 0 {
			s.series_name = infer_series_name_from_volumes(s.volumes, context.temp_allocator)
		}
	}

	if save_err := save_upload_session(staging_root, &s); save_err != nil {
		return {}, true, save_err
	}
	return clone_upload_session(s, allocator), true, nil
}

remove_staged_volume_from_session :: proc(
	staging_root: string,
	upload_id: string,
	vol_id: string,
) -> (removed: bool, found: bool, err: Upload_Error) {
	if !is_valid_hex_id(vol_id) {
		return false, false, nil
	}

	s, s_found, l_err := load_upload_session(staging_root, upload_id, context.temp_allocator)
	if l_err != nil || !s_found {
		return false, s_found, l_err
	}

	sess_dir := upload_session_dir(staging_root, upload_id, context.temp_allocator)

	kept := make([dynamic]Staged_Volume, context.temp_allocator)
	for v in s.volumes {
		if v.id == vol_id {
			removed = true
			epub_path := fmt.tprintf("%s/files/%s.epub", sess_dir, v.id)
			_ = os.remove(epub_path)
			if len(v.cover_file) > 0 {
				cov_path := fmt.tprintf("%s/covers/%s", sess_dir, v.cover_file)
				_ = os.remove(cov_path)
			}
			continue
		}
		append(&kept, v)
	}
	s.volumes = kept[:]

	if removed {
		if s.cover_mode == "volume" && s.cover_ref == vol_id {
			s.cover_mode = "latest"
			s.cover_ref = ""
		}
		if save_err := save_upload_session(staging_root, &s); save_err != nil {
			return false, true, save_err
		}
	}
	return removed, true, nil
}

set_session_custom_cover :: proc(
	staging_root: string,
	upload_id: string,
	cover_file: string,
) -> (found: bool, err: Upload_Error) {
	s, s_found, l_err := load_upload_session(staging_root, upload_id, context.temp_allocator)
	if l_err != nil || !s_found {
		return s_found, l_err
	}

	if len(s.custom_cover_file) > 0 && s.custom_cover_file != cover_file {
		sess_dir := upload_session_dir(staging_root, upload_id, context.temp_allocator)
		old_path := fmt.tprintf("%s/covers/%s", sess_dir, s.custom_cover_file)
		_ = os.remove(old_path)
	}

	s.custom_cover_file = cover_file
	s.cover_mode = "custom"
	s.cover_ref = ""

	if save_err := save_upload_session(staging_root, &s); save_err != nil {
		return true, save_err
	}
	return true, nil
}

find_series_by_name_ci :: proc(db: ^sqlite3.Sqlite3, name: string, exclude_id: i64 = 0) -> (id: i64, found: bool, err: Scan_Error) {
	sid, exists, q_err := sqlite3.query_one(
		db,
		i64,
		"SELECT id FROM series WHERE lower(name) = lower(?1) AND id != ?2 LIMIT 1;",
		name,
		exclude_id,
	)
	if q_err != nil {
		return 0, false, q_err
	}
	return sid, exists, nil
}

move_staged_cover_to_covers_dir :: proc(
	sess_dir: string,
	cover_file: string,
	covers_dir: string,
	allocator := context.allocator,
) -> (final_path: string, err: os.Error) {
	if len(cover_file) == 0 || !is_valid_cover_filename(cover_file) {
		return "", nil
	}
	src := fmt.tprintf("%s/covers/%s", sess_dir, cover_file)
	if !os.exists(src) {
		return "", nil
	}
	if mk_err := ensure_dir_all(covers_dir); mk_err != nil {
		return "", mk_err
	}
	clean_covers := strings.trim_right(covers_dir, "/\\")
	ext := os.ext(cover_file)

	candidate := fmt.tprintf("%s/%s", clean_covers, cover_file)
	for os.exists(candidate) {
		hex_id, _ := generate_hex_id(context.temp_allocator)
		candidate = fmt.tprintf("%s/%s%s", clean_covers, hex_id, ext)
	}
	if mv_err := move_file_fast(src, candidate); mv_err != nil {
		return "", mv_err
	}
	return strings.clone(candidate, allocator), nil
}

Publish_Result :: struct {
	series_id:           i64,
	duplicate_series_id: i64,
	error_msg:           string,
}

publish_upload_session :: proc(
	db: ^sqlite3.Sqlite3,
	library_dir: string,
	covers_dir: string,
	staging_root: string,
	upload_id: string,
	input: Publish_Upload_Input,
	allocator := context.allocator,
) -> (res: Publish_Result, err: Upload_Error) {
	arena: mem.Dynamic_Arena
	mem.dynamic_arena_init(&arena)
	defer mem.dynamic_arena_destroy(&arena)
	arena_alloc := mem.dynamic_arena_allocator(&arena)

	sess, found, load_err := load_upload_session(staging_root, upload_id, arena_alloc)
	if load_err != nil {
		return {}, load_err
	}
	if !found {
		return {error_msg = strings.clone("Upload session not found.", allocator)}, nil
	}

	series_name := strings.trim_space(input.series_name)
	if len(series_name) == 0 {
		return {error_msg = strings.clone("Novel title cannot be empty.", allocator)}, nil
	}
	if len(input.volumes) == 0 {
		return {error_msg = strings.clone("Add at least one volume before publishing.", allocator)}, nil
	}

	dup_id, dup_exists, dup_err := find_series_by_name_ci(db, series_name)
	if dup_err != nil {
		return {}, dup_err
	}
	if dup_exists {
		return {
			duplicate_series_id = dup_id,
			error_msg           = strings.clone("A novel with this title already exists. Rename it or add volumes on the existing series Edit page.", allocator),
		}, nil
	}

	staged_map := make(map[string]Staged_Volume, context.temp_allocator)
	for v in sess.volumes {
		staged_map[v.id] = v
	}

	seen := make(map[string]bool, context.temp_allocator)
	for item in input.volumes {
		if !(item.id in staged_map) || seen[item.id] {
			return {error_msg = strings.clone("Invalid volume list.", allocator)}, nil
		}
		seen[item.id] = true
	}

	clean_lib := strings.trim_right(library_dir, "/\\")
	dir_name := unique_dir_name(clean_lib, series_name, arena_alloc)
	series_dir := fmt.aprintf("%s/%s", clean_lib, dir_name, allocator = arena_alloc)

	if mk_err := ensure_dir_all(series_dir); mk_err != nil {
		return {}, mk_err
	}

	sess_dir := upload_session_dir(staging_root, upload_id, arena_alloc)

	Moved_Vol :: struct {
		staged_id:  string,
		name:       string,
		author:     string,
		epub_path:  string,
		cover_path: string,
		sort_order: i64,
	}

	moved_vols := make([dynamic]Moved_Vol, arena_alloc)
	custom_cover_final := ""

	rollback_files := true
	defer if rollback_files {
		for mv in moved_vols {
			if len(mv.epub_path) > 0 {
				_ = os.remove(mv.epub_path)
			}
			if len(mv.cover_path) > 0 {
				_ = os.remove(mv.cover_path)
			}
		}
		if len(custom_cover_final) > 0 {
			_ = os.remove(custom_cover_final)
		}
		_ = os.remove_all(series_dir)
	}

	for item, idx in input.volumes {
		sv := staged_map[item.id]
		src_epub := fmt.tprintf("%s/files/%s.epub", sess_dir, sv.id)
		final_fname := unique_epub_filename(series_dir, sv.filename, context.temp_allocator)
		dst_epub := fmt.aprintf("%s/%s", series_dir, final_fname, allocator = arena_alloc)

		if mv_err := move_file_fast(src_epub, dst_epub); mv_err != nil {
			return {}, mv_err
		}

		vol_title := strings.trim_space(item.display_name)
		if len(vol_title) == 0 {
			vol_title = sv.display_name
		}

		dst_cover := ""
		if item.cover_mode == "epub_image" && len(item.cover_image_path) > 0 {
			extracted, found_img, ex_err := extract_epub_image_to_covers_dir(dst_epub, item.cover_image_path, covers_dir, arena_alloc)
			if ex_err != nil {
				_ = os.remove(dst_epub)
				return {}, ex_err
			}
			if !found_img {
				_ = os.remove(dst_epub)
				return {error_msg = strings.clone("Selected EPUB cover image was not found.", allocator)}, nil
			}
			dst_cover = extracted
		} else if item.cover_mode == "custom" && len(item.cover_file) > 0 {
			cc, cov_err := move_staged_cover_to_covers_dir(sess_dir, item.cover_file, covers_dir, arena_alloc)
			if cov_err != nil {
				_ = os.remove(dst_epub)
				return {}, cov_err
			}
			dst_cover = cc
		} else if item.cover_mode == "title_author" {
			vol_author := strings.trim_space(item.cover_author)
			if len(vol_author) == 0 {
				vol_author = sv.author
			}
			gen_path, gen_err := write_title_author_cover_to_dir(covers_dir, vol_title, vol_author, arena_alloc)
			if gen_err != nil {
				_ = os.remove(dst_epub)
				return {}, gen_err
			}
			dst_cover = gen_path
		} else {
			cc, cov_err := move_staged_cover_to_covers_dir(sess_dir, sv.cover_file, covers_dir, arena_alloc)
			if cov_err != nil {
				_ = os.remove(dst_epub)
				return {}, cov_err
			}
			dst_cover = cc
		}

		append(&moved_vols, Moved_Vol{
			staged_id  = sv.id,
			name       = strings.clone(vol_title, arena_alloc),
			author     = sv.author,
			epub_path  = dst_epub,
			cover_path = dst_cover,
			sort_order = i64(idx + 1),
		})
	}

	resolved_series_author := ""
	for i := len(moved_vols) - 1; i >= 0; i -= 1 {
		if len(strings.trim_space(moved_vols[i].author)) > 0 {
			resolved_series_author = moved_vols[i].author
			break
		}
	}

	final_cover_mode := "latest"
	final_cover_author := ""

	if input.cover_mode == "custom" && len(sess.custom_cover_file) > 0 {
		cc, cc_err := move_staged_cover_to_covers_dir(sess_dir, sess.custom_cover_file, covers_dir, arena_alloc)
		if cc_err != nil {
			return {}, cc_err
		}
		custom_cover_final = cc
		final_cover_mode = "custom"
	} else if input.cover_mode == "epub_image" && len(input.cover_image_path) > 0 {
		target_epub := ""
		for mv in moved_vols {
			if mv.staged_id == input.cover_ref {
				target_epub = mv.epub_path
				break
			}
		}
		if len(target_epub) == 0 && len(moved_vols) > 0 {
			target_epub = moved_vols[len(moved_vols) - 1].epub_path
		}
		if len(target_epub) == 0 {
			return {error_msg = strings.clone("Selected EPUB cover image was not found.", allocator)}, nil
		}
		extracted, found_img, ex_err := extract_epub_image_to_covers_dir(target_epub, input.cover_image_path, covers_dir, arena_alloc)
		if ex_err != nil {
			return {}, ex_err
		}
		if !found_img {
			return {error_msg = strings.clone("Selected EPUB cover image was not found.", allocator)}, nil
		}
		custom_cover_final = extracted
		final_cover_mode = "epub_image"
	} else if input.cover_mode == "title_author" {
		cov_author := strings.trim_space(input.cover_author)
		render_author := cov_author if len(cov_author) > 0 else resolved_series_author
		gen_path, gen_err := write_title_author_cover_to_dir(covers_dir, series_name, render_author, arena_alloc)
		if gen_err != nil {
			return {}, gen_err
		}
		custom_cover_final = gen_path
		final_cover_mode = "title_author"
		final_cover_author = cov_author
	} else if input.cover_mode == "volume" {
		final_cover_mode = "volume"
	}

	if beg_err := sqlite3.exec(db, "BEGIN IMMEDIATE;"); beg_err != nil {
		return {}, Scan_Error(beg_err)
	}

	in_tx := true
	defer if in_tx {
		_ = sqlite3.exec(db, "ROLLBACK;")
	}

	priv_val := i64(1) if input.is_private else i64(0)
	if ins_err := sqlite3.exec(
		db,
		"INSERT INTO series (name, dir_name, is_private, custom_cover_path, cover_mode, cover_author) VALUES (?1, ?2, ?3, ?4, ?5, ?6);",
		series_name,
		dir_name,
		priv_val,
		custom_cover_final,
		final_cover_mode,
		final_cover_author,
	); ins_err != nil {
		return {}, Scan_Error(ins_err)
	}

	series_id, _, lid_err := sqlite3.query_one(db, i64, "SELECT last_insert_rowid();")
	if lid_err != nil {
		return {}, Scan_Error(lid_err)
	}

	cover_volume_id := i64(0)
	for mv in moved_vols {
		if v_err := sqlite3.exec(
			db,
			"INSERT INTO volumes (series_id, name, author, epub_path, cover_path, sort_order) VALUES (?1, ?2, ?3, ?4, ?5, ?6);",
			series_id,
			mv.name,
			mv.author,
			mv.epub_path,
			mv.cover_path,
			mv.sort_order,
		); v_err != nil {
			return {}, Scan_Error(v_err)
		}
		if input.cover_mode == "volume" && input.cover_ref == mv.staged_id {
			vid, _, v_id_err := sqlite3.query_one(db, i64, "SELECT last_insert_rowid();")
			if v_id_err == nil {
				cover_volume_id = vid
			}
		}
	}

	if cover_volume_id > 0 {
		if u_err := sqlite3.exec(db, "UPDATE series SET cover_volume_id = ?1 WHERE id = ?2;", cover_volume_id, series_id); u_err != nil {
			return {}, Scan_Error(u_err)
		}
	}

	if meta_err := update_series_metadata(db, series_id); meta_err != nil {
		return {}, meta_err
	}

	if com_err := sqlite3.exec(db, "COMMIT;"); com_err != nil {
		return {}, Scan_Error(com_err)
	}
	in_tx = false
	rollback_files = false

	delete_upload_session(staging_root, upload_id)
	return {series_id = series_id}, nil
}

ensure_series_directory :: proc(db: ^sqlite3.Sqlite3, library_dir: string, s: ^Series, allocator := context.allocator) -> (dir_name: string, err: Upload_Error) {
	clean_lib := strings.trim_right(library_dir, "/\\")

	if len(s.dir_name) > 0 {
		series_dir := fmt.tprintf("%s/%s", clean_lib, s.dir_name)
		if info, stat_err := os.stat(series_dir, context.temp_allocator); stat_err == nil && info.type == .Directory {
			return strings.clone(s.dir_name, allocator), nil
		}
	}

	new_dir_name := unique_dir_name(clean_lib, s.name, allocator)
	series_dir := fmt.tprintf("%s/%s", clean_lib, new_dir_name)
	if mk_err := ensure_dir_all(series_dir); mk_err != nil {
		delete(new_dir_name, allocator)
		return "", mk_err
	}

	for v in s.volumes {
		if !os.exists(v.epub_path) {
			continue
		}
		if strings.has_prefix(v.epub_path, fmt.tprintf("%s/", series_dir)) {
			continue
		}
		fname := unique_epub_filename(series_dir, os.base(v.epub_path), context.temp_allocator)
		new_path := fmt.tprintf("%s/%s", series_dir, fname)
		if mv_err := move_file_fast(v.epub_path, new_path); mv_err != nil {
			delete(new_dir_name, allocator)
			return "", mv_err
		}
		if u_err := sqlite3.exec(db, "UPDATE volumes SET epub_path = ?1 WHERE id = ?2;", new_path, v.id); u_err != nil {
			delete(new_dir_name, allocator)
			return "", Scan_Error(u_err)
		}
	}

	if u_err := sqlite3.exec(db, "UPDATE series SET dir_name = ?1 WHERE id = ?2;", new_dir_name, s.id); u_err != nil {
		delete(new_dir_name, allocator)
		return "", Scan_Error(u_err)
	}
	return new_dir_name, nil
}

Edit_Result :: struct {
	found:     bool,
	error_msg: string,
}

save_series_edits :: proc(
	db: ^sqlite3.Sqlite3,
	library_dir: string,
	covers_dir: string,
	staging_root: string,
	series_id: i64,
	input: Edit_Series_Input,
	allocator := context.allocator,
) -> (res: Edit_Result, err: Upload_Error) {
	arena: mem.Dynamic_Arena
	mem.dynamic_arena_init(&arena)
	defer mem.dynamic_arena_destroy(&arena)
	arena_alloc := mem.dynamic_arena_allocator(&arena)

	s, found, g_err := get_series(db, series_id, arena_alloc)
	if g_err != nil {
		return {}, g_err
	}
	if !found {
		return {found = false}, nil
	}

	series_name := strings.trim_space(input.series_name)
	if len(series_name) == 0 {
		return {found = true, error_msg = strings.clone("Novel title cannot be empty.", allocator)}, nil
	}
	if len(input.volumes) == 0 {
		return {found = true, error_msg = strings.clone("A series must have at least one volume. Use Delete Series to remove the entire novel.", allocator)}, nil
	}

	_, dup_exists, dup_err := find_series_by_name_ci(db, series_name, series_id)
	if dup_err != nil {
		return {found = true}, dup_err
	}
	if dup_exists {
		return {found = true, error_msg = strings.clone("Another novel already uses this title.", allocator)}, nil
	}

	has_upload := is_valid_hex_id(input.upload_id)
	sess: Upload_Session
	sess_loaded := false
	if has_upload {
		loaded, s_found, l_err := load_upload_session(staging_root, input.upload_id, arena_alloc)
		if l_err != nil {
			return {found = true}, l_err
		}
		if s_found && loaded.series_id == series_id {
			sess = loaded
			sess_loaded = true
		}
	}

	existing_map := make(map[i64]Volume, context.temp_allocator)
	for v in s.volumes {
		existing_map[v.id] = v
	}

	staged_map := make(map[string]Staged_Volume, context.temp_allocator)
	if sess_loaded {
		for sv in sess.volumes {
			staged_map[sv.id] = sv
		}
	}

	kept_existing := make(map[i64]bool, context.temp_allocator)
	seen_staged := make(map[string]bool, context.temp_allocator)
	has_new_staged := false

	for item in input.volumes {
		if item.kind == "existing" {
			if !(item.id in existing_map) || kept_existing[item.id] {
				return {found = true, error_msg = strings.clone("Invalid existing volume reference.", allocator)}, nil
			}
			kept_existing[item.id] = true
		} else if item.kind == "staged" {
			if !sess_loaded || !(item.staged_id in staged_map) || seen_staged[item.staged_id] {
				return {found = true, error_msg = strings.clone("Invalid staged volume reference.", allocator)}, nil
			}
			seen_staged[item.staged_id] = true
			has_new_staged = true
		} else {
			return {found = true, error_msg = strings.clone("Invalid volume entry type.", allocator)}, nil
		}
	}

	clean_lib := strings.trim_right(library_dir, "/\\")
	dir_name := ""
	if has_new_staged {
		dn, dn_err := ensure_series_directory(db, clean_lib, &s, arena_alloc)
		if dn_err != nil {
			return {found = true}, dn_err
		}
		dir_name = dn
		refreshed, r_found, r_err := get_series(db, series_id, context.temp_allocator)
		if r_err == nil && r_found {
			for rv in refreshed.volumes {
				existing_map[rv.id] = rv
			}
		}
	}

	sess_dir := ""
	if sess_loaded {
		sess_dir = upload_session_dir(staging_root, sess.id, arena_alloc)
	}

	Moved_New :: struct {
		staged_id:  string,
		name:       string,
		author:     string,
		epub_path:  string,
		cover_path: string,
		sort_order: i64,
	}

	Existing_Cover_Change :: struct {
		vol_id:    i64,
		new_cover: string,
		old_cover: string,
	}

	moved_new := make([dynamic]Moved_New, arena_alloc)
	existing_cover_changes := make([dynamic]Existing_Cover_Change, arena_alloc)
	new_custom_cover := ""

	rollback_new := true
	defer if rollback_new {
		for mn in moved_new {
			if len(mn.epub_path) > 0 {
				_ = os.remove(mn.epub_path)
			}
			if len(mn.cover_path) > 0 {
				_ = os.remove(mn.cover_path)
			}
		}
		for ec in existing_cover_changes {
			if len(ec.new_cover) > 0 {
				_ = os.remove(ec.new_cover)
			}
		}
		if len(new_custom_cover) > 0 {
			_ = os.remove(new_custom_cover)
		}
	}

	for item in input.volumes {
		if item.kind != "existing" {
			continue
		}
		ev := existing_map[item.id]
		vol_title := strings.trim_space(item.display_name)
		if len(vol_title) == 0 {
			vol_title = ev.name
		}
		new_cov := ""
		if item.cover_mode == "epub_image" && len(item.cover_image_path) > 0 {
			extracted, found_img, ex_err := extract_epub_image_to_covers_dir(ev.epub_path, item.cover_image_path, covers_dir, arena_alloc)
			if ex_err != nil {
				return {found = true}, ex_err
			}
			if !found_img {
				return {found = true, error_msg = strings.clone("Selected EPUB cover image was not found.", allocator)}, nil
			}
			new_cov = extracted
		} else if item.cover_mode == "custom" && sess_loaded && len(item.cover_file) > 0 {
			cc, cov_err := move_staged_cover_to_covers_dir(sess_dir, item.cover_file, covers_dir, arena_alloc)
			if cov_err != nil {
				return {found = true}, cov_err
			}
			new_cov = cc
		} else if item.cover_mode == "title_author" {
			vol_author := strings.trim_space(item.cover_author)
			if len(vol_author) == 0 {
				vol_author = ev.author
			}
			gen_path, gen_err := write_title_author_cover_to_dir(covers_dir, vol_title, vol_author, arena_alloc)
			if gen_err != nil {
				return {found = true}, gen_err
			}
			new_cov = gen_path
		}
		if len(new_cov) > 0 {
			append(&existing_cover_changes, Existing_Cover_Change{
				vol_id    = ev.id,
				new_cover = new_cov,
				old_cover = ev.cover_path,
			})
		}
	}

	if has_new_staged {
		series_dir := fmt.tprintf("%s/%s", clean_lib, dir_name)
		for item, idx in input.volumes {
			if item.kind != "staged" {
				continue
			}
			sv := staged_map[item.staged_id]
			src_epub := fmt.tprintf("%s/files/%s.epub", sess_dir, sv.id)
			final_fname := unique_epub_filename(series_dir, sv.filename, context.temp_allocator)
			dst_epub := fmt.aprintf("%s/%s", series_dir, final_fname, allocator = arena_alloc)
			if mv_err := move_file_fast(src_epub, dst_epub); mv_err != nil {
				return {found = true}, mv_err
			}
			vol_title := strings.trim_space(item.display_name)
			if len(vol_title) == 0 {
				vol_title = sv.display_name
			}
			dst_cover := ""
			if item.cover_mode == "epub_image" && len(item.cover_image_path) > 0 {
				extracted, found_img, ex_err := extract_epub_image_to_covers_dir(dst_epub, item.cover_image_path, covers_dir, arena_alloc)
				if ex_err != nil {
					_ = os.remove(dst_epub)
					return {found = true}, ex_err
				}
				if !found_img {
					_ = os.remove(dst_epub)
					return {found = true, error_msg = strings.clone("Selected EPUB cover image was not found.", allocator)}, nil
				}
				dst_cover = extracted
			} else if item.cover_mode == "custom" && len(item.cover_file) > 0 {
				cc, cov_err := move_staged_cover_to_covers_dir(sess_dir, item.cover_file, covers_dir, arena_alloc)
				if cov_err != nil {
					_ = os.remove(dst_epub)
					return {found = true}, cov_err
				}
				dst_cover = cc
			} else if item.cover_mode == "title_author" {
				vol_author := strings.trim_space(item.cover_author)
				if len(vol_author) == 0 {
					vol_author = sv.author
				}
				gen_path, gen_err := write_title_author_cover_to_dir(covers_dir, vol_title, vol_author, arena_alloc)
				if gen_err != nil {
					_ = os.remove(dst_epub)
					return {found = true}, gen_err
				}
				dst_cover = gen_path
			} else {
				cc, cov_err := move_staged_cover_to_covers_dir(sess_dir, sv.cover_file, covers_dir, arena_alloc)
				if cov_err != nil {
					_ = os.remove(dst_epub)
					return {found = true}, cov_err
				}
				dst_cover = cc
			}
			append(&moved_new, Moved_New{
				staged_id  = sv.id,
				name       = strings.clone(vol_title, arena_alloc),
				author     = sv.author,
				epub_path  = dst_epub,
				cover_path = dst_cover,
				sort_order = i64(idx + 1),
			})
		}
	}

	resolved_series_author := ""
	for i := len(input.volumes) - 1; i >= 0; i -= 1 {
		item := input.volumes[i]
		cand := ""
		if item.kind == "existing" {
			cand = existing_map[item.id].author
		} else if sess_loaded {
			cand = staged_map[item.staged_id].author
		}
		if len(strings.trim_space(cand)) > 0 {
			resolved_series_author = cand
			break
		}
	}

	if input.cover_mode == "custom" && sess_loaded && len(sess.custom_cover_file) > 0 {
		cc, cc_err := move_staged_cover_to_covers_dir(sess_dir, sess.custom_cover_file, covers_dir, arena_alloc)
		if cc_err != nil {
			return {found = true}, cc_err
		}
		new_custom_cover = cc
	} else if input.cover_mode == "epub_image" && len(input.cover_image_path) > 0 {
		target_epub := ""
		if strings.has_prefix(input.cover_ref, "vol:") {
			if vid, ok := strconv.parse_i64_of_base(input.cover_ref[4:], 10); ok && kept_existing[vid] {
				target_epub = existing_map[vid].epub_path
			}
		} else if strings.has_prefix(input.cover_ref, "staged:") {
			sid := input.cover_ref[7:]
			for mn in moved_new {
				if mn.staged_id == sid {
					target_epub = mn.epub_path
					break
				}
			}
		}
		if len(target_epub) == 0 {
			for i := len(input.volumes) - 1; i >= 0; i -= 1 {
				item := input.volumes[i]
				if item.kind == "existing" {
					target_epub = existing_map[item.id].epub_path
					break
				}
				for mn in moved_new {
					if mn.staged_id == item.staged_id {
						target_epub = mn.epub_path
						break
					}
				}
				if len(target_epub) > 0 {
					break
				}
			}
		}
		if len(target_epub) == 0 {
			return {found = true, error_msg = strings.clone("Selected EPUB cover image was not found.", allocator)}, nil
		}
		extracted, found_img, ex_err := extract_epub_image_to_covers_dir(target_epub, input.cover_image_path, covers_dir, arena_alloc)
		if ex_err != nil {
			return {found = true}, ex_err
		}
		if !found_img {
			return {found = true, error_msg = strings.clone("Selected EPUB cover image was not found.", allocator)}, nil
		}
		new_custom_cover = extracted
	} else if input.cover_mode == "title_author" {
		cov_author := strings.trim_space(input.cover_author)
		render_author := cov_author if len(cov_author) > 0 else resolved_series_author
		gen_path, gen_err := write_title_author_cover_to_dir(covers_dir, series_name, render_author, arena_alloc)
		if gen_err != nil {
			return {found = true}, gen_err
		}
		new_custom_cover = gen_path
	}

	if beg_err := sqlite3.exec(db, "BEGIN IMMEDIATE;"); beg_err != nil {
		return {found = true}, Scan_Error(beg_err)
	}
	in_tx := true
	defer if in_tx {
		_ = sqlite3.exec(db, "ROLLBACK;")
	}

	removed_epubs := make([dynamic]string, context.temp_allocator)
	removed_covers := make([dynamic]string, context.temp_allocator)

	for v in s.volumes {
		if kept_existing[v.id] {
			continue
		}
		if d_err := sqlite3.exec(db, "DELETE FROM volumes WHERE id = ?1;", v.id); d_err != nil {
			return {found = true}, Scan_Error(d_err)
		}
		append(&removed_epubs, v.epub_path)
		if len(v.cover_path) > 0 {
			append(&removed_covers, v.cover_path)
		}
	}

	existing_cover_map := make(map[i64]Existing_Cover_Change, context.temp_allocator)
	for ec in existing_cover_changes {
		existing_cover_map[ec.vol_id] = ec
	}

	staged_id_to_db_id := make(map[string]i64, context.temp_allocator)
	new_idx := 0
	for item, idx in input.volumes {
		order_val := i64(idx + 1)
		if item.kind == "existing" {
			vol_title := strings.trim_space(item.display_name)
			if len(vol_title) == 0 {
				vol_title = existing_map[item.id].name
			}
			if ec, has_ec := existing_cover_map[item.id]; has_ec {
				if u_err := sqlite3.exec(
					db,
					"UPDATE volumes SET name = ?1, sort_order = ?2, cover_path = ?3 WHERE id = ?4 AND series_id = ?5;",
					vol_title,
					order_val,
					ec.new_cover,
					item.id,
					series_id,
				); u_err != nil {
					return {found = true}, Scan_Error(u_err)
				}
				if len(ec.old_cover) > 0 && ec.old_cover != ec.new_cover {
					append(&removed_covers, ec.old_cover)
				}
			} else {
				if u_err := sqlite3.exec(
					db,
					"UPDATE volumes SET name = ?1, sort_order = ?2 WHERE id = ?3 AND series_id = ?4;",
					vol_title,
					order_val,
					item.id,
					series_id,
				); u_err != nil {
					return {found = true}, Scan_Error(u_err)
				}
			}
		} else {
			mn := moved_new[new_idx]
			new_idx += 1
			if ins_err := sqlite3.exec(
				db,
				"INSERT INTO volumes (series_id, name, author, epub_path, cover_path, sort_order) VALUES (?1, ?2, ?3, ?4, ?5, ?6);",
				series_id,
				mn.name,
				mn.author,
				mn.epub_path,
				mn.cover_path,
				order_val,
			); ins_err != nil {
				return {found = true}, Scan_Error(ins_err)
			}
			vid, _, lid_err := sqlite3.query_one(db, i64, "SELECT last_insert_rowid();")
			if lid_err != nil {
				return {found = true}, Scan_Error(lid_err)
			}
			staged_id_to_db_id[mn.staged_id] = vid
		}
	}

	cover_volume_id := i64(0)
	final_custom_cover := ""
	final_cover_mode := "latest"
	final_cover_author := ""
	old_custom_cover := s.custom_cover_path

	if input.cover_mode == "custom" {
		final_cover_mode = "custom"
		if len(new_custom_cover) > 0 {
			final_custom_cover = new_custom_cover
		} else {
			final_custom_cover = s.custom_cover_path
		}
	} else if input.cover_mode == "epub_image" {
		final_cover_mode = "epub_image"
		if len(new_custom_cover) > 0 {
			final_custom_cover = new_custom_cover
		} else {
			final_custom_cover = s.custom_cover_path
		}
	} else if input.cover_mode == "title_author" {
		final_cover_mode = "title_author"
		final_cover_author = strings.trim_space(input.cover_author)
		final_custom_cover = new_custom_cover
	} else if input.cover_mode == "volume" {
		if strings.has_prefix(input.cover_ref, "vol:") {
			if vid, ok := strconv.parse_i64_of_base(input.cover_ref[4:], 10); ok && kept_existing[vid] {
				cover_volume_id = vid
				final_cover_mode = "volume"
			}
		} else if strings.has_prefix(input.cover_ref, "staged:") {
			if vid, ok := staged_id_to_db_id[input.cover_ref[7:]]; ok {
				cover_volume_id = vid
				final_cover_mode = "volume"
			}
		}
	}

	priv_val := i64(1) if input.is_private else i64(0)
	if u_err := sqlite3.exec(
		db,
		"UPDATE series SET name = ?1, is_private = ?2, cover_volume_id = ?3, custom_cover_path = ?4, cover_mode = ?5, cover_author = ?6 WHERE id = ?7;",
		series_name,
		priv_val,
		cover_volume_id,
		final_custom_cover,
		final_cover_mode,
		final_cover_author,
		series_id,
	); u_err != nil {
		return {found = true}, Scan_Error(u_err)
	}

	if meta_err := update_series_metadata(db, series_id); meta_err != nil {
		return {found = true}, meta_err
	}

	if com_err := sqlite3.exec(db, "COMMIT;"); com_err != nil {
		return {found = true}, Scan_Error(com_err)
	}
	in_tx = false
	rollback_new = false

	for ep in removed_epubs {
		_ = os.remove(ep)
	}
	for cp in removed_covers {
		_ = remove_cover_if_unused(db, cp)
	}
	if len(old_custom_cover) > 0 && old_custom_cover != final_custom_cover {
		_ = remove_cover_if_unused(db, old_custom_cover)
	}
	if sess_loaded {
		delete_upload_session(staging_root, sess.id)
	}

	return {found = true}, nil
}

delete_series_and_files :: proc(db: ^sqlite3.Sqlite3, library_dir: string, series_id: i64) -> (found: bool, err: Scan_Error) {
	arena: mem.Dynamic_Arena
	mem.dynamic_arena_init(&arena)
	defer mem.dynamic_arena_destroy(&arena)
	arena_alloc := mem.dynamic_arena_allocator(&arena)

	s, s_found, g_err := get_series(db, series_id, arena_alloc)
	if g_err != nil {
		return false, g_err
	}
	if !s_found {
		return false, nil
	}

	if del_err := sqlite3.exec(db, "DELETE FROM series WHERE id = ?1;", series_id); del_err != nil {
		return true, del_err
	}

	for v in s.volumes {
		if len(v.epub_path) > 0 {
			_ = os.remove(v.epub_path)
		}
		if len(v.cover_path) > 0 {
			_ = remove_cover_if_unused(db, v.cover_path)
		}
	}
	if len(s.custom_cover_path) > 0 {
		_ = remove_cover_if_unused(db, s.custom_cover_path)
	}

	if len(s.dir_name) > 0 {
		clean_lib := strings.trim_right(library_dir, "/\\")
		series_dir := fmt.tprintf("%s/%s", clean_lib, s.dir_name)
		if entries, r_err := os.read_all_directory_by_path(series_dir, arena_alloc); r_err == nil {
			has_epubs := false
			for fi in entries {
				if fi.type == .Regular && is_epub_file(fi.name) {
					has_epubs = true
					break
				}
			}
			if !has_epubs {
				_ = os.remove_all(series_dir)
			}
		}
	}

	return true, nil
}
