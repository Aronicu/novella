#+private
package epub

import "core:archive"
import "core:encoding/xml"
import "core:path/slashpath"
import "core:strconv"
import "core:strings"

// Parse the OPF package document (.opf), populating metadata, manifest, spine, and guide landmarks.
parse_package_document :: proc(book: ^Book, warnings: ^[dynamic]Warning) -> (guide_landmarks: [dynamic]Landmark, err: Error) {
	guide_landmarks.allocator = context.temp_allocator

	raw, read_err := read_archive_entry(&book.archive, book.package_path, context.temp_allocator)
	if read_err != nil {
		if epub_err, ok := read_err.(Epub_Error); ok && epub_err == .Resource_Not_Found {
			return guide_landmarks, Epub_Error.Missing_Package_Document
		}
		return guide_landmarks, read_err
	}

	doc, xml_err := parse_xml_bytes(raw, context.temp_allocator)
	if xml_err != .None {
		return guide_landmarks, xml_err
	}
	defer xml.destroy(doc)

	if len(doc.elements) == 0 {
		return guide_landmarks, Epub_Error.Invalid_Package_Document
	}

	pkg_id := xml.Element_ID(0)
	if xml_local_name(doc.elements[pkg_id].ident) != "package" {
		return guide_landmarks, Epub_Error.Invalid_Package_Document
	}

	// Package version & unique-identifier.
	if ver, ok := xml_attr(doc, pkg_id, "version"); ok {
		book.version_string = strings.clone(strings.trim_space(ver), book.allocator)
		if strings.has_prefix(book.version_string, "3") {
			book.version = .EPUB_3
		} else if strings.has_prefix(book.version_string, "2") {
			book.version = .EPUB_2
		}
	}

	if uid_id, ok := xml_attr(doc, pkg_id, "unique-identifier"); ok {
		book.unique_identifier_id = strings.clone(strings.trim_space(uid_id), book.allocator)
	}

	// Parse <metadata>.
	if meta_id, ok := xml_find_child(doc, pkg_id, "metadata"); ok {
		parse_opf_metadata(book, doc, meta_id, warnings)
	} else {
		add_warning(warnings, .Missing_Title, "OPF package is missing <metadata> section", allocator = book.allocator)
	}

	// Parse <manifest>.
	if manifest_id, ok := xml_find_child(doc, pkg_id, "manifest"); ok {
		parse_opf_manifest(book, doc, manifest_id, warnings)
	}

	// Parse <spine>.
	if spine_id, ok := xml_find_child(doc, pkg_id, "spine"); ok {
		parse_opf_spine(book, doc, spine_id, warnings)
	}

	// Parse <guide> (EPUB 2 structural landmarks).
	if guide_id, ok := xml_find_child(doc, pkg_id, "guide"); ok {
		parse_opf_guide(book, doc, guide_id, &guide_landmarks, warnings)
	}

	// Resolve cover image manifest index.
	book.cover_manifest_index = resolve_cover_index(book, guide_landmarks[:])
	if book.cover_manifest_index >= 0 {
		item := book.manifest[book.cover_manifest_index]
		if len(item.media_type) == 0 {
			mime := image_media_type_from_path(item.path)
			if len(mime) > 0 {
				book.cover_media_type = strings.clone(mime, book.allocator)
			}
		}
	} else {
		resolve_cover_archive_fallback(book)
	}

	return guide_landmarks, nil
}

