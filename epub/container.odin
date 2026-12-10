#+private
package epub

import "core:archive"
import "core:encoding/xml"
import "core:fmt"
import "core:strings"

CONTAINER_XML_PATH :: "META-INF/container.xml"

ENCRYPTION_XML_PATH :: "META-INF/encryption.xml"

MIMETYPE_PATH :: "mimetype"

EXPECTED_MIMETYPE :: "application/epub+zip"

OPF_MEDIA_TYPE :: "application/oebps-package+xml"

FONT_OBFUSCATION_IDPF_URI :: "http://www.idpf.org/2008/embedding"

FONT_OBFUSCATION_ADOBE_URI :: "http://ns.adobe.com/pdf/enc#RC"

add_warning :: proc(warnings: ^[dynamic]Warning, code: Warning_Code, format_str: string, args: ..any, allocator := context.allocator) {
	msg := fmt.aprintf(format_str, ..args, allocator = allocator)
	append(warnings, Warning{code = code, message = msg})
}

// Validate the OCF `mimetype` requirement without failing open.
check_mimetype :: proc(book: ^Book, warnings: ^[dynamic]Warning) {
	it := archive.iterator_create(&book.archive)
	defer archive.iterator_destroy(&it)

	first_path := ""
	if fi, _, ok := archive.iterate(&it); ok {
		first_path = fi.path
	}

	fi, find_err := archive.find(&book.archive, MIMETYPE_PATH)
	if find_err != nil {
		add_warning(warnings, .Missing_Mimetype, "Archive is missing required 'mimetype' entry", allocator = book.allocator)
		return
	}

	if first_path != MIMETYPE_PATH {
		add_warning(warnings, .Mimetype_Not_First, "'mimetype' is not the first entry in the archive (first is '%s')", first_path, allocator = book.allocator)
	}

	if fi.method != .Store {
		add_warning(warnings, .Compressed_Mimetype, "'mimetype' entry should be uncompressed (Store), found %v", fi.method, allocator = book.allocator)
	}

	buf: [dynamic]u8
	buf.allocator = context.temp_allocator
	if err := archive.extract(&book.archive, fi.handle, &buf); err != nil {
		add_warning(warnings, .Invalid_Mimetype, "Failed to read 'mimetype' entry: %v", err, allocator = book.allocator)
		return
	}

	raw := string(buf[:])
	if raw != EXPECTED_MIMETYPE {
		if strings.trim_space(raw) == EXPECTED_MIMETYPE {
			add_warning(warnings, .Invalid_Mimetype, "'mimetype' contains extra whitespace around '%s'", EXPECTED_MIMETYPE, allocator = book.allocator)
		} else {
			add_warning(warnings, .Invalid_Mimetype, "Unexpected mimetype '%s' (expected '%s')", strings.trim_space(raw), EXPECTED_MIMETYPE, allocator = book.allocator)
		}
	}
}

// Parse META-INF/container.xml and locate the root OPF package document path.
parse_container :: proc(book: ^Book) -> (package_path: string, err: Error) {
	raw, read_err := read_archive_entry(&book.archive, CONTAINER_XML_PATH, context.temp_allocator)
	if read_err != nil {
		if epub_err, ok := read_err.(Epub_Error); ok && epub_err == .Resource_Not_Found {
			return "", Epub_Error.Missing_Container
		}
		return "", read_err
	}

	doc, xml_err := parse_xml_bytes(raw, context.temp_allocator)
	if xml_err != .None {
		return "", xml_err
	}
	defer xml.destroy(doc)

	if len(doc.elements) == 0 {
		return "", Epub_Error.Invalid_Container
	}

	root_id := xml.Element_ID(0)
	rootfiles_id, rf_ok := xml_find_child(doc, root_id, "rootfiles")
	if !rf_ok {
		return "", Epub_Error.Invalid_Container
	}

	fallback_path := ""
	rootfiles := doc.elements[rootfiles_id]
	for v in rootfiles.value {
		child_id, is_elem := v.(xml.Element_ID)
		if !is_elem {
			continue
		}
		child := doc.elements[child_id]
		if child.kind != .Element || xml_local_name(child.ident) != "rootfile" {
			continue
		}
		full_path, has_path := xml_attr(doc, child_id, "full-path")
		if !has_path || len(strings.trim_space(full_path)) == 0 {
			continue
		}
		media_type, _ := xml_attr(doc, child_id, "media-type")
		if media_type == OPF_MEDIA_TYPE {
			return normalize_archive_path(percent_decode(strings.trim_space(full_path), context.temp_allocator), book.allocator), nil
		}
		if len(fallback_path) == 0 {
			fallback_path = strings.trim_space(full_path)
		}
	}

	if len(fallback_path) > 0 {
		return normalize_archive_path(percent_decode(fallback_path, context.temp_allocator), book.allocator), nil
	}

	return "", Epub_Error.Missing_Rootfile
}

