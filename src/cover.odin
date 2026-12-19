package main

import "core:crypto"
import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"
import "../epub"

Epub_Image_Entry :: struct {
	path:       string,
	name:       string,
	media_type: string,
}

destroy_epub_image_entries :: proc(entries: []Epub_Image_Entry, allocator := context.allocator) {
	for e in entries {
		delete(e.path, allocator)
		delete(e.name, allocator)
		delete(e.media_type, allocator)
	}
	delete(entries, allocator)
}

is_supported_epub_image_mime :: proc(media_type: string) -> bool {
	if strings.equal_fold(media_type, "image/jpeg") ||
	   strings.equal_fold(media_type, "image/jpg") ||
	   strings.equal_fold(media_type, "image/png") ||
	   strings.equal_fold(media_type, "image/webp") ||
	   strings.equal_fold(media_type, "image/gif") ||
	   strings.equal_fold(media_type, "image/svg+xml") {
		return true
	}
	return false
}

epub_image_mime_from_ext :: proc(path: string) -> string {
	ext := os.ext(path)
	if strings.equal_fold(ext, ".jpg") || strings.equal_fold(ext, ".jpeg") {
		return "image/jpeg"
	}
	if strings.equal_fold(ext, ".png") {
		return "image/png"
	}
	if strings.equal_fold(ext, ".webp") {
		return "image/webp"
	}
	if strings.equal_fold(ext, ".gif") {
		return "image/gif"
	}
	if strings.equal_fold(ext, ".svg") {
		return "image/svg+xml"
	}
	return ""
}

detect_image_mime_from_bytes :: proc(data: []u8) -> string {
	if len(data) >= 8 && data[0] == 0x89 && data[1] == 'P' && data[2] == 'N' && data[3] == 'G' {
		return "image/png"
	}
	if len(data) >= 3 && data[0] == 0xFF && data[1] == 0xD8 && data[2] == 0xFF {
		return "image/jpeg"
	}
	if len(data) >= 4 && data[0] == 'G' && data[1] == 'I' && data[2] == 'F' && data[3] == '8' {
		return "image/gif"
	}
	if len(data) >= 12 && string(data[0:4]) == "RIFF" && string(data[8:12]) == "WEBP" {
		return "image/webp"
	}
	trimmed := strings.trim_space(string(data[:min(len(data), 512)]))
	if strings.contains(trimmed, "<svg") {
		return "image/svg+xml"
	}
	return ""
}

archive_path_base :: proc(path: string) -> string {
	last := strings.last_index_byte(path, '/')
	if last >= 0 && last + 1 < len(path) {
		return path[last + 1:]
	}
	return path
}