parse_opf_metadata :: proc(book: ^Book, doc: ^xml.Document, meta_id: xml.Element_ID, warnings: ^[dynamic]Warning) {
	titles       := make([dynamic]Title, book.allocator)
	creators     := make([dynamic]Creator, book.allocator)
	contributors := make([dynamic]Creator, book.allocator)
	languages    := make([dynamic]string, book.allocator)
	identifiers  := make([dynamic]Identifier, book.allocator)
	publishers   := make([dynamic]string, book.allocator)
	descriptions := make([dynamic]string, book.allocator)
	subjects     := make([dynamic]string, book.allocator)
	dates        := make([dynamic]string, book.allocator)
	rights       := make([dynamic]string, book.allocator)
	sources      := make([dynamic]string, book.allocator)
	collections  := make([dynamic]Collection, book.allocator)
	raw_meta     := make([dynamic]Meta_Entry, book.allocator)

	calibre_series       := ""
	calibre_series_index := ""

	meta_elem := doc.elements[meta_id]
	for v in meta_elem.value {
		child_id, is_elem := v.(xml.Element_ID)
		if !is_elem {
			continue
		}
		child := doc.elements[child_id]
		if child.kind != .Element {
			continue
		}

		local := xml_local_name(child.ident)
		switch local {
		case "title":
			text := xml_inner_text(doc, child_id, book.allocator)
			id, _   := xml_attr(doc, child_id, "id")
			lang, _ := xml_attr(doc, child_id, "lang")
			dir, _  := xml_attr(doc, child_id, "dir")
			append(&titles, Title{
				value = text,
				id    = clone_if_nonempty(id, book.allocator),
				lang  = clone_if_nonempty(lang, book.allocator),
				dir   = clone_if_nonempty(dir, book.allocator),
			})

		case "creator":
			append(&creators, parse_creator_elem(doc, child_id, book.allocator))

		case "contributor":
			append(&contributors, parse_creator_elem(doc, child_id, book.allocator))

		case "language":
			text := xml_inner_text(doc, child_id, context.temp_allocator)
			if len(text) > 0 {
				append(&languages, strings.clone(text, book.allocator))
			}

		case "identifier":
			text := xml_inner_text(doc, child_id, book.allocator)
			id, _     := xml_attr(doc, child_id, "id")
			scheme, _ := xml_attr(doc, child_id, "scheme")
			is_unique := len(book.unique_identifier_id) > 0 && id == book.unique_identifier_id
			append(&identifiers, Identifier{
				value     = text,
				id        = clone_if_nonempty(id, book.allocator),
				scheme    = clone_if_nonempty(scheme, book.allocator),
				is_unique = is_unique,
			})

		case "publisher":
			append_nonempty_text(&publishers, doc, child_id, book.allocator)

		case "description":
			append_nonempty_text(&descriptions, doc, child_id, book.allocator)

		case "subject":
			append_nonempty_text(&subjects, doc, child_id, book.allocator)

		case "date":
			append_nonempty_text(&dates, doc, child_id, book.allocator)

		case "rights":
			append_nonempty_text(&rights, doc, child_id, book.allocator)

		case "source":
			append_nonempty_text(&sources, doc, child_id, book.allocator)

		case "meta":
			name, _     := xml_attr(doc, child_id, "name")
			property, _ := xml_attr(doc, child_id, "property")
			content_attr, has_content := xml_attr(doc, child_id, "content")
			id, _       := xml_attr(doc, child_id, "id")
			refines, _  := xml_attr(doc, child_id, "refines")
			scheme, _   := xml_attr(doc, child_id, "scheme")
			lang, _     := xml_attr(doc, child_id, "lang")

			content: string
			if has_content {
				content = strings.clone(strings.trim_space(content_attr), book.allocator)
			} else {
				content = xml_inner_text(doc, child_id, book.allocator)
			}

			entry := Meta_Entry{
				name     = clone_if_nonempty(strings.trim_space(name), book.allocator),
				property = clone_if_nonempty(strings.trim_space(property), book.allocator),
				content  = content,
				id       = clone_if_nonempty(strings.trim_space(id), book.allocator),
				refines  = clone_if_nonempty(strings.trim_space(refines), book.allocator),
				scheme   = clone_if_nonempty(strings.trim_space(scheme), book.allocator),
				lang     = clone_if_nonempty(strings.trim_space(lang), book.allocator),
			}
			append(&raw_meta, entry)

			// Handle top-level (non-refining) well-known meta tags.
			if len(entry.refines) == 0 {
				switch entry.property {
				case "dcterms:modified":
					if len(book.metadata.modified) == 0 && len(entry.content) > 0 {
						book.metadata.modified = strings.clone(entry.content, book.allocator)
					}
				case "belongs-to-collection":
					if len(entry.content) > 0 {
						append(&collections, Collection{
							name = strings.clone(entry.content, book.allocator),
							id   = clone_if_nonempty(entry.id, book.allocator),
						})
					}
				case "rendition:layout":
					if len(book.metadata.rendition.layout) == 0 {
						book.metadata.rendition.layout = strings.clone(entry.content, book.allocator)
					}
				case "rendition:orientation":
					if len(book.metadata.rendition.orientation) == 0 {
						book.metadata.rendition.orientation = strings.clone(entry.content, book.allocator)
					}
				case "rendition:spread":
					if len(book.metadata.rendition.spread) == 0 {
						book.metadata.rendition.spread = strings.clone(entry.content, book.allocator)
					}
				case "rendition:flow":
					if len(book.metadata.rendition.flow) == 0 {
						book.metadata.rendition.flow = strings.clone(entry.content, book.allocator)
					}
				}

				switch entry.name {
				case "cover":
					if len(book.metadata.cover_id) == 0 && len(entry.content) > 0 {
						book.metadata.cover_id = strings.clone(entry.content, book.allocator)
					}
				case "calibre:series":
					calibre_series = entry.content
				case "calibre:series_index":
					calibre_series_index = entry.content
				}
			}
		}
	}

	// Second pass: apply EPUB 3 `refines="#id"` meta entries to titles, creators, contributors, identifiers, collections.
	for entry in raw_meta {
		if len(entry.refines) == 0 {
			continue
		}
		target_id := strings.trim_prefix(entry.refines, "#")
		if len(target_id) == 0 {
			continue
		}

		// Apply to titles.
		for &t in titles {
			if t.id != target_id {
				continue
			}
			switch entry.property {
			case "title-type":
				t.type = parse_title_type(entry.content)
			case "file-as":
				replace_string(&t.file_as, entry.content, book.allocator)
			case "display-seq":
				if seq, ok := strconv.parse_int(entry.content); ok {
					t.display_seq = seq
				}
			}
		}

		// Apply to creators.
		for &c in creators {
			if c.id != target_id {
				continue
			}
			apply_creator_refinement(&c, entry, book.allocator)
		}

		// Apply to contributors.
		for &c in contributors {
			if c.id != target_id {
				continue
			}
			apply_creator_refinement(&c, entry, book.allocator)
		}

		// Apply to identifiers.
		for &ident in identifiers {
			if ident.id != target_id {
				continue
			}
			if entry.property == "identifier-type" {
				if len(ident.scheme) == 0 {
					if len(entry.scheme) > 0 {
						ident.scheme = strings.clone(entry.scheme, book.allocator)
					} else if len(entry.content) > 0 {
						ident.scheme = strings.clone(entry.content, book.allocator)
					}
				}
			}
		}

		// Apply to collections.
		for &col in collections {
			if col.id != target_id {
				continue
			}
			switch entry.property {
			case "collection-type":
				replace_string(&col.type, entry.content, book.allocator)
			case "group-position":
				replace_string(&col.position, entry.content, book.allocator)
			}
		}
	}

	// Fallback to Calibre series metadata if no EPUB 3 belongs-to-collection was present.
	if len(collections) == 0 && len(calibre_series) > 0 {
		append(&collections, Collection{
			name     = strings.clone(calibre_series, book.allocator),
			type     = strings.clone("series", book.allocator),
			position = clone_if_nonempty(calibre_series_index, book.allocator),
		})
	}

	book.metadata.titles       = titles[:]
	book.metadata.creators     = creators[:]
	book.metadata.contributors = contributors[:]
	book.metadata.languages    = languages[:]
	book.metadata.identifiers  = identifiers[:]
	book.metadata.publishers   = publishers[:]
	book.metadata.descriptions = descriptions[:]
	book.metadata.subjects     = subjects[:]
	book.metadata.dates        = dates[:]
	book.metadata.rights       = rights[:]
	book.metadata.sources      = sources[:]
	book.metadata.collections  = collections[:]
	book.metadata.meta         = raw_meta[:]

	// Non-fatal metadata diagnostics.
	if len(book.metadata.titles) == 0 {
		add_warning(warnings, .Missing_Title, "OPF metadata is missing required <dc:title>", allocator = book.allocator)
	}
	if len(book.metadata.identifiers) == 0 {
		add_warning(warnings, .Missing_Identifier, "OPF metadata is missing required <dc:identifier>", allocator = book.allocator)
	} else if len(book.unique_identifier_id) > 0 {
		found_uid := false
		for ident in book.metadata.identifiers {
			if ident.is_unique {
				found_uid = true
				break
			}
		}
		if !found_uid {
			add_warning(warnings, .Missing_Unique_Identifier, "Package unique-identifier '%s' does not match any <dc:identifier>", book.unique_identifier_id, allocator = book.allocator)
		}
	}
	if len(book.metadata.languages) == 0 {
		add_warning(warnings, .Missing_Language, "OPF metadata is missing required <dc:language>", allocator = book.allocator)
	}
	if book.version == .EPUB_3 && len(book.metadata.modified) == 0 {
		add_warning(warnings, .Missing_Modified_Timestamp, "EPUB 3 package is missing required <meta property=\"dcterms:modified\">", allocator = book.allocator)
	}
}

