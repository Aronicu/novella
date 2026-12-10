package epub

import "core:encoding/xml"
import "core:path/slashpath"
import "core:strings"

@(private)
XML_PARSE_OPTIONS :: xml.Options{
	flags = {.Ignore_Unsupported, .Decode_SGML_Entities},
}

// Strip XML namespace prefix (e.g., "dc:title" -> "title", "opf:role" -> "role").
@(private)
xml_local_name :: proc(name: string) -> string {
	if idx := strings.index_byte(name, ':'); idx >= 0 {
		return name[idx + 1:]
	}
	return name
}

// Quiet XML error handler so lenient parsing doesn't spam stderr.
@(private)
silent_xml_error_handler :: proc(pos: xml.Pos, fmt_str: string, args: ..any) {
}

// Parse XML bytes with UTF-8 BOM stripping and HTML/SGML entity decoding.
@(private)
parse_xml_bytes :: proc(data: []u8, allocator := context.allocator) -> (doc: ^xml.Document, err: xml.Error) {
	input := data
	// Strip UTF-8 BOM if present.
	if len(input) >= 3 && input[0] == 0xEF && input[1] == 0xBB && input[2] == 0xBF {
		input = input[3:]
	}
	return xml.parse_bytes(input, XML_PARSE_OPTIONS, "", silent_xml_error_handler, allocator)
}

// Find an attribute value matching either the exact key or the local name (ignoring namespace prefix).
@(private)
xml_attr :: proc(doc: ^xml.Document, elem_id: xml.Element_ID, local_key: string) -> (val: string, ok: bool) {
	elem := doc.elements[elem_id]
	// Prefer exact match first.
	for attr in elem.attribs {
		if attr.key == local_key {
			return attr.val, true
		}
	}
	// Fallback to local-name match (e.g., opf:role -> role, xml:lang -> lang, epub:type -> type).
	for attr in elem.attribs {
		if xml_local_name(attr.key) == local_key {
			return attr.val, true
		}
	}
	return "", false
}

// Find an attribute value requiring an exact key match (e.g., "epub:type" or "xml:lang").
@(private)
xml_attr_exact :: proc(doc: ^xml.Document, elem_id: xml.Element_ID, key: string) -> (val: string, ok: bool) {
	elem := doc.elements[elem_id]
	for attr in elem.attribs {
		if attr.key == key {
			return attr.val, true
		}
	}
	return "", false
}

// Find first child element whose local name matches `local_name`.
@(private)
xml_find_child :: proc(doc: ^xml.Document, parent_id: xml.Element_ID, local_name: string) -> (child_id: xml.Element_ID, ok: bool) {
	parent := doc.elements[parent_id]
	for v in parent.value {
		id, is_elem := v.(xml.Element_ID)
		if !is_elem {
			continue
		}
		child := doc.elements[id]
		if child.kind != .Element {
			continue
		}
		if xml_local_name(child.ident) == local_name {
			return id, true
		}
	}
	return 0, false
}

// Extract direct and nested text content from an XML element, collapsing whitespace runs.
@(private)
xml_inner_text :: proc(doc: ^xml.Document, elem_id: xml.Element_ID, allocator := context.allocator) -> string {
	sb := strings.builder_make(context.temp_allocator)
	append_element_text(doc, elem_id, &sb)
	raw := strings.to_string(sb)
	return collapse_whitespace(raw, allocator)
}

@(private)
append_element_text :: proc(doc: ^xml.Document, elem_id: xml.Element_ID, sb: ^strings.Builder) {
	elem := doc.elements[elem_id]
	for v in elem.value {
		switch val in v {
		case string:
			strings.write_string(sb, val)
		case xml.Element_ID:
			child := doc.elements[val]
			if child.kind == .Element {
				append_element_text(doc, val, sb)
			}
		}
	}
}

// Collapse ASCII whitespace runs into single spaces and trim leading/trailing whitespace.
@(private)
collapse_whitespace :: proc(s: string, allocator := context.allocator) -> string {
	sb := strings.builder_make(allocator)
	in_space := false
	started := false
	for i := 0; i < len(s); i += 1 {
		c := s[i]
		if c == ' ' || c == '\t' || c == '\r' || c == '\n' {
			if started {
				in_space = true
			}
		} else {
			if in_space {
				strings.write_byte(&sb, ' ')
				in_space = false
			}
			strings.write_byte(&sb, c)
			started = true
		}
	}
	return strings.to_string(sb)
}