list_epub_images :: proc(epub_path: string, allocator := context.allocator) -> (images: []Epub_Image_Entry, err: Scan_Error) {
	book, open_err := epub.open(epub_path)
	if open_err != nil {
		return nil, open_err
	}
	defer epub.close(&book)

	archive_paths, list_err := epub.list_archive_paths(&book, context.allocator)
	if list_err != nil {
		return nil, list_err
	}
	defer {
		for p in archive_paths {
			delete(p)
		}
		delete(archive_paths)
	}

	archive_set := make(map[string]bool, context.temp_allocator)
	for p in archive_paths {
		if len(p) == 0 || strings.has_suffix(p, "/") {
			continue
		}
		norm := epub.normalize_archive_path(p, context.temp_allocator)
		if len(norm) == 0 {
			continue
		}
		archive_set[norm] = true
	}

	seen := make(map[string]bool, context.temp_allocator)
	out := make([dynamic]Epub_Image_Entry, allocator)

	for item in book.manifest {
		norm := epub.normalize_archive_path(item.path, context.temp_allocator)
		if len(norm) == 0 || seen[norm] || !archive_set[norm] {
			continue
		}
		mime := ""
		if is_supported_epub_image_mime(item.media_type) {
			mime = item.media_type
		} else {
			mime = epub_image_mime_from_ext(norm)
		}
		if len(mime) == 0 {
			continue
		}
		seen[norm] = true
		append(&out, Epub_Image_Entry{
			path       = strings.clone(norm, allocator),
			name       = strings.clone(archive_path_base(norm), allocator),
			media_type = strings.clone(mime, allocator),
		})
	}

	extras := make([dynamic]Epub_Image_Entry, context.temp_allocator)
	for p in archive_paths {
		if len(p) == 0 || strings.has_suffix(p, "/") {
			continue
		}
		norm := epub.normalize_archive_path(p, context.temp_allocator)
		if len(norm) == 0 || seen[norm] {
			continue
		}
		lower_norm := strings.to_lower(norm, context.temp_allocator)
		if strings.has_prefix(lower_norm, "__macosx/") {
			continue
		}
		base := archive_path_base(norm)
		if strings.has_prefix(base, ".") {
			continue
		}
		mime := epub_image_mime_from_ext(base)
		if len(mime) == 0 {
			continue
		}
		seen[norm] = true
		append(&extras, Epub_Image_Entry{
			path       = norm,
			name       = base,
			media_type = mime,
		})
	}

	slice.sort_by(extras[:], proc(a, b: Epub_Image_Entry) -> bool {
		return natural_less(a.path, b.path)
	})

	for ex in extras {
		append(&out, Epub_Image_Entry{
			path       = strings.clone(ex.path, allocator),
			name       = strings.clone(ex.name, allocator),
			media_type = strings.clone(ex.media_type, allocator),
		})
	}

	return out[:], nil
}

read_epub_image_bytes :: proc(
	epub_path: string,
	image_path: string,
	allocator := context.allocator,
) -> (data: []u8, media_type: string, found: bool, err: Scan_Error) {
	norm := epub.normalize_archive_path(image_path, context.temp_allocator)
	if len(norm) == 0 {
		return nil, "", false, nil
	}

	book, open_err := epub.open(epub_path)
	if open_err != nil {
		return nil, "", false, open_err
	}
	defer epub.close(&book)

	mime := ""
	if item, has_item := epub.find_manifest_by_path(&book, norm); has_item && is_supported_epub_image_mime(item.media_type) {
		mime = strings.clone(item.media_type, context.temp_allocator)
	}
	if len(mime) == 0 {
		mime = epub_image_mime_from_ext(norm)
	}
	if len(mime) == 0 {
		return nil, "", false, nil
	}

	raw, read_err := epub.read_resource(&book, norm, allocator)
	if read_err != nil {
		if e, is_epub := read_err.(epub.Epub_Error); is_epub && e == .Resource_Not_Found {
			return nil, "", false, nil
		}
		return nil, "", false, read_err
	}
	if len(raw) == 0 {
		delete(raw, allocator)
		return nil, "", false, nil
	}

	detected := detect_image_mime_from_bytes(raw)
	if len(detected) > 0 {
		mime = detected
	}

	return raw, strings.clone(mime, allocator), true, nil
}

write_cover_bytes_to_dir :: proc(
	covers_dir: string,
	data: []u8,
	media_type: string,
	hint_name: string,
	allocator := context.allocator,
) -> (final_path: string, err: Scan_Error) {
	if len(data) == 0 {
		return "", nil
	}
	if mk_err := ensure_dir_all(covers_dir); mk_err != nil {
		return "", mk_err
	}

	ext := cover_extension(media_type, data, hint_name)
	clean_dir := strings.trim_right(covers_dir, "/\\")

	for {
		rand_buf: [16]u8
		crypto.rand_bytes(rand_buf[:])

		hex_bytes, hex_err := hex.encode(rand_buf[:], context.allocator)
		if hex_err != nil {
			return "", hex_err
		}

		candidate := fmt.aprintf("%s/%s%s", clean_dir, string(hex_bytes), ext, allocator = allocator)
		delete(hex_bytes)

		if os.exists(candidate) {
			delete(candidate, allocator)
			continue
		}

		if write_err := os.write_entire_file(candidate, data); write_err != nil {
			delete(candidate, allocator)
			return "", write_err
		}
		return candidate, nil
	}
}

