#+private
package epub

import "core:encoding/xml"
import "core:strconv"
import "core:strings"

NCX_MEDIA_TYPE :: "application/x-dtbncx+xml"

// Parse navigation documents: prefers EPUB 3 `nav` document, falls back to EPUB 2 `toc.ncx`.
// Also merges OPF `<guide>` landmarks if no landmarks were parsed from `nav.xhtml`.
parse_navigation :: proc(book: ^Book, guide_landmarks: []Landmark, warnings: ^[dynamic]Warning) {
	nav_item := find_epub3_nav_item(book)
	ncx_item := find_epub2_ncx_item(book)

	parsed_toc := false
	parsed_landmarks := false
	parsed_page_list := false

	if nav_item != nil {
		if ok := parse_epub3_nav(book, nav_item.path, warnings); ok {
			book.nav_source = .EPUB3_Nav
			parsed_toc = len(book.toc) > 0
			parsed_landmarks = len(book.landmarks) > 0
			parsed_page_list = len(book.page_list) > 0
		}
	}

	// Fallback to NCX if EPUB 3 nav wasn't found, failed to parse, or yielded no TOC entries.
	if !parsed_toc && ncx_item != nil {
		if ok := parse_epub2_ncx(book, ncx_item.path, !parsed_page_list, warnings); ok {
			if book.nav_source == .None || len(book.toc) > 0 {
				book.nav_source = .EPUB2_NCX
			}
			parsed_toc = len(book.toc) > 0
		}
	}

	// If nav.xhtml had no landmarks, adopt OPF `<guide>` landmarks.
	if !parsed_landmarks && len(guide_landmarks) > 0 {
		book.landmarks = clone_landmarks(guide_landmarks, book.allocator)
	}

	if nav_item == nil && ncx_item == nil {
		add_warning(warnings, .Missing_Navigation, "EPUB has neither an EPUB 3 nav document nor an EPUB 2 NCX file", allocator = book.allocator)
	}
}

find_epub3_nav_item :: proc(book: ^Book) -> ^Manifest_Item {
	for &item in book.manifest {
		if has_property(item.properties, "nav") {
			return &item
		}
	}
	return nil
}

find_epub2_ncx_item :: proc(book: ^Book) -> ^Manifest_Item {
	if len(book.toc_id) > 0 {
		if idx, ok := book.manifest_by_id[book.toc_id]; ok {
			return &book.manifest[idx]
		}
	}
	for &item in book.manifest {
		if item.media_type == NCX_MEDIA_TYPE {
			return &item
		}
	}
	return nil
}

parse_epub3_nav :: proc(book: ^Book, nav_path: string, warnings: ^[dynamic]Warning) -> bool {
	raw, read_err := read_archive_entry(&book.archive, nav_path, context.temp_allocator)
	if read_err != nil {
		add_warning(warnings, .Navigation_Parse_Error, "Failed to read EPUB 3 nav document '%s': %v", nav_path, read_err, allocator = book.allocator)
		return false
	}

	doc, xml_err := parse_xml_bytes(raw, context.temp_allocator)
	if xml_err != .None {
		add_warning(warnings, .Navigation_Parse_Error, "Failed to parse EPUB 3 nav XML '%s': %v", nav_path, xml_err, allocator = book.allocator)
		return false
	}
	defer xml.destroy(doc)

	if len(doc.elements) == 0 {
		return false
	}

	nav_ids := make([dynamic]xml.Element_ID, context.temp_allocator)
	collect_elements_by_local_name(doc, xml.Element_ID(0), "nav", &nav_ids)

	for nav_id in nav_ids {
		epub_type := get_epub_type_attr(doc, nav_id)
		role, _   := xml_attr(doc, nav_id, "role")

		if len(book.toc) == 0 && (has_space_token(epub_type, "toc") || role == "doc-toc") {
			if ol_id, ok := find_descendant_by_local_name(doc, nav_id, "ol"); ok {
				book.toc = parse_nav_ol(doc, ol_id, nav_path, book.allocator)
			}
		} else if len(book.landmarks) == 0 && has_space_token(epub_type, "landmarks") {
			if ol_id, ok := find_descendant_by_local_name(doc, nav_id, "ol"); ok {
				book.landmarks = parse_nav_landmarks(doc, ol_id, nav_path, book.allocator)
			}
		} else if len(book.page_list) == 0 && (has_space_token(epub_type, "page-list") || role == "doc-pagelist") {
			if ol_id, ok := find_descendant_by_local_name(doc, nav_id, "ol"); ok {
				book.page_list = parse_nav_page_list(doc, ol_id, nav_path, book.allocator)
			}
		}
	}

	return len(book.toc) > 0 || len(book.landmarks) > 0 || len(book.page_list) > 0
}