parse_creator_elem :: proc(doc: ^xml.Document, elem_id: xml.Element_ID, allocator := context.allocator) -> Creator {
	name := xml_inner_text(doc, elem_id, allocator)
	id, _      := xml_attr(doc, elem_id, "id")
	role, _    := xml_attr(doc, elem_id, "role")
	file_as, _ := xml_attr(doc, elem_id, "file-as")
	lang, _    := xml_attr(doc, elem_id, "lang")
	return Creator{
		name    = name,
		id      = clone_if_nonempty(id, allocator),
		role    = clone_if_nonempty(role, allocator),
		file_as = clone_if_nonempty(file_as, allocator),
		lang    = clone_if_nonempty(lang, allocator),
	}
}

apply_creator_refinement :: proc(c: ^Creator, entry: Meta_Entry, allocator := context.allocator) {
	switch entry.property {
	case "role":
		replace_string(&c.role, entry.content, allocator)
		if len(entry.scheme) > 0 {
			replace_string(&c.role_scheme, entry.scheme, allocator)
		}
	case "file-as":
		replace_string(&c.file_as, entry.content, allocator)
	case "display-seq":
		if seq, ok := strconv.parse_int(entry.content); ok {
			c.display_seq = seq
		}
	}
}

parse_title_type :: proc(s: string) -> Title_Type {
	switch strings.to_lower(strings.trim_space(s), context.temp_allocator) {
	case "main":       return .Main
	case "subtitle":   return .Subtitle
	case "short":      return .Short
	case "collection": return .Collection
	case "edition":    return .Edition
	case "expanded":   return .Expanded
	}
	return .Unknown
}