extract_epub_image_to_covers_dir :: proc(
	epub_path: string,
	image_path: string,
	covers_dir: string,
	allocator := context.allocator,
) -> (final_path: string, found: bool, err: Scan_Error) {
	data, media_type, ok, read_err := read_epub_image_bytes(epub_path, image_path, context.allocator)
	if read_err != nil {
		return "", false, read_err
	}
	if !ok {
		return "", false, nil
	}
	defer delete(data)
	defer delete(media_type)

	out_path, w_err := write_cover_bytes_to_dir(covers_dir, data, media_type, image_path, allocator)
	if w_err != nil {
		return "", false, w_err
	}
	return out_path, true, nil
}

rune_display_units :: proc(r: rune) -> int {
	if r >= 0x1100 {
		return 2
	}
	return 1
}

is_wide_breakable_rune :: proc(r: rune) -> bool {
	return r >= 0x2E80
}

string_display_units :: proc(s: string) -> int {
	total := 0
	for r in s {
		total += rune_display_units(r)
	}
	return total
}

sanitize_cover_text :: proc(raw: string, allocator := context.temp_allocator) -> string {
	sb := strings.builder_make(0, len(raw), allocator)
	prev_space := false
	for r in raw {
		if r == '\r' || r == '\n' || r == '\t' || r == ' ' {
			if !prev_space && strings.builder_len(sb) > 0 {
				strings.write_byte(&sb, ' ')
				prev_space = true
			}
			continue
		}
		if r < 32 || r == 127 {
			continue
		}
		strings.write_rune(&sb, r)
		prev_space = false
	}
	return strings.trim_space(strings.to_string(sb))
}

trim_line_to_units_with_ellipsis :: proc(line: string, max_units: int, allocator := context.temp_allocator) -> string {
	limit := max(1, max_units - 2)
	sb := strings.builder_make(0, len(line) + 3, allocator)
	units := 0
	for r in line {
		u := rune_display_units(r)
		if units + u > limit {
			break
		}
		strings.write_rune(&sb, r)
		units += u
	}
	trimmed := strings.trim_right(strings.to_string(sb), " -.,;:")
	return fmt.aprintf("%s...", trimmed, allocator = allocator)
}