get_epub_type_attr :: proc(doc: ^xml.Document, elem_id: xml.Element_ID) -> string {
	if val, ok := xml_attr_exact(doc, elem_id, "epub:type"); ok {
		return val
	}
	if val, ok := xml_attr(doc, elem_id, "type"); ok {
		return val
	}
	return ""
}

parse_nav_ol :: proc(doc: ^xml.Document, ol_id: xml.Element_ID, nav_path: string, allocator := context.allocator) -> []Toc_Entry {
	entries := make([dynamic]Toc_Entry, allocator)
	ol := doc.elements[ol_id]

	for v in ol.value {
		li_id, is_elem := v.(xml.Element_ID)
		if !is_elem {
			continue
		}
		li := doc.elements[li_id]
		if li.kind != .Element || xml_local_name(li.ident) != "li" {
			continue
		}

		entry := Toc_Entry{play_order = -1}
		if id_attr, ok := xml_attr(doc, li_id, "id"); ok {
			entry.id = clone_if_nonempty(strings.trim_space(id_attr), allocator)
		}

		// Look for direct <a>, <span>, and nested <ol>.
		has_label := false
		for lv in li.value {
			child_id, child_is_elem := lv.(xml.Element_ID)
			if !child_is_elem {
				continue
			}
			child := doc.elements[child_id]
			if child.kind != .Element {
				continue
			}

			local := xml_local_name(child.ident)
			switch local {
			case "a":
				if !has_label {
					entry.label = xml_inner_text(doc, child_id, allocator)
					has_label = true
					if href_raw, ok := xml_attr(doc, child_id, "href"); ok {
						trimmed := strings.trim_space(href_raw)
						entry.href = clone_if_nonempty(trimmed, allocator)
						if len(trimmed) > 0 {
							entry.path, entry.fragment = resolve_href(nav_path, trimmed, allocator)
						}
					}
				}
			case "span":
				if !has_label {
					entry.label = xml_inner_text(doc, child_id, allocator)
					has_label = true
				}
			case "ol":
				if len(entry.children) == 0 {
					entry.children = parse_nav_ol(doc, child_id, nav_path, allocator)
				}
			}
		}

		// Some EPUBs wrap <a> inside a <span> or <p>.
		if !has_label {
			if a_id, ok := find_descendant_by_local_name(doc, li_id, "a"); ok {
				entry.label = xml_inner_text(doc, a_id, allocator)
				has_label = true
				if href_raw, hok := xml_attr(doc, a_id, "href"); hok {
					trimmed := strings.trim_space(href_raw)
					entry.href = clone_if_nonempty(trimmed, allocator)
					if len(trimmed) > 0 {
						entry.path, entry.fragment = resolve_href(nav_path, trimmed, allocator)
					}
				}
			}
		}

		if len(entry.label) > 0 || len(entry.href) > 0 || len(entry.children) > 0 {
			append(&entries, entry)
		}
	}

	return entries[:]
}