parse_opf_manifest :: proc(book: ^Book, doc: ^xml.Document, manifest_id: xml.Element_ID, warnings: ^[dynamic]Warning) {
	items := make([dynamic]Manifest_Item, book.allocator)
	book.manifest_by_id   = make(map[string]int, 32, book.allocator)
	book.manifest_by_path = make(map[string]int, 32, book.allocator)

	manifest_elem := doc.elements[manifest_id]
	for v in manifest_elem.value {
		child_id, is_elem := v.(xml.Element_ID)
		if !is_elem {
			continue
		}
		child := doc.elements[child_id]
		if child.kind != .Element || xml_local_name(child.ident) != "item" {
			continue
		}

		id_raw, has_id         := xml_attr(doc, child_id, "id")
		href_raw, has_href     := xml_attr(doc, child_id, "href")
		media_raw, _           := xml_attr(doc, child_id, "media-type")
		props_raw, _           := xml_attr(doc, child_id, "properties")
		fallback_raw, _        := xml_attr(doc, child_id, "fallback")
		media_overlay_raw, _   := xml_attr(doc, child_id, "media-overlay")

		if !has_id || !has_href || len(strings.trim_space(id_raw)) == 0 || len(strings.trim_space(href_raw)) == 0 {
			add_warning(warnings, .Invalid_Manifest_Item, "Skipping manifest <item> missing required 'id' or 'href'", allocator = book.allocator)
			continue
		}

		id := strings.clone(strings.trim_space(id_raw), book.allocator)
		href := strings.clone(strings.trim_space(href_raw), book.allocator)
		resolved_path, _ := resolve_href(book.package_path, href, context.temp_allocator)
		path := clone_if_nonempty(resolved_path, book.allocator)

		if id in book.manifest_by_id {
			add_warning(warnings, .Duplicate_Manifest_Id, "Duplicate manifest item id '%s'", id, allocator = book.allocator)
		}

		// Verify file presence in archive (skip remote URLs).
		if !strings.contains(path, "://") {
			if _, find_err := archive.find(&book.archive, path); find_err != nil {
				add_warning(warnings, .Missing_Manifest_File, "Manifest item '%s' references missing archive file '%s'", id, path, allocator = book.allocator)
			}
		}

		idx := len(items)
		append(&items, Manifest_Item{
			id            = id,
			href          = href,
			path          = path,
			media_type    = strings.clone(strings.trim_space(media_raw), book.allocator),
			properties    = split_space_tokens(props_raw, book.allocator),
			fallback      = clone_if_nonempty(strings.trim_space(fallback_raw), book.allocator),
			media_overlay = clone_if_nonempty(strings.trim_space(media_overlay_raw), book.allocator),
		})
		if !(id in book.manifest_by_id) {
			book.manifest_by_id[id] = idx
		}
		if len(path) > 0 && !(path in book.manifest_by_path) {
			book.manifest_by_path[path] = idx
		}
	}

	book.manifest = items[:]
}