wrap_cover_text :: proc(raw: string, max_units: int, max_lines: int, allocator := context.temp_allocator) -> []string {
	clean := sanitize_cover_text(raw, context.temp_allocator)
	if len(clean) == 0 || max_units <= 0 || max_lines <= 0 {
		return nil
	}

	tokens := make([dynamic]string, context.temp_allocator)
	i := 0
	for i < len(clean) {
		for i < len(clean) && clean[i] == ' ' {
			i += 1
		}
		if i >= len(clean) {
			break
		}
		start := i
		for i < len(clean) && clean[i] != ' ' {
			r, size := utf8.decode_rune_in_string(clean[i:])
			if size <= 0 {
				i += 1
				continue
			}
			if is_wide_breakable_rune(r) {
				if i > start {
					append(&tokens, clean[start:i])
				}
				append(&tokens, clean[i:i + size])
				i += size
				start = i
				continue
			}
			i += size
		}
		if i > start {
			append(&tokens, clean[start:i])
		}
	}

	lines := make([dynamic]string, allocator)
	cur := strings.builder_make(0, max_units * 2, context.temp_allocator)
	cur_units := 0
	cur_last_wide := false
	truncated := false

	for tok_idx := 0; tok_idx < len(tokens); tok_idx += 1 {
		tok := tokens[tok_idx]
		tok_units := string_display_units(tok)
		first_rune, _ := utf8.decode_rune_in_string(tok)
		tok_wide := is_wide_breakable_rune(first_rune)
		need_space := cur_units > 0 && !(cur_last_wide && tok_wide)
		add_units := tok_units + (1 if need_space else 0)

		if cur_units > 0 && cur_units + add_units > max_units {
			if len(lines) + 1 >= max_lines {
				truncated = true
				break
			}
			append(&lines, strings.clone(strings.to_string(cur), allocator))
			strings.builder_reset(&cur)
			cur_units = 0
			cur_last_wide = false
			need_space = false
		}

		if tok_units > max_units && cur_units == 0 {
			chunk := strings.builder_make(0, max_units * 2, context.temp_allocator)
			chunk_units := 0
			for r in tok {
				u := rune_display_units(r)
				if chunk_units > 0 && chunk_units + u > max_units {
					if len(lines) + 1 >= max_lines {
						truncated = true
						break
					}
					append(&lines, strings.clone(strings.to_string(chunk), allocator))
					strings.builder_reset(&chunk)
					chunk_units = 0
				}
				strings.write_rune(&chunk, r)
				chunk_units += u
			}
			if truncated {
				if strings.builder_len(chunk) > 0 {
					strings.write_string(&cur, strings.to_string(chunk))
					cur_units = chunk_units
				}
				break
			}
			if strings.builder_len(chunk) > 0 {
				strings.write_string(&cur, strings.to_string(chunk))
				cur_units = chunk_units
				cur_last_wide = tok_wide
			}
			continue
		}

		if need_space {
			strings.write_byte(&cur, ' ')
			cur_units += 1
		}
		strings.write_string(&cur, tok)
		cur_units += tok_units
		cur_last_wide = tok_wide
	}

	if strings.builder_len(cur) > 0 {
		line_str := strings.to_string(cur)
		if truncated {
			append(&lines, trim_line_to_units_with_ellipsis(line_str, max_units, allocator))
		} else {
			append(&lines, strings.clone(line_str, allocator))
		}
	} else if truncated && len(lines) > 0 {
		last := lines[len(lines) - 1]
		lines[len(lines) - 1] = trim_line_to_units_with_ellipsis(last, max_units, allocator)
		delete(last, allocator)
	}

	return lines[:]
}

