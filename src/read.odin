package main

import "core:fmt"
import "core:strings"
import "../epub"

READ_PAGE_TEMPLATE :: #load("../views/read.html", string)

Chapter_Entry :: struct {
	label:    string,
	path:     string,
	fragment: string,
}

is_external_uri :: proc(uri: string) -> bool {
	trimmed := strings.trim_space(uri)
	if len(trimmed) == 0 {
		return false
	}
	lower := strings.to_lower(trimmed, context.temp_allocator)
	return strings.has_prefix(lower, "http://") ||
		strings.has_prefix(lower, "https://") ||
		strings.has_prefix(lower, "mailto:") ||
		strings.has_prefix(lower, "data:") ||
		strings.has_prefix(lower, "javascript:") ||
		strings.has_prefix(lower, "//")
}

collect_toc_chapters :: proc(entries: []epub.Toc_Entry, out: ^[dynamic]Chapter_Entry) {
	for entry in entries {
		if len(entry.path) > 0 && !is_external_uri(entry.path) {
			append(out, Chapter_Entry{
				label    = entry.label,
				path     = entry.path,
				fragment = entry.fragment,
			})
		}
		if len(entry.children) > 0 {
			collect_toc_chapters(entry.children, out)
		}
	}
}

flatten_book_chapters :: proc(book: ^epub.Book, allocator := context.temp_allocator) -> []Chapter_Entry {
	list := make([dynamic]Chapter_Entry, allocator)
	collect_toc_chapters(book.toc, &list)
	if len(list) == 0 {
		for _, i in book.spine {
			item, ok := epub.spine_manifest_item(book, i)
			if !ok || len(item.path) == 0 {
				continue
			}
			append(&list, Chapter_Entry{
				label = fmt.aprintf("Section %d", len(list) + 1, allocator = allocator),
				path  = item.path,
			})
		}
	}
	return list[:]
}

find_spine_index :: proc(book: ^epub.Book, archive_path: string) -> int {
	norm := epub.normalize_archive_path(archive_path, context.temp_allocator)
	manifest_idx, ok := book.manifest_by_path[norm]
	if !ok {
		return -1
	}
	for sp, i in book.spine {
		if sp.manifest_index == manifest_idx {
			return i
		}
	}
	return -1
}

chapter_spine_range :: proc(book: ^epub.Book, chapters: []Chapter_Entry, chapter_idx_zero_based: int) -> (start_spine: int, end_spine: int) {
	start_spine = find_spine_index(book, chapters[chapter_idx_zero_based].path)
	if start_spine < 0 {
		return -1, -1
	}
	end_spine = len(book.spine)
	for other in chapters {
		other_spine := find_spine_index(book, other.path)
		if other_spine > start_spine && other_spine < end_spine {
			end_spine = other_spine
		}
	}
	return start_spine, end_spine
}

encode_url_path :: proc(path: string, allocator := context.temp_allocator) -> string {
	sb := strings.builder_make(0, len(path), allocator)
	for i := 0; i < len(path); i += 1 {
		b := path[i]
		is_safe := (b >= 'a' && b <= 'z') ||
			(b >= 'A' && b <= 'Z') ||
			(b >= '0' && b <= '9') ||
			b == '-' || b == '_' || b == '.' || b == '~' || b == '/'
		if is_safe {
			strings.write_byte(&sb, b)
		} else {
			fmt.sbprintf(&sb, "%%%02X", b)
		}
	}
	return strings.to_string(sb)
}

format_chapter_href :: proc(volume_id: i64, chapter_num: int, fragment: string, allocator := context.temp_allocator) -> string {
	if len(fragment) > 0 {
		return fmt.aprintf("/read/%d/%d#%s", volume_id, chapter_num, encode_url_path(fragment, context.temp_allocator), allocator = allocator)
	}
	return fmt.aprintf("/read/%d/%d", volume_id, chapter_num, allocator = allocator)
}