parse_opf_spine :: proc(book: ^Book, doc: ^xml.Document, spine_id: xml.Element_ID, warnings: ^[dynamic]Warning) {
	if toc_attr, ok := xml_attr(doc, spine_id, "toc"); ok {
		book.toc_id = clone_if_nonempty(strings.trim_space(toc_attr), book.allocator)
	}

	if ppd, ok := xml_attr(doc, spine_id, "page-progression-direction"); ok {
		switch strings.to_lower(strings.trim_space(ppd), context.temp_allocator) {
		case "ltr": book.page_progression_direction = .LTR
		case "rtl": book.page_progression_direction = .RTL
		case:       book.page_progression_direction = .Default
		}
	}

	spine_items := make([dynamic]Spine_Item, book.allocator)
	spine_elem := doc.elements[spine_id]
	for v in spine_elem.value {
		child_id, is_elem := v.(xml.Element_ID)
		if !is_elem {
			continue
		}
		child := doc.elements[child_id]
		if child.kind != .Element || xml_local_name(child.ident) != "itemref" {
			continue
		}

		idref_raw, has_idref := xml_attr(doc, child_id, "idref")
		if !has_idref || len(strings.trim_space(idref_raw)) == 0 {
			add_warning(warnings, .Invalid_Spine_Reference, "Skipping <itemref> missing required 'idref'", allocator = book.allocator)
			continue
		}

		idref := strings.clone(strings.trim_space(idref_raw), book.allocator)
		id_raw, _     := xml_attr(doc, child_id, "id")
		linear_raw, _ := xml_attr(doc, child_id, "linear")
		props_raw, _  := xml_attr(doc, child_id, "properties")

		linear := true
		if strings.equal_fold(strings.trim_space(linear_raw), "no") {
			linear = false
		}

		manifest_idx := -1
		if idx, found := book.manifest_by_id[idref]; found {
			manifest_idx = idx
		} else {
			add_warning(warnings, .Invalid_Spine_Reference, "Spine <itemref idref=\"%s\"> does not match any manifest item", idref, allocator = book.allocator)
		}

		append(&spine_items, Spine_Item{
			idref          = idref,
			id             = clone_if_nonempty(strings.trim_space(id_raw), book.allocator),
			linear         = linear,
			properties     = split_space_tokens(props_raw, book.allocator),
			manifest_index = manifest_idx,
		})
	}

	book.spine = spine_items[:]
}