// Parse META-INF/encryption.xml if present and record encrypted/obfuscated resources.
parse_encryption :: proc(book: ^Book, warnings: ^[dynamic]Warning) {
	raw, read_err := read_archive_entry(&book.archive, ENCRYPTION_XML_PATH, context.temp_allocator)
	if read_err != nil {
		// encryption.xml is optional.
		return
	}

	doc, xml_err := parse_xml_bytes(raw, context.temp_allocator)
	if xml_err != .None {
		add_warning(warnings, .Encryption_Parse_Error, "Failed to parse META-INF/encryption.xml: %v", xml_err, allocator = book.allocator)
		return
	}
	defer xml.destroy(doc)

	if len(doc.elements) == 0 {
		return
	}

	entries := make([dynamic]Encrypted_Resource, book.allocator)
	book.encrypted_by_path = make(map[string]int, 8, book.allocator)

	root := doc.elements[0]
	for v in root.value {
		enc_id, is_elem := v.(xml.Element_ID)
		if !is_elem {
			continue
		}
		enc_elem := doc.elements[enc_id]
		if enc_elem.kind != .Element || xml_local_name(enc_elem.ident) != "EncryptedData" {
			continue
		}

		algorithm := ""
		if method_id, ok := xml_find_child(doc, enc_id, "EncryptionMethod"); ok {
			if alg, alg_ok := xml_attr(doc, method_id, "Algorithm"); alg_ok {
				algorithm = strings.trim_space(alg)
			}
		}

		uri := ""
		if cipher_data_id, ok := xml_find_child(doc, enc_id, "CipherData"); ok {
			if cipher_ref_id, ref_ok := xml_find_child(doc, cipher_data_id, "CipherReference"); ref_ok {
				if raw_uri, uri_ok := xml_attr(doc, cipher_ref_id, "URI"); uri_ok {
					uri = strings.trim_space(raw_uri)
				}
			}
		}

		if len(uri) == 0 {
			continue
		}

		norm_path := normalize_archive_path(percent_decode(uri, context.temp_allocator), book.allocator)
		kind: Encryption_Kind
		switch algorithm {
		case FONT_OBFUSCATION_IDPF_URI:
			kind = .Font_Obfuscation_IDPF
		case FONT_OBFUSCATION_ADOBE_URI:
			kind = .Font_Obfuscation_Adobe
		case "":
			kind = .Unknown
		case:
			kind = .Encrypted
		}

		if kind == .Unknown || kind == .Encrypted {
			add_warning(warnings, .Unknown_Encryption, "Encrypted resource '%s' uses algorithm '%s'", norm_path, algorithm, allocator = book.allocator)
		}

		idx := len(entries)
		append(&entries, Encrypted_Resource{
			path      = norm_path,
			algorithm = strings.clone(algorithm, book.allocator),
			kind      = kind,
		})
		book.encrypted_by_path[norm_path] = idx
	}

	book.encrypted_resources = entries[:]
}

// Read an archive entry into a slice allocated with `allocator`.
read_archive_entry :: proc(a: ^archive.Archive, archive_path: string, allocator := context.allocator) -> (data: []u8, err: Error) {
	fi, find_err := archive.find(a, archive_path)
	if find_err != nil {
		if find_err == archive.General_Error.Not_Found {
			return nil, Epub_Error.Resource_Not_Found
		}
		return nil, find_err
	}

	buf := make([dynamic]u8, allocator)
	if extract_err := archive.extract(a, fi.handle, &buf); extract_err != nil {
		delete(buf)
		return nil, extract_err
	}
	return buf[:], nil
}