decode_basic_xml_entities :: proc(s: string, allocator := context.temp_allocator) -> string {
	if strings.index_byte(s, '&') < 0 {
		return strings.clone(s, allocator)
	}
	sb := strings.builder_make(0, len(s), allocator)
	i := 0
	for i < len(s) {
		if s[i] == '&' {
			rest := s[i:]
			if strings.has_prefix(rest, "&amp;") {
				strings.write_byte(&sb, '&')
				i += 5
				continue
			}
			if strings.has_prefix(rest, "&quot;") {
				strings.write_byte(&sb, '"')
				i += 6
				continue
			}
			if strings.has_prefix(rest, "&#39;") {
				strings.write_byte(&sb, '\'')
				i += 5
				continue
			}
			if strings.has_prefix(rest, "&apos;") {
				strings.write_byte(&sb, '\'')
				i += 6
				continue
			}
			if strings.has_prefix(rest, "&lt;") {
				strings.write_byte(&sb, '<')
				i += 4
				continue
			}
			if strings.has_prefix(rest, "&gt;") {
				strings.write_byte(&sb, '>')
				i += 4
				continue
			}
		}
		strings.write_byte(&sb, s[i])
		i += 1
	}
	return strings.to_string(sb)
}

is_ascii_ws :: proc(b: u8) -> bool {
	return b == ' ' || b == '\t' || b == '\r' || b == '\n'
}