// Split an href into its path part and optional `#fragment`.
split_href :: proc(raw_href: string) -> (path_part: string, fragment: string) {
	if idx := strings.index_byte(raw_href, '#'); idx >= 0 {
		return raw_href[:idx], raw_href[idx + 1:]
	}
	return raw_href, ""
}

// Decode percent-encoded URI path segments (e.g., "%20" -> " ").
percent_decode :: proc(s: string, allocator := context.allocator) -> string {
	if strings.index_byte(s, '%') < 0 {
		return strings.clone(s, allocator)
	}
	sb := strings.builder_make(0, len(s), allocator)
	for i := 0; i < len(s); {
		if s[i] == '%' && i + 2 < len(s) {
			hi, hi_ok := hex_digit(s[i + 1])
			lo, lo_ok := hex_digit(s[i + 2])
			if hi_ok && lo_ok {
				strings.write_byte(&sb, (hi << 4) | lo)
				i += 3
				continue
			}
		}
		strings.write_byte(&sb, s[i])
		i += 1
	}
	return strings.to_string(sb)
}

@(private)
hex_digit :: proc(c: u8) -> (u8, bool) {
	switch c {
	case '0'..='9': return c - '0', true
	case 'a'..='f': return c - 'a' + 10, true
	case 'A'..='F': return c - 'A' + 10, true
	}
	return 0, false
}

// Normalize a path inside an EPUB ZIP archive to canonical POSIX form without leading '/' or './'.
normalize_archive_path :: proc(path: string, allocator := context.allocator) -> string {
	// Replace Windows backslashes with forward slashes if any exist in malformed EPUBs.
	replaced, _ := strings.replace_all(path, "\\", "/", context.temp_allocator)
	trimmed := strings.trim_left(replaced, "/")
	if len(trimmed) == 0 {
		return ""
	}
	cleaned := slashpath.clean(trimmed, context.temp_allocator)
	cleaned = strings.trim_left(cleaned, "/")
	if cleaned == "." {
		return ""
	}
	return strings.clone(cleaned, allocator)
}

// Resolve a relative href against an archive-root-relative base file path (e.g., "OEBPS/Text/nav.xhtml").
// Returns the canonical archive path and any `#fragment`, both allocated with `allocator`.
resolve_href :: proc(base_archive_path: string, raw_href: string, allocator := context.allocator) -> (archive_path: string, fragment: string) {
	trimmed_href := strings.trim_space(raw_href)
	raw_path, raw_frag := split_href(trimmed_href)
	decoded_frag := percent_decode(raw_frag, allocator)

	// External URIs (http:, https:, mailto:, etc.) are returned untouched.
	if strings.contains(raw_path, "://") || strings.has_prefix(raw_path, "mailto:") {
		return strings.clone(raw_path, allocator), decoded_frag
	}

	if len(raw_path) == 0 {
		// Same-document fragment reference (e.g., "#section1").
		return normalize_archive_path(base_archive_path, allocator), decoded_frag
	}

	decoded_path := percent_decode(raw_path, context.temp_allocator)
	// Strip query string if present in href.
	if q := strings.index_byte(decoded_path, '?'); q >= 0 {
		decoded_path = decoded_path[:q]
	}

	if strings.has_prefix(decoded_path, "/") {
		return normalize_archive_path(decoded_path, allocator), decoded_frag
	}

	base_dir := slashpath.dir(base_archive_path, context.temp_allocator)
	joined: string
	if base_dir == "." || base_dir == "" || base_dir == "/" {
		joined = decoded_path
	} else {
		joined = slashpath.join({base_dir, decoded_path}, context.temp_allocator)
	}
	return normalize_archive_path(joined, allocator), decoded_frag
}

// Split a space-separated token list (like EPUB `properties` or `epub:type`) into cloned strings.
@(private)
split_space_tokens :: proc(s: string, allocator := context.allocator) -> []string {
	fields := strings.fields(s, context.temp_allocator)
	if len(fields) == 0 {
		return nil
	}
	res := make([]string, len(fields), allocator)
	for f, i in fields {
		res[i] = strings.clone(f, allocator)
	}
	return res
}

// Check if a space-separated attribute value contains a specific token.
@(private)
has_space_token :: proc(s: string, target: string) -> bool {
	fields := strings.fields(s, context.temp_allocator)
	for f in fields {
		if f == target {
			return true
		}
	}
	return false
}

// Check if a slice of strings contains `target`.
has_property :: proc(properties: []string, target: string) -> bool {
	for p in properties {
		if p == target {
			return true
		}
	}
	return false
}