parse_opf_guide :: proc(book: ^Book, doc: ^xml.Document, guide_id: xml.Element_ID, landmarks: ^[dynamic]Landmark, warnings: ^[dynamic]Warning) {
	guide_elem := doc.elements[guide_id]
	for v in guide_elem.value {
		child_id, is_elem := v.(xml.Element_ID)
		if !is_elem {
			continue
		}
		child := doc.elements[child_id]
		if child.kind != .Element || xml_local_name(child.ident) != "reference" {
			continue
		}

		type_raw, _       := xml_attr(doc, child_id, "type")
		title_raw, _      := xml_attr(doc, child_id, "title")
		href_raw, has_href := xml_attr(doc, child_id, "href")
		if !has_href || len(strings.trim_space(href_raw)) == 0 {
			add_warning(warnings, .Invalid_Guide_Reference, "Skipping <guide> <reference> missing 'href'", allocator = book.allocator)
			continue
		}

		href := strings.clone(strings.trim_space(href_raw), landmarks.allocator)
		path, frag := resolve_href(book.package_path, href, landmarks.allocator)
		append(landmarks, Landmark{
			type     = clone_if_nonempty(strings.trim_space(type_raw), landmarks.allocator),
			title    = clone_if_nonempty(strings.trim_space(title_raw), landmarks.allocator),
			href     = href,
			path     = path,
			fragment = frag,
		})
	}
}

is_image_media_type :: proc(media_type: string) -> bool {
	return strings.has_prefix(strings.to_lower(media_type, context.temp_allocator), "image/")
}

image_media_type_from_path :: proc(path: string) -> string {
	ext := strings.to_lower(slashpath.ext(path), context.temp_allocator)
	switch ext {
	case ".jpg", ".jpeg":
		return "image/jpeg"
	case ".png":
		return "image/png"
	case ".webp":
		return "image/webp"
	case ".gif":
		return "image/gif"
	case ".svg":
		return "image/svg+xml"
	}
	return ""
}

is_image_manifest_item :: proc(item: Manifest_Item) -> bool {
	return is_image_media_type(item.media_type) || len(image_media_type_from_path(item.path)) > 0
}

strip_path_ext :: proc(name: string) -> string {
	ext := slashpath.ext(name)
	if len(ext) > 0 && len(ext) < len(name) {
		return name[:len(name) - len(ext)]
	}
	return name
}

is_cover_stem :: proc(stem: string) -> bool {
	lower := strings.to_lower(stem, context.temp_allocator)
	switch lower {
	case "cover", "cover-image", "cover_image", "coverimage", "frontcover", "front-cover", "front_cover":
		return true
	}
	return false
}

archive_has_entry :: proc(a: ^archive.Archive, path: string) -> bool {
	if len(path) == 0 {
		return false
	}
	_, err := archive.find(a, path)
	return err == nil
}