generate_title_author_cover_svg :: proc(title: string, author: string, allocator := context.allocator) -> string {
	clean_title := sanitize_cover_text(title, context.temp_allocator)
	if len(clean_title) == 0 {
		clean_title = "Untitled Novel"
	}
	clean_author := sanitize_cover_text(author, context.temp_allocator)

	title_units := string_display_units(clean_title)
	title_font := 48
	title_max_units := 14
	title_line_height := 62
	title_max_lines := 6
	if title_units > 90 {
		title_font = 28
		title_max_units = 24
		title_line_height = 38
		title_max_lines = 8
	} else if title_units > 52 {
		title_font = 34
		title_max_units = 20
		title_line_height = 46
		title_max_lines = 7
	} else if title_units > 22 {
		title_font = 42
		title_max_units = 16
		title_line_height = 54
		title_max_lines = 6
	}

	title_lines := wrap_cover_text(clean_title, title_max_units, title_max_lines, context.temp_allocator)

	author_font := 24
	author_max_units := 26
	author_line_height := 34
	if string_display_units(clean_author) > 48 {
		author_font = 20
		author_max_units = 32
		author_line_height = 28
	}
	author_lines := wrap_cover_text(clean_author, author_max_units, 3, context.temp_allocator)

	title_block_h := len(title_lines) * title_line_height
	author_block_h := len(author_lines) * author_line_height
	divider_gap := 46 if len(author_lines) > 0 else 0
	total_h := title_block_h + divider_gap + author_block_h

	center_y := 440
	start_y := center_y - total_h / 2 + title_font / 2
	if start_y < 170 {
		start_y = 170
	}

	sb := strings.builder_make(0, 2048, allocator)
	strings.write_string(&sb, `<?xml version="1.0" encoding="UTF-8"?>`)
	strings.write_string(&sb, `<svg xmlns="http://www.w3.org/2000/svg" width="600" height="900" viewBox="0 0 600 900">`)
	strings.write_string(&sb, `<defs><linearGradient id="bg" x1="0" y1="0" x2="1" y2="1"><stop offset="0%" stop-color="#232336"/><stop offset="55%" stop-color="#1e1e2e"/><stop offset="100%" stop-color="#161622"/></linearGradient></defs>`)
	strings.write_string(&sb, `<rect width="600" height="900" fill="url(#bg)"/>`)
	strings.write_string(&sb, `<rect x="0" y="0" width="38" height="900" fill="#11111b" opacity="0.65"/>`)
	strings.write_string(&sb, `<line x1="38" y1="0" x2="38" y2="900" stroke="#313244" stroke-width="2"/>`)
	strings.write_string(&sb, `<rect x="58" y="36" width="506" height="828" rx="4" fill="none" stroke="#45475a" stroke-width="1.5"/>`)
	strings.write_string(&sb, `<rect x="68" y="46" width="486" height="808" rx="2" fill="none" stroke="#313244" stroke-width="1"/>`)
	strings.write_string(&sb, `<line x1="256" y1="96" x2="366" y2="96" stroke="#b4befe" stroke-width="1.5" opacity="0.45"/>`)
	strings.write_string(&sb, `<polygon points="311,90 317,96 311,102 305,96" fill="#cba6f7" opacity="0.85"/>`)
	strings.write_string(&sb, `<line x1="256" y1="804" x2="366" y2="804" stroke="#b4befe" stroke-width="1.5" opacity="0.45"/>`)
	strings.write_string(&sb, `<polygon points="311,798 317,804 311,810 305,804" fill="#cba6f7" opacity="0.85"/>`)

	fmt.sbprintf(
		&sb,
		`<text x="311" y="%d" text-anchor="middle" font-family="Georgia, Cambria, 'Times New Roman', serif" font-size="%d" font-weight="600" fill="#cdd6f4">`,
		start_y,
		title_font,
	)
	for line, idx in title_lines {
		dy := 0 if idx == 0 else title_line_height
		fmt.sbprintf(&sb, `<tspan x="311" dy="%d">%s</tspan>`, dy, escape_html(line, context.temp_allocator))
	}
	strings.write_string(&sb, `</text>`)

	if len(author_lines) > 0 {
		div_y := start_y + (len(title_lines) - 1) * title_line_height + 36
		fmt.sbprintf(&sb, `<line x1="251" y1="%d" x2="371" y2="%d" stroke="#cba6f7" stroke-width="2" opacity="0.75"/>`, div_y, div_y)
		author_y := div_y + 42
		fmt.sbprintf(
			&sb,
			`<text x="311" y="%d" text-anchor="middle" font-family="system-ui, -apple-system, 'Segoe UI', Roboto, sans-serif" font-size="%d" font-weight="500" fill="#bac2de">`,
			author_y,
			author_font,
		)
		for line, idx in author_lines {
			dy := 0 if idx == 0 else author_line_height
			fmt.sbprintf(&sb, `<tspan x="311" dy="%d">%s</tspan>`, dy, escape_html(line, context.temp_allocator))
		}
		strings.write_string(&sb, `</text>`)
	}

	strings.write_string(&sb, `</svg>`)
	return strings.to_string(sb)
}

write_title_author_cover_to_dir :: proc(
	covers_dir: string,
	title: string,
	author: string,
	allocator := context.allocator,
) -> (final_path: string, err: Scan_Error) {
	svg := generate_title_author_cover_svg(title, author, context.allocator)
	defer delete(svg)
	return write_cover_bytes_to_dir(covers_dir, transmute([]u8)svg, "image/svg+xml", "cover.svg", allocator)
}