parse_nav_landmarks :: proc(doc: ^xml.Document, ol_id: xml.Element_ID, nav_path: string, allocator := context.allocator) -> []Landmark {
	landmarks := make([dynamic]Landmark, allocator)
	a_ids := make([dynamic]xml.Element_ID, context.temp_allocator)
	collect_elements_by_local_name(doc, ol_id, "a", &a_ids)

	for a_id in a_ids {
		href_raw, has_href := xml_attr(doc, a_id, "href")
		if !has_href || len(strings.trim_space(href_raw)) == 0 {
			continue
		}
		trimmed := strings.trim_space(href_raw)
		lm_type := strings.trim_space(get_epub_type_attr(doc, a_id))
		title   := xml_inner_text(doc, a_id, allocator)
		path, frag := resolve_href(nav_path, trimmed, allocator)

		append(&landmarks, Landmark{
			type     = clone_if_nonempty(lm_type, allocator),
			title    = title,
			href     = strings.clone(trimmed, allocator),
			path     = path,
			fragment = frag,
		})
	}

	return landmarks[:]
}

parse_nav_page_list :: proc(doc: ^xml.Document, ol_id: xml.Element_ID, nav_path: string, allocator := context.allocator) -> []Page_Entry {
	pages := make([dynamic]Page_Entry, allocator)
	a_ids := make([dynamic]xml.Element_ID, context.temp_allocator)
	collect_elements_by_local_name(doc, ol_id, "a", &a_ids)

	for a_id in a_ids {
		href_raw, has_href := xml_attr(doc, a_id, "href")
		if !has_href || len(strings.trim_space(href_raw)) == 0 {
			continue
		}
		trimmed := strings.trim_space(href_raw)
		label   := xml_inner_text(doc, a_id, allocator)
		path, frag := resolve_href(nav_path, trimmed, allocator)

		append(&pages, Page_Entry{
			label    = label,
			href     = strings.clone(trimmed, allocator),
			path     = path,
			fragment = frag,
		})
	}

	return pages[:]
}

parse_epub2_ncx :: proc(book: ^Book, ncx_path: string, parse_pages: bool, warnings: ^[dynamic]Warning) -> bool {
	raw, read_err := read_archive_entry(&book.archive, ncx_path, context.temp_allocator)
	if read_err != nil {
		add_warning(warnings, .Navigation_Parse_Error, "Failed to read EPUB 2 NCX '%s': %v", ncx_path, read_err, allocator = book.allocator)
		return false
	}

	doc, xml_err := parse_xml_bytes(raw, context.temp_allocator)
	if xml_err != .None {
		add_warning(warnings, .Navigation_Parse_Error, "Failed to parse EPUB 2 NCX XML '%s': %v", ncx_path, xml_err, allocator = book.allocator)
		return false
	}
	defer xml.destroy(doc)

	if len(doc.elements) == 0 {
		return false
	}

	root_id := xml.Element_ID(0)
	if nav_map_id, ok := xml_find_child(doc, root_id, "navMap"); ok {
		book.toc = parse_ncx_nav_points(doc, nav_map_id, ncx_path, book.allocator)
	}

	if parse_pages {
		if page_list_id, ok := xml_find_child(doc, root_id, "pageList"); ok {
			book.page_list = parse_ncx_page_list(doc, page_list_id, ncx_path, book.allocator)
		}
	}

	return len(book.toc) > 0 || len(book.page_list) > 0
}

parse_ncx_nav_points :: proc(doc: ^xml.Document, parent_id: xml.Element_ID, ncx_path: string, allocator := context.allocator) -> []Toc_Entry {
	entries := make([dynamic]Toc_Entry, allocator)
	parent := doc.elements[parent_id]

	for v in parent.value {
		np_id, is_elem := v.(xml.Element_ID)
		if !is_elem {
			continue
		}
		np := doc.elements[np_id]
		if np.kind != .Element || xml_local_name(np.ident) != "navPoint" {
			continue
		}

		entry := Toc_Entry{play_order = -1}
		if id_attr, ok := xml_attr(doc, np_id, "id"); ok {
			entry.id = clone_if_nonempty(strings.trim_space(id_attr), allocator)
		}
		if po_attr, ok := xml_attr(doc, np_id, "playOrder"); ok {
			if po, po_ok := strconv.parse_int(strings.trim_space(po_attr)); po_ok {
				entry.play_order = po
			}
		}

		if label_id, ok := xml_find_child(doc, np_id, "navLabel"); ok {
			if text_id, tok := xml_find_child(doc, label_id, "text"); tok {
				entry.label = xml_inner_text(doc, text_id, allocator)
			} else {
				entry.label = xml_inner_text(doc, label_id, allocator)
			}
		}

		if content_id, ok := xml_find_child(doc, np_id, "content"); ok {
			if src_raw, sok := xml_attr(doc, content_id, "src"); sok {
				trimmed := strings.trim_space(src_raw)
				entry.href = clone_if_nonempty(trimmed, allocator)
				if len(trimmed) > 0 {
					entry.path, entry.fragment = resolve_href(ncx_path, trimmed, allocator)
				}
			}
		}

		children := parse_ncx_nav_points(doc, np_id, ncx_path, allocator)
		if len(children) > 0 {
			entry.children = children
		}

		append(&entries, entry)
	}

	return entries[:]
}