is_ascii_alpha :: proc(b: u8) -> bool {
	return (b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z')
}

extract_body_inner_html :: proc(raw: string) -> string {
	input := raw
	if len(input) >= 3 && input[0] == 0xEF && input[1] == 0xBB && input[2] == 0xBF {
		input = input[3:]
	}
	n := len(input)
	body_open_end := -1
	i := 0
	for i + 5 <= n {
		if input[i] == '<' && strings.equal_fold(input[i+1:i+5], "body") {
			if i + 5 == n || is_ascii_ws(input[i+5]) || input[i+5] == '>' || input[i+5] == '/' {
				j := i + 5
				quote := u8(0)
				self_closing := false
				for j < n {
					c := input[j]
					if quote != 0 {
						if c == quote {
							quote = 0
						}
						j += 1
					} else {
						if c == '"' || c == '\'' {
							quote = c
							j += 1
						} else if c == '>' {
							if j > i + 5 && input[j-1] == '/' {
								self_closing = true
							}
							j += 1
							body_open_end = j
							break
						} else {
							j += 1
						}
					}
				}
				if self_closing {
					return ""
				}
				if body_open_end >= 0 {
					break
				}
			}
		}
		i += 1
	}
	if body_open_end < 0 {
		return input
	}
	body_close_start := n
	k := n - 6
	for k >= body_open_end {
		if input[k] == '<' && input[k+1] == '/' && strings.equal_fold(input[k+2:k+6], "body") {
			after := k + 6
			for after < n && is_ascii_ws(input[after]) {
				after += 1
			}
			if after < n && input[after] == '>' {
				body_close_start = k
				break
			}
		}
		k -= 1
	}
	return input[body_open_end:body_close_start]
}

is_void_html_tag :: proc(tag_lower: string) -> bool {
	switch tag_lower {
	case "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr":
		return true
	}
	return false
}

find_chapter_index_for_target :: proc(chapters: []Chapter_Entry, archive_path: string, fragment: string) -> int {
	norm := epub.normalize_archive_path(archive_path, context.temp_allocator)
	if len(fragment) > 0 {
		for ch, idx in chapters {
			if epub.normalize_archive_path(ch.path, context.temp_allocator) == norm && ch.fragment == fragment {
				return idx + 1
			}
		}
	}
	for ch, idx in chapters {
		if epub.normalize_archive_path(ch.path, context.temp_allocator) == norm {
			return idx + 1
		}
	}
	return 0
}

skip_raw_element :: proc(html: string, start: int, tag_lower: string) -> int {
	n := len(html)
	i := start
	quote := u8(0)
	self_closing := false
	found_gt := false
	for i < n {
		c := html[i]
		if quote != 0 {
			if c == quote {
				quote = 0
			}
			i += 1
		} else {
			if c == '"' || c == '\'' {
				quote = c
				i += 1
			} else if c == '>' {
				if i > start && html[i-1] == '/' {
					self_closing = true
				}
				i += 1
				found_gt = true
				break
			} else {
				i += 1
			}
		}
	}
	if !found_gt || self_closing {
		return i
	}
	tag_len := len(tag_lower)
	for i + 2 + tag_len < n {
		if html[i] == '<' && html[i+1] == '/' && strings.equal_fold(html[i+2:i+2+tag_len], tag_lower) {
			j := i + 2 + tag_len
			for j < n && is_ascii_ws(html[j]) {
				j += 1
			}
			if j < n && html[j] == '>' {
				return j + 1
			}
		}
		i += 1
	}
	return n
}

rewrite_chapter_html :: proc(html: string, base_path: string, volume_id: i64, chapters: []Chapter_Entry, allocator := context.temp_allocator, para_counter: ^int = nil) -> string {
	sb := strings.builder_make(0, len(html), allocator)
	svg_depth := 0
	local_para_counter := 0
	p_counter := para_counter if para_counter != nil else &local_para_counter
	n := len(html)
	pos := 0

	for pos < n {
		lt_rel := strings.index_byte(html[pos:], '<')
		if lt_rel < 0 {
			strings.write_string(&sb, html[pos:])
			break
		}
		if lt_rel > 0 {
			strings.write_string(&sb, html[pos:pos+lt_rel])
			pos += lt_rel
		}
		if pos + 1 >= n {
			strings.write_byte(&sb, '<')
			break
		}

		if strings.has_prefix(html[pos:], "<!--") {
			end_rel := strings.index(html[pos+4:], "-->")
			if end_rel < 0 {
				pos = n
			} else {
				pos += 4 + end_rel + 3
			}
			continue
		}

		if html[pos+1] == '!' || html[pos+1] == '?' {
			gt_rel := strings.index_byte(html[pos+2:], '>')
			if gt_rel < 0 {
				pos = n
			} else {
				pos += 2 + gt_rel + 1
			}
			continue
		}

		if html[pos+1] == '/' {
			name_start := pos + 2
			i := name_start
			for i < n && !is_ascii_ws(html[i]) && html[i] != '>' && html[i] != '/' {
				i += 1
			}
			tag_name := html[name_start:i]
			gt_rel := strings.index_byte(html[i:], '>')
			end_pos := n
			if gt_rel >= 0 {
				end_pos = i + gt_rel + 1
			}
			if strings.equal_fold(tag_name, "svg") && svg_depth > 0 {
				svg_depth -= 1
			}
			strings.write_string(&sb, html[pos:end_pos])
			pos = end_pos
			continue
		}

		if !is_ascii_alpha(html[pos+1]) {
			strings.write_byte(&sb, '<')
			pos += 1
			continue
		}

		name_start := pos + 1
		i := name_start
		for i < n && !is_ascii_ws(html[i]) && html[i] != '>' && html[i] != '/' {
			i += 1
		}
		tag_name := html[name_start:i]
		tag_lower := strings.to_lower(tag_name, context.temp_allocator)

		if tag_lower == "script" || tag_lower == "style" {
			pos = skip_raw_element(html, i, tag_lower)
			continue
		}

		strings.write_byte(&sb, '<')
		strings.write_string(&sb, tag_name)

		self_closing := false
		closed := false
		has_id := false

		for i < n {
			ws_start := i
			for i < n && is_ascii_ws(html[i]) {
				i += 1
			}
			if i >= n {
				strings.write_string(&sb, html[ws_start:i])
				break
			}
			if html[i] == '>' {
				strings.write_string(&sb, html[ws_start:i])
				i += 1
				closed = true
				break
			}
			if html[i] == '/' {
				if i + 1 < n && html[i+1] == '>' {
					strings.write_string(&sb, html[ws_start:i])
					i += 2
					self_closing = true
					closed = true
					break
				}
				strings.write_string(&sb, html[ws_start:i+1])
				i += 1
				continue
			}

			strings.write_string(&sb, html[ws_start:i])

			attr_start := i
			for i < n && !is_ascii_ws(html[i]) && html[i] != '=' && html[i] != '>' && html[i] != '/' {
				i += 1
			}
			attr_name := html[attr_start:i]
			if len(attr_name) == 0 {
				strings.write_byte(&sb, html[i])
				i += 1
				continue
			}
			after_name := i
			for i < n && is_ascii_ws(html[i]) {
				i += 1
			}
			if i >= n || html[i] != '=' {
				strings.write_string(&sb, attr_name)
				i = after_name
				continue
			}

			i += 1
			for i < n && is_ascii_ws(html[i]) {
				i += 1
			}
			val_inner := ""
			if i < n && (html[i] == '"' || html[i] == '\'') {
				quote := html[i]
				i += 1
				val_start := i
				for i < n && html[i] != quote {
					i += 1
				}
				val_inner = html[val_start:i]
				if i < n && html[i] == quote {
					i += 1
				}
			} else {
				val_start := i
				for i < n && !is_ascii_ws(html[i]) && html[i] != '>' {
					if html[i] == '/' && i + 1 < n && html[i+1] == '>' {
						break
					}
					i += 1
				}
				val_inner = html[val_start:i]
			}
			attr_end := i

			attr_lower := strings.to_lower(attr_name, context.temp_allocator)
			decoded_val := decode_basic_xml_entities(val_inner, context.temp_allocator)
			trimmed_val := strings.trim_space(decoded_val)

			if attr_lower == "id" && len(trimmed_val) > 0 {
				has_id = true
			}

			is_asset := ((tag_lower == "img" || tag_lower == "source" || tag_lower == "video" || tag_lower == "audio") && attr_lower == "src") ||
				(tag_lower == "video" && attr_lower == "poster") ||
				(tag_lower == "image" && (attr_lower == "xlink:href" || attr_lower == "href"))

			if is_asset && len(trimmed_val) > 0 && trimmed_val[0] != '#' && !is_external_uri(trimmed_val) {
				resolved, _ := epub.resolve_href(base_path, trimmed_val, context.temp_allocator)
				new_url := fmt.tprintf("/epub/%d/%s", volume_id, encode_url_path(resolved, context.temp_allocator))
				strings.write_string(&sb, attr_name)
				strings.write_string(&sb, `="`)
				strings.write_string(&sb, escape_html(new_url))
				strings.write_byte(&sb, '"')
				continue
			}

			if tag_lower == "a" && attr_lower == "href" && len(trimmed_val) > 0 && trimmed_val[0] != '#' && !is_external_uri(trimmed_val) {
				resolved, frag := epub.resolve_href(base_path, trimmed_val, context.temp_allocator)
				ch_num := find_chapter_index_for_target(chapters, resolved, frag)
				if ch_num > 0 {
					new_url := format_chapter_href(volume_id, ch_num, frag, context.temp_allocator)
					strings.write_string(&sb, attr_name)
					strings.write_string(&sb, `="`)
					strings.write_string(&sb, escape_html(new_url))
					strings.write_byte(&sb, '"')
					continue
				}
			}

			strings.write_string(&sb, html[attr_start:attr_end])
		}

		if closed {
			if tag_lower == "p" && svg_depth == 0 {
				p_counter^ += 1
				if !has_id {
					fmt.sbprintf(&sb, ` id="para-%d"`, p_counter^)
				}
			}
			if self_closing {
				if svg_depth == 0 && !is_void_html_tag(tag_lower) && tag_lower != "svg" {
					strings.write_string(&sb, "></")
					strings.write_string(&sb, tag_name)
					strings.write_byte(&sb, '>')
				} else {
					strings.write_string(&sb, "/>")
				}
			} else {
				if tag_lower == "svg" {
					svg_depth += 1
				}
				strings.write_byte(&sb, '>')
			}
		}
		pos = i
	}

	return strings.to_string(sb)
}

load_chapter_content :: proc(book: ^epub.Book, volume_id: i64, chapters: []Chapter_Entry, chapter_index: int, allocator := context.temp_allocator) -> (content_html: string, err: epub.Error) {
	sb := strings.builder_make(allocator)
	para_counter := 0
	start_spine, end_spine := chapter_spine_range(book, chapters, chapter_index - 1)
	if start_spine >= 0 {
		wrote_any := false
		for k in start_spine ..< end_spine {
			item, ok := epub.spine_manifest_item(book, k)
			if !ok {
				continue
			}
			if k > start_spine && epub.has_property(item.properties, "nav") {
				continue
			}
			raw_bytes, read_err := epub.read_manifest_item(book, item, context.temp_allocator)
			if read_err != nil {
				return "", read_err
			}
			body := extract_body_inner_html(string(raw_bytes))
			rewritten := rewrite_chapter_html(body, item.path, volume_id, chapters, context.temp_allocator, &para_counter)
			if wrote_any && len(rewritten) > 0 {
				strings.write_byte(&sb, '\n')
			}
			strings.write_string(&sb, rewritten)
			wrote_any = true
		}
	} else {
		target := chapters[chapter_index - 1]
		raw_bytes, read_err := epub.read_resource(book, target.path, context.temp_allocator)
		if read_err != nil {
			return "", read_err
		}
		body := extract_body_inner_html(string(raw_bytes))
		rewritten := rewrite_chapter_html(body, target.path, volume_id, chapters, context.temp_allocator, &para_counter)
		strings.write_string(&sb, rewritten)
	}
	return strings.to_string(sb), nil
}

render_reader_complete_control :: proc(volume_id: i64, chapter_num: int, completed: bool, logged_in: bool) -> string {
	if !logged_in || chapter_num <= 0 {
		return ""
	}
	cls := " completed" if completed else ""
	pressed := "true" if completed else "false"
	label := "Completed" if completed else "Mark Chapter Completed"
	return fmt.tprintf(
		`<form id="reader-complete-control" class="reader-complete-form" method="post" action="/read/%d/%d/toggle" data-on:submit__prevent="@post('/read/%d/%d/toggle')"><button type="submit" class="reader-complete-btn%s" aria-pressed="%s"><span class="check-mark">&#10003;</span><span>%s</span></button></form>`,
		volume_id,
		chapter_num,
		volume_id,
		chapter_num,
		cls,
		pressed,
		label,
	)
}

write_reader_toc_link :: proc(
	sb: ^strings.Builder,
	volume_id: i64,
	ch_num: int,
	current_chapter: int,
	label: string,
	fragment: string,
	progress_map: ^map[Chapter_Key]Chapter_Progress,
	logged_in: bool,
) {
	is_current := ch_num == current_chapter
	prog := Chapter_Progress{}
	has_prog := false
	if progress_map != nil {
		prog, has_prog = progress_map[Chapter_Key{volume_id = volume_id, chapter = i64(ch_num)}]
	}
	is_completed := logged_in && has_prog && prog.completed
	is_in_progress := logged_in && has_prog && !prog.completed && len(prog.paragraph_id) > 0
	href := format_chapter_href(volume_id, ch_num, fragment, context.temp_allocator)
	if logged_in && !is_current {
		para_id := prog.paragraph_id if has_prog else ""
		href = format_progress_href(volume_id, ch_num, fragment, para_id, is_completed, context.temp_allocator)
	}
	cls := strings.builder_make(context.temp_allocator)
	strings.write_string(&cls, "reader-toc-link")
	if is_current {
		strings.write_string(&cls, " current")
	}
	if is_completed {
		strings.write_string(&cls, " completed")
	} else if is_in_progress {
		strings.write_string(&cls, " in-progress")
	}
	aria_attr := ` aria-current="page"` if is_current else ""
	fmt.sbprintf(
		sb,
		`<a id="reader-toc-link-%d" class="%s" href="%s"%s><span class="reader-toc-label">%s</span></a>`,
		ch_num,
		strings.to_string(cls),
		escape_html(href),
		aria_attr,
		escape_html(label),
	)
}

write_reader_toc_list :: proc(
	sb: ^strings.Builder,
	volume_id: i64,
	entries: []epub.Toc_Entry,
	chapter_counter: ^int,
	current_chapter: int,
	progress_map: ^map[Chapter_Key]Chapter_Progress,
	logged_in: bool,
) {
	if len(entries) == 0 {
		return
	}
	strings.write_string(sb, `<ul class="reader-toc-list">`)
	for entry in entries {
		strings.write_string(sb, "<li>")
		if len(entry.path) > 0 && !is_external_uri(entry.path) {
			chapter_counter^ += 1
			write_reader_toc_link(sb, volume_id, chapter_counter^, current_chapter, entry.label, entry.fragment, progress_map, logged_in)
		} else {
			fmt.sbprintf(sb, `<span class="reader-toc-group">%s</span>`, escape_html(entry.label))
		}
		if len(entry.children) > 0 {
			write_reader_toc_list(sb, volume_id, entry.children, chapter_counter, current_chapter, progress_map, logged_in)
		}
		strings.write_string(sb, "</li>")
	}
	strings.write_string(sb, "</ul>")
}

render_reader_toc :: proc(
	volume_id: i64,
	current_chapter: int,
	toc: []epub.Toc_Entry,
	chapters: []Chapter_Entry,
	progress_items: []Chapter_Progress,
	logged_in: bool,
) -> string {
	if len(toc) == 0 && len(chapters) == 0 {
		return ""
	}
	progress_map := make(map[Chapter_Key]Chapter_Progress, context.temp_allocator)
	if logged_in {
		for item in progress_items {
			progress_map[Chapter_Key{volume_id = item.volume_id, chapter = item.chapter}] = item
		}
	}
	sb := strings.builder_make(context.temp_allocator)
	strings.write_string(&sb, `<aside id="reader-toc" aria-label="Table of Contents"><details open><summary class="reader-toc-summary"><h2 class="reader-toc-title">Table of Contents</h2></summary><nav class="reader-toc-nav">`)
	if len(toc) > 0 {
		chapter_counter := 0
		write_reader_toc_list(&sb, volume_id, toc, &chapter_counter, current_chapter, &progress_map, logged_in)
	} else {
		strings.write_string(&sb, `<ul class="reader-toc-list">`)
		for ch, idx in chapters {
			strings.write_string(&sb, "<li>")
			write_reader_toc_link(&sb, volume_id, idx + 1, current_chapter, ch.label, ch.fragment, &progress_map, logged_in)
			strings.write_string(&sb, "</li>")
		}
		strings.write_string(&sb, "</ul>")
	}
	strings.write_string(&sb, `</nav></details><button type="button" id="reader-toc-close" class="reader-toc-close" aria-label="Close Table of Contents">&times;</button></aside><div id="reader-toc-backdrop" class="reader-toc-backdrop" hidden></div><button type="button" id="reader-toc-fab" class="reader-toc-fab" aria-controls="reader-toc" aria-expanded="false" aria-label="Open Table of Contents" hidden><svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" aria-hidden="true"><line x1="4" y1="6" x2="20" y2="6"/><line x1="4" y1="12" x2="20" y2="12"/><line x1="4" y1="18" x2="20" y2="18"/></svg></button>`)
	return strings.to_string(sb)
}

render_read :: proc(
	vol: Volume_Detail,
	chapter_label: string,
	content_html: string,
	prev_href: string,
	next_href: string,
	user: ^User = nil,
	chapter_num: int = 0,
	completed: bool = false,
	toc: []epub.Toc_Entry = nil,
	chapters: []Chapter_Entry = nil,
	progress_items: []Chapter_Progress = nil,
	allow_registration: bool = true,
) -> string {
	prev_html := `<span class="reader-prev"></span>`
	if len(prev_href) > 0 {
		prev_html = fmt.tprintf(`<a class="reader-prev" href="%s">&lt;Prev</a>`, escape_html(prev_href))
	}
	next_html := `<span class="reader-next"></span>`
	if len(next_href) > 0 {
		next_html = fmt.tprintf(`<a class="reader-next" href="%s">Next&gt;</a>`, escape_html(next_href))
	}
	escaped_series := escape_html(vol.series_name)
	escaped_volume := escape_html(vol.name)
	escaped_chapter := escape_html(chapter_label)
	logged_in := user != nil
	logged_in_str := "true" if logged_in else "false"
	completed_str := "true" if completed else "false"
	complete_html := render_reader_complete_control(vol.id, chapter_num, completed, logged_in)
	toc_html := render_reader_toc(vol.id, chapter_num, toc, chapters, progress_items, logged_in)
	toc_toggle_html := `<span class="reader-toc-spacer"></span>`
	if len(toc_html) > 0 {
		toc_toggle_html = `<button type="button" id="reader-toc-toggle" class="reader-toc-toggle" aria-controls="reader-toc" aria-expanded="false">Chapters</button>`
	}
	return fmt.tprintf(
		READ_PAGE_TEMPLATE,
		escaped_chapter,
		escaped_volume,
		vol.id,
		chapter_num,
		logged_in_str,
		completed_str,
		render_site_header(user, allow_registration),
		toc_html,
		vol.series_id,
		escaped_chapter,
		vol.series_id,
		escaped_series,
		escaped_volume,
		escaped_chapter,
		prev_html,
		toc_toggle_html,
		next_html,
		content_html,
		complete_html,
		prev_html,
		next_html,
	)
}