resolve_cover_index :: proc(book: ^Book, guide_landmarks: []Landmark) -> int {
	// 1. EPUB 3 standard: manifest item with `cover-image` property.
	for item, idx in book.manifest {
		if has_property(item.properties, "cover-image") && archive_has_entry(&book.archive, item.path) {
			return idx
		}
	}

	// 2. EPUB 2 standard: <meta name="cover" content="manifest-id-or-href"/>
	if len(book.metadata.cover_id) > 0 {
		if idx, ok := book.manifest_by_id[book.metadata.cover_id]; ok {
			item := book.manifest[idx]
			if is_image_manifest_item(item) && archive_has_entry(&book.archive, item.path) {
				return idx
			}
		}
		// Some EPUBs put an href instead of an id in <meta name="cover">.
		resolved, frag := resolve_href(book.package_path, book.metadata.cover_id, context.temp_allocator)
		_ = frag
		if idx, ok := book.manifest_by_path[resolved]; ok {
			item := book.manifest[idx]
			if is_image_manifest_item(item) && archive_has_entry(&book.archive, item.path) {
				return idx
			}
		}
	}

	// 3. Heuristic fallback: manifest item named "cover-image" or "cover" with an image media-type.
	for item, idx in book.manifest {
		if strings.has_prefix(item.media_type, "image/") && archive_has_entry(&book.archive, item.path) {
			lower_id := strings.to_lower(item.id, context.temp_allocator)
			if lower_id == "cover-image" || lower_id == "cover" || lower_id == "cover_image" {
				return idx
			}
		}
	}

	// 4. Fallback: guide reference of type "cover" pointing to an image directly.
	for lm in guide_landmarks {
		if strings.equal_fold(lm.type, "cover") {
			if idx, ok := book.manifest_by_path[lm.path]; ok {
				item := book.manifest[idx]
				if strings.has_prefix(item.media_type, "image/") && archive_has_entry(&book.archive, item.path) {
					return idx
				}
			}
		}
	}

	for item, idx in book.manifest {
		if !is_image_manifest_item(item) || !archive_has_entry(&book.archive, item.path) {
			continue
		}
		base := slashpath.base(item.path)
		if is_cover_stem(strip_path_ext(base)) || is_cover_stem(strip_path_ext(item.id)) {
			return idx
		}
	}

	return -1
}

resolve_cover_archive_fallback :: proc(book: ^Book) {
	it := archive.iterator_create(&book.archive)
	defer archive.iterator_destroy(&it)

	for fi in archive.iterate(&it) {
		if len(fi.path) == 0 || strings.has_suffix(fi.path, "/") {
			continue
		}
		norm := normalize_archive_path(fi.path, context.temp_allocator)
		if len(norm) == 0 {
			continue
		}
		lower_norm := strings.to_lower(norm, context.temp_allocator)
		if strings.has_prefix(lower_norm, "__macosx/") {
			continue
		}
		base := slashpath.base(norm)
		if strings.has_prefix(base, ".") {
			continue
		}
		media_type := image_media_type_from_path(base)
		if len(media_type) == 0 {
			continue
		}
		if !is_cover_stem(strip_path_ext(base)) {
			continue
		}
		if idx, ok := book.manifest_by_path[norm]; ok {
			book.cover_manifest_index = idx
			if len(book.manifest[idx].media_type) == 0 {
				book.cover_media_type = strings.clone(media_type, book.allocator)
			}
			return
		}
		book.cover_archive_path = strings.clone(fi.path, book.allocator)
		book.cover_media_type = strings.clone(media_type, book.allocator)
		return
	}
}

append_nonempty_text :: proc(dst: ^[dynamic]string, doc: ^xml.Document, elem_id: xml.Element_ID, allocator := context.allocator) {
	text := xml_inner_text(doc, elem_id, context.temp_allocator)
	if len(text) > 0 {
		append(dst, strings.clone(text, allocator))
	}
}

clone_if_nonempty :: proc(s: string, allocator := context.allocator) -> string {
	if len(s) == 0 {
		return ""
	}
	return strings.clone(s, allocator)
}

replace_string :: proc(dst: ^string, new_val: string, allocator := context.allocator) {
	if len(new_val) == 0 {
		return
	}
	dst^ = strings.clone(new_val, allocator)
}

package_dir_from_path :: proc(package_path: string, allocator := context.allocator) -> string {
	dir := slashpath.dir(package_path, context.temp_allocator)
	if dir == "." || dir == "/" {
		return ""
	}
	return strings.clone(dir, allocator)
}