parse_ncx_page_list :: proc(doc: ^xml.Document, page_list_id: xml.Element_ID, ncx_path: string, allocator := context.allocator) -> []Page_Entry {
	pages := make([dynamic]Page_Entry, allocator)
	pl := doc.elements[page_list_id]

	for v in pl.value {
		pt_id, is_elem := v.(xml.Element_ID)
		if !is_elem {
			continue
		}
		pt := doc.elements[pt_id]
		if pt.kind != .Element || xml_local_name(pt.ident) != "pageTarget" {
			continue
		}

		href_trimmed := ""
		if content_id, ok := xml_find_child(doc, pt_id, "content"); ok {
			if src_raw, sok := xml_attr(doc, content_id, "src"); sok {
				href_trimmed = strings.trim_space(src_raw)
			}
		}

		if len(href_trimmed) == 0 {
			continue
		}

		label := ""
		if label_id, ok := xml_find_child(doc, pt_id, "navLabel"); ok {
			if text_id, tok := xml_find_child(doc, label_id, "text"); tok {
				label = xml_inner_text(doc, text_id, allocator)
			}
		}

		path, frag := resolve_href(ncx_path, href_trimmed, allocator)
		append(&pages, Page_Entry{
			label    = label,
			href     = strings.clone(href_trimmed, allocator),
			path     = path,
			fragment = frag,
		})
	}

	return pages[:]
}

collect_elements_by_local_name :: proc(doc: ^xml.Document, parent_id: xml.Element_ID, local_name: string, out: ^[dynamic]xml.Element_ID) {
	parent := doc.elements[parent_id]
	if parent.kind != .Element {
		return
	}
	if xml_local_name(parent.ident) == local_name {
		append(out, parent_id)
	}
	for v in parent.value {
		child_id, is_elem := v.(xml.Element_ID)
		if !is_elem {
			continue
		}
		collect_elements_by_local_name(doc, child_id, local_name, out)
	}
}

find_descendant_by_local_name :: proc(doc: ^xml.Document, parent_id: xml.Element_ID, local_name: string) -> (xml.Element_ID, bool) {
	parent := doc.elements[parent_id]
	for v in parent.value {
		child_id, is_elem := v.(xml.Element_ID)
		if !is_elem {
			continue
		}
		child := doc.elements[child_id]
		if child.kind != .Element {
			continue
		}
		if xml_local_name(child.ident) == local_name {
			return child_id, true
		}
		if found_id, ok := find_descendant_by_local_name(doc, child_id, local_name); ok {
			return found_id, true
		}
	}
	return 0, false
}

clone_landmarks :: proc(src: []Landmark, allocator := context.allocator) -> []Landmark {
	if len(src) == 0 {
		return nil
	}
	dst := make([]Landmark, len(src), allocator)
	for lm, i in src {
		dst[i] = Landmark{
			type     = clone_if_nonempty(lm.type, allocator),
			title    = clone_if_nonempty(lm.title, allocator),
			href     = clone_if_nonempty(lm.href, allocator),
			path     = clone_if_nonempty(lm.path, allocator),
			fragment = clone_if_nonempty(lm.fragment, allocator),
		}
	}
	return dst
}
