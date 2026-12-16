package epub

import "core:archive"
import "core:archive/zip"
import "core:bytes"
import "core:io"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"

@(private="file")
Zip_Test_File :: struct {
	path:   string,
	data:   string,
	method: archive.Method,
}

@(private="file")
build_test_zip :: proc(t: ^testing.T, files: []Zip_Test_File, allocator := context.allocator) -> []u8 {
	buf: bytes.Buffer
	bytes.buffer_init_allocator(&buf, 0, 4096, allocator)

	zw: zip.Writer
	err := zip.create_from_stream(&zw, bytes.buffer_to_stream(&buf))
	testing.expect_value(t, err, nil)
	defer zip.close_writer(&zw)

	for f in files {
		opts := zip.Entry_Options{method = f.method}
		werr := zip.write_entry(&zw, f.path, transmute([]u8)f.data, opts)
		testing.expect_value(t, werr, nil)
	}

	cerr := zip.commit(&zw)
	testing.expect_value(t, cerr, nil)

	out := bytes.buffer_to_bytes(&buf)
	// Return owned copy and destroy buffer cleanly.
	cloned := make([]u8, len(out), allocator)
	copy(cloned, out)
	bytes.buffer_destroy(&buf)
	return cloned
}

@(private="file")
has_warning_code :: proc(warnings: []Warning, code: Warning_Code) -> bool {
	for w in warnings {
		if w.code == code {
			return true
		}
	}
	return false
}

@(test)
test_path_and_href_resolution :: proc(t: ^testing.T) {
	p, f := split_href("Text/ch01.xhtml#sec2")
	testing.expect_value(t, p, "Text/ch01.xhtml")
	testing.expect_value(t, f, "sec2")

	p2, f2 := split_href("Text/ch01.xhtml")
	testing.expect_value(t, p2, "Text/ch01.xhtml")
	testing.expect_value(t, f2, "")

	dec := percent_decode("Chapter%201%20%28Intro%29.xhtml")
	defer delete(dec)
	testing.expect_value(t, dec, "Chapter 1 (Intro).xhtml")

	ap, frag := resolve_href("OEBPS/Text/nav.xhtml", "../Images/Cover%20Art.jpg#top")
	defer {
		delete(ap)
		delete(frag)
	}
	testing.expect_value(t, ap, "OEBPS/Images/Cover Art.jpg")
	testing.expect_value(t, frag, "top")

	same_doc, same_frag := resolve_href("OEBPS/Text/ch01.xhtml", "#footnote-1")
	defer {
		delete(same_doc)
		delete(same_frag)
	}
	testing.expect_value(t, same_doc, "OEBPS/Text/ch01.xhtml")
	testing.expect_value(t, same_frag, "footnote-1")

	win_norm := normalize_archive_path("/OEBPS\\Text\\..\\Styles/main.css")
	defer delete(win_norm)
	testing.expect_value(t, win_norm, "OEBPS/Styles/main.css")

	ext_url, ext_frag := resolve_href("OEBPS/package.opf", "https://example.com/a#b")
	defer {
		delete(ext_url)
		delete(ext_frag)
	}
	testing.expect_value(t, ext_url, "https://example.com/a")
	testing.expect_value(t, ext_frag, "b")
}

@(test)
test_epub3_synthetic_bytes_and_stream :: proc(t: ^testing.T) {
	container_xml :: `<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/package.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>`

	package_opf :: `<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid" xml:lang="en">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title id="t-main">The Odin Chronicles</dc:title>
    <dc:title id="t-sub">Book One</dc:title>
    <meta refines="#t-main" property="title-type">main</meta>
    <meta refines="#t-main" property="file-as">Odin Chronicles, The</meta>
    <meta refines="#t-main" property="display-seq">1</meta>
    <meta refines="#t-sub" property="title-type">subtitle</meta>
    <dc:creator id="c1">Alice Author</dc:creator>
    <meta refines="#c1" property="role" scheme="marc:relators">aut</meta>
    <meta refines="#c1" property="file-as">Author, Alice</meta>
    <dc:creator id="c2">Bob Illustrator</dc:creator>
    <meta refines="#c2" property="role" scheme="marc:relators">ill</meta>
    <dc:language>en-US</dc:language>
    <dc:identifier id="uid">urn:uuid:12345678-1234-1234-1234-1234567890ab</dc:identifier>
    <dc:publisher>Test Press</dc:publisher>
    <dc:subject>Fantasy</dc:subject>
    <dc:subject>Systems</dc:subject>
    <meta property="dcterms:modified">2026-01-15T12:00:00Z</meta>
    <meta id="col1" property="belongs-to-collection">Chronicles Series</meta>
    <meta refines="#col1" property="collection-type">series</meta>
    <meta refines="#col1" property="group-position">1</meta>
    <meta property="rendition:layout">reflowable</meta>
    <meta property="rendition:orientation">auto</meta>
    <meta property="rendition:spread">landscape</meta>
  </metadata>
  <manifest>
    <item id="nav" href="Text/nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
    <item id="cover-img" href="Images/cover.jpg" media-type="image/jpeg" properties="cover-image"/>
    <item id="ch1" href="Text/Chapter%201.xhtml" media-type="application/xhtml+xml"/>
    <item id="ch2" href="Text/Chapter%202.xhtml" media-type="application/xhtml+xml"/>
    <item id="style" href="Styles/main.css" media-type="text/css"/>
  </manifest>
  <spine page-progression-direction="rtl">
    <itemref idref="ch1"/>
    <itemref idref="ch2" linear="no" properties="page-spread-left"/>
  </spine>
</package>`

	nav_xhtml :: `<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
<head><title>Navigation</title></head>
<body>
  <nav epub:type="toc">
    <h1>Contents</h1>
    <ol>
      <li>
        <span>Part I &mdash; Beginning</span>
        <ol>
          <li><a href="Chapter%201.xhtml#start">Chapter 1:&nbsp;Awakening</a></li>
        </ol>
      </li>
      <li><a href="Chapter%202.xhtml">Chapter 2: <em>Aftermath</em></a></li>
    </ol>
  </nav>
  <nav epub:type="landmarks">
    <ol>
      <li><a epub:type="bodymatter" href="Chapter%201.xhtml">Start Reading</a></li>
    </ol>
  </nav>
  <nav epub:type="page-list">
    <ol>
      <li><a href="Chapter%201.xhtml#p1">1</a></li>
      <li><a href="Chapter%202.xhtml#p2">2</a></li>
    </ol>
  </nav>
</body>
</html>`

	ch1_xhtml :: `<html xmlns="http://www.w3.org/1999/xhtml"><body><p>Hello Chapter 1</p></body></html>`
	ch2_xhtml :: `<html xmlns="http://www.w3.org/1999/xhtml"><body><p>Hello Chapter 2</p></body></html>`
	cover_bytes :: "\xFF\xD8\xFF\xE0FAKEJPEG"

	epub_bytes := build_test_zip(t, {
		{"mimetype", "application/epub+zip", .Store},
		{"META-INF/container.xml", container_xml, .Deflate},
		{"OEBPS/package.opf", package_opf, .Deflate},
		{"OEBPS/Text/nav.xhtml", nav_xhtml, .Deflate},
		{"OEBPS/Text/Chapter 1.xhtml", ch1_xhtml, .Deflate},
		{"OEBPS/Text/Chapter 2.xhtml", ch2_xhtml, .Deflate},
		{"OEBPS/Images/cover.jpg", cover_bytes, .Store},
		{"OEBPS/Styles/main.css", "body { color: black; }", .Deflate},
	})
	defer delete(epub_bytes)

	// Verify zero leaks using a dedicated tracking allocator passed to epub.open.
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)

	book, err := open(epub_bytes, allocator = alloc)
	testing.expect_value(t, err, nil)
	if err != nil {
		return
	}

	testing.expect(t, book.arena != nil)
	if book.arena != nil {
		testing.expect_value(t, book.arena.block_allocator, alloc)
		testing.expect_value(t, book.allocator.data, rawptr(book.arena))
	}

	testing.expect_value(t, book.version, Version.EPUB_3)
	testing.expect_value(t, book.version_string, "3.0")
	testing.expect_value(t, book.package_path, "OEBPS/package.opf")
	testing.expect_value(t, book.package_dir, "OEBPS")
	testing.expect_value(t, len(book.warnings), 0)

	// Metadata & refinements.
	testing.expect_value(t, title(&book), "The Odin Chronicles")
	testing.expect_value(t, len(book.metadata.titles), 2)
	testing.expect_value(t, book.metadata.titles[0].type, Title_Type.Main)
	testing.expect_value(t, book.metadata.titles[0].file_as, "Odin Chronicles, The")
	testing.expect_value(t, book.metadata.titles[0].display_seq, 1)
	testing.expect_value(t, book.metadata.titles[1].type, Title_Type.Subtitle)

	testing.expect_value(t, len(book.metadata.creators), 2)
	testing.expect_value(t, book.metadata.creators[0].name, "Alice Author")
	testing.expect_value(t, book.metadata.creators[0].role, "aut")
	testing.expect_value(t, book.metadata.creators[0].role_scheme, "marc:relators")
	testing.expect_value(t, book.metadata.creators[0].file_as, "Author, Alice")
	testing.expect_value(t, book.metadata.creators[1].role, "ill")

	testing.expect_value(t, unique_identifier(&book), "urn:uuid:12345678-1234-1234-1234-1234567890ab")
	testing.expect_value(t, book.metadata.modified, "2026-01-15T12:00:00Z")
	testing.expect_value(t, len(book.metadata.collections), 1)
	testing.expect_value(t, book.metadata.collections[0].name, "Chronicles Series")
	testing.expect_value(t, book.metadata.collections[0].type, "series")
	testing.expect_value(t, book.metadata.collections[0].position, "1")
	testing.expect_value(t, book.metadata.rendition.layout, "reflowable")
	testing.expect_value(t, book.metadata.rendition.spread, "landscape")

	// Manifest & Spine.
	testing.expect_value(t, len(book.manifest), 5)
	ch1_item, ch1_ok := find_manifest_by_id(&book, "ch1")
	testing.expect(t, ch1_ok)
	testing.expect_value(t, ch1_item.path, "OEBPS/Text/Chapter 1.xhtml")
	_, path_ok := find_manifest_by_path(&book, "OEBPS/Text/Chapter 1.xhtml")
	testing.expect(t, path_ok)

	testing.expect_value(t, book.page_progression_direction, Page_Progression_Direction.RTL)
	testing.expect_value(t, len(book.spine), 2)
	testing.expect_value(t, book.spine[0].linear, true)
	testing.expect_value(t, book.spine[1].linear, false)
	testing.expect(t, has_property(book.spine[1].properties, "page-spread-left"))

	// Navigation (nested TOC, HTML entities, landmarks, page-list).
	testing.expect_value(t, book.nav_source, Navigation_Source.EPUB3_Nav)
	testing.expect_value(t, len(book.toc), 2)
	testing.expect_value(t, book.toc[0].label, "Part I — Beginning")
	testing.expect_value(t, book.toc[0].path, "")
	testing.expect_value(t, len(book.toc[0].children), 1)
	testing.expect_value(t, book.toc[0].children[0].path, "OEBPS/Text/Chapter 1.xhtml")
	testing.expect_value(t, book.toc[0].children[0].fragment, "start")
	testing.expect_value(t, book.toc[1].label, "Chapter 2: Aftermath")
	testing.expect_value(t, book.toc[1].path, "OEBPS/Text/Chapter 2.xhtml")

	testing.expect_value(t, len(book.landmarks), 1)
	testing.expect_value(t, book.landmarks[0].type, "bodymatter")
	testing.expect_value(t, book.landmarks[0].path, "OEBPS/Text/Chapter 1.xhtml")

	testing.expect_value(t, len(book.page_list), 2)
	testing.expect_value(t, book.page_list[0].label, "1")
	testing.expect_value(t, book.page_list[0].fragment, "p1")

	// On-demand resource reading & cover.
	ch1_data, rerr := read_spine_item(&book, 0, alloc)
	testing.expect_value(t, rerr, nil)
	testing.expect_value(t, string(ch1_data), ch1_xhtml)
	delete(ch1_data, alloc)

	_, oob_err := read_spine_item(&book, 99, alloc)
	testing.expect_value(t, oob_err, Epub_Error.Spine_Index_Out_Of_Range)

	cover_data, cover_mime, cerr := read_cover(&book, alloc)
	testing.expect_value(t, cerr, nil)
	testing.expect_value(t, cover_mime, "image/jpeg")
	testing.expect_value(t, string(cover_data), cover_bytes)
	delete(cover_data, alloc)

	// Streaming via read_resource_to_writer and open_resource.
	sb: strings.Builder
	strings.builder_init(&sb, alloc)
	werr := read_resource_to_writer(&book, "OEBPS/Styles/main.css", strings.to_writer(&sb))
	testing.expect_value(t, werr, nil)
	testing.expect_value(t, strings.to_string(sb), "body { color: black; }")
	strings.builder_destroy(&sb)

	reader, oerr := open_resource(&book, "OEBPS/Text/Chapter 2.xhtml")
	testing.expect_value(t, oerr, nil)
	sb2: strings.Builder
	strings.builder_init(&sb2, alloc)
	_, copy_err := io.copy(strings.to_writer(&sb2), reader)
	testing.expect_value(t, copy_err, io.Error.None)
	testing.expect_value(t, strings.to_string(sb2), ch2_xhtml)
	strings.builder_destroy(&sb2)
	close_resource(reader)

	paths, lerr := list_archive_paths(&book, alloc)
	testing.expect_value(t, lerr, nil)
	testing.expect_value(t, len(paths), 8)
	for p in paths {
		delete(p, alloc)
	}
	delete(paths, alloc)

	close(&book)
	close(&book)

	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)

	// Also verify open_from_stream with bytes.Reader.
	br: bytes.Reader
	bytes.reader_init(&br, epub_bytes)
	stream_book, serr := open(bytes.reader_to_stream(&br), allocator = alloc)
	testing.expect_value(t, serr, nil)
	testing.expect_value(t, title(&stream_book), "The Odin Chronicles")
	close(&stream_book)

	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_epub2_ncx_guide_and_calibre_series :: proc(t: ^testing.T) {
	container_xml :: `<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>`

	content_opf :: `<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="uuid_id">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:opf="http://www.idpf.org/2007/opf">
    <dc:title>Legacy Tale</dc:title>
    <dc:creator opf:role="aut" opf:file-as="Doe, Jane">Jane Doe</dc:creator>
    <dc:language>en</dc:language>
    <dc:identifier id="uuid_id" opf:scheme="uuid">abc-123</dc:identifier>
    <meta name="cover" content="cover-id"/>
    <meta name="calibre:series" content="Legacy Saga"/>
    <meta name="calibre:series_index" content="2.5"/>
  </metadata>
  <manifest>
    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
    <item id="cover-id" href="cover.png" media-type="image/png"/>
    <item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine toc="ncx">
    <itemref idref="ch1"/>
  </spine>
  <guide>
    <reference type="text" title="Start" href="ch1.xhtml#begin"/>
  </guide>
</package>`

	toc_ncx :: `<?xml version="1.0" encoding="utf-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
  <navMap>
    <navPoint id="np1" playOrder="1">
      <navLabel><text>Part 1</text></navLabel>
      <content src="ch1.xhtml"/>
      <navPoint id="np1_1" playOrder="2">
        <navLabel><text>Section 1.1</text></navLabel>
        <content src="ch1.xhtml#s1"/>
      </navPoint>
    </navPoint>
  </navMap>
  <pageList>
    <pageTarget id="pt1" type="normal">
      <navLabel><text>i</text></navLabel>
      <content src="ch1.xhtml#pi"/>
    </pageTarget>
  </pageList>
</ncx>`

	epub_bytes := build_test_zip(t, {
		{"mimetype", "application/epub+zip", .Store},
		{"META-INF/container.xml", container_xml, .Deflate},
		{"content.opf", content_opf, .Deflate},
		{"toc.ncx", toc_ncx, .Deflate},
		{"cover.png", "PNGDATA", .Store},
		{"ch1.xhtml", "<html/>", .Deflate},
	})
	defer delete(epub_bytes)

	book, err := open(epub_bytes)
	testing.expect_value(t, err, nil)
	defer close(&book)

	testing.expect_value(t, book.version, Version.EPUB_2)
	testing.expect_value(t, book.package_dir, "")
	testing.expect_value(t, len(book.warnings), 0)
	testing.expect_value(t, title(&book), "Legacy Tale")
	testing.expect_value(t, book.metadata.creators[0].role, "aut")
	testing.expect_value(t, book.metadata.creators[0].file_as, "Doe, Jane")
	testing.expect_value(t, len(book.metadata.collections), 1)
	testing.expect_value(t, book.metadata.collections[0].name, "Legacy Saga")
	testing.expect_value(t, book.metadata.collections[0].position, "2.5")

	cover, cover_ok := cover_item(&book)
	testing.expect(t, cover_ok)
	testing.expect_value(t, cover.path, "cover.png")

	testing.expect_value(t, book.nav_source, Navigation_Source.EPUB2_NCX)
	testing.expect_value(t, len(book.toc), 1)
	testing.expect_value(t, book.toc[0].label, "Part 1")
	testing.expect_value(t, book.toc[0].play_order, 1)
	testing.expect_value(t, len(book.toc[0].children), 1)
	testing.expect_value(t, book.toc[0].children[0].fragment, "s1")

	testing.expect_value(t, len(book.landmarks), 1)
	testing.expect_value(t, book.landmarks[0].type, "text")
	testing.expect_value(t, book.landmarks[0].fragment, "begin")

	testing.expect_value(t, len(book.page_list), 1)
	testing.expect_value(t, book.page_list[0].label, "i")
}

@(test)
test_warnings_fallback_and_encryption :: proc(t: ^testing.T) {
	container_xml :: `<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>`

	// EPUB 3 missing dcterms:modified, broken nav.xhtml (should fallback to toc.ncx),
	// compressed mimetype not first, and encryption.xml with font obfuscation + DRM.
	content_opf :: `<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Quirky Book</dc:title>
    <dc:identifier id="uid">id-1</dc:identifier>
    <dc:language>en</dc:language>
  </metadata>
  <manifest>
    <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
    <item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
    <item id="font1" href="Fonts/f.otf" media-type="font/otf"/>
  </manifest>
  <spine toc="ncx">
    <itemref idref="ch1"/>
    <itemref idref="does-not-exist"/>
  </spine>
</package>`

	toc_ncx :: `<?xml version="1.0" encoding="utf-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
  <navMap>
    <navPoint id="p1" playOrder="1">
      <navLabel><text>Fallback Chapter</text></navLabel>
      <content src="ch1.xhtml"/>
    </navPoint>
  </navMap>
</ncx>`

	encryption_xml :: `<?xml version="1.0" encoding="UTF-8"?>
<encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
  <enc:EncryptedData>
    <enc:EncryptionMethod Algorithm="http://www.idpf.org/2008/embedding"/>
    <enc:CipherData><enc:CipherReference URI="OEBPS/Fonts/f.otf"/></enc:CipherData>
  </enc:EncryptedData>
  <enc:EncryptedData>
    <enc:EncryptionMethod Algorithm="http://www.w3.org/2001/04/xmlenc#aes128-cbc"/>
    <enc:CipherData><enc:CipherReference URI="OEBPS/ch1.xhtml"/></enc:CipherData>
  </enc:EncryptedData>
</encryption>`

	epub_bytes := build_test_zip(t, {
		{"META-INF/container.xml", container_xml, .Deflate},
		// Not first, extra whitespace, and compressible so zip writer keeps Deflate.
		{"mimetype", "application/epub+zip                                                                ", .Deflate},
		{"META-INF/encryption.xml", encryption_xml, .Deflate},
		{"OEBPS/content.opf", content_opf, .Deflate},
		{"OEBPS/nav.xhtml", "<html BROKEN XML><unclosed>", .Deflate},
		{"OEBPS/toc.ncx", toc_ncx, .Deflate},
		{"OEBPS/ch1.xhtml", "<html/>", .Deflate},
		{"OEBPS/Fonts/f.otf", "FONT", .Deflate},
	})
	defer delete(epub_bytes)

	book, err := open(epub_bytes)
	testing.expect_value(t, err, nil)
	defer close(&book)

	testing.expect(t, has_warning_code(book.warnings, .Mimetype_Not_First))
	testing.expect(t, has_warning_code(book.warnings, .Compressed_Mimetype))
	testing.expect(t, has_warning_code(book.warnings, .Invalid_Mimetype))
	testing.expect(t, has_warning_code(book.warnings, .Missing_Modified_Timestamp))
	testing.expect(t, has_warning_code(book.warnings, .Invalid_Spine_Reference))
	testing.expect(t, has_warning_code(book.warnings, .Navigation_Parse_Error))
	testing.expect(t, has_warning_code(book.warnings, .Unknown_Encryption))

	// Fallback to NCX succeeded!
	testing.expect_value(t, book.nav_source, Navigation_Source.EPUB2_NCX)
	testing.expect_value(t, len(book.toc), 1)
	testing.expect_value(t, book.toc[0].label, "Fallback Chapter")

	// Encryption awareness.
	font_kind, font_enc := is_encrypted(&book, "OEBPS/Fonts/f.otf")
	testing.expect(t, font_enc)
	testing.expect_value(t, font_kind, Encryption_Kind.Font_Obfuscation_IDPF)

	ch_kind, ch_enc := is_encrypted(&book, "OEBPS/ch1.xhtml")
	testing.expect(t, ch_enc)
	testing.expect_value(t, ch_kind, Encryption_Kind.Encrypted)
	testing.expect(t, has_drm(&book))
}

@(test)
test_fatal_errors_free_cleanly :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)

	// 1. Not a valid archive.
	bad_bytes := transmute([]u8)string("this is definitely not an epub or zip archive")
	_, err1 := open(bad_bytes, allocator = alloc)
	testing.expect(t, err1 != nil)

	// 2. Valid ZIP missing META-INF/container.xml.
	no_container := build_test_zip(t, {
		{"mimetype", "application/epub+zip", .Store},
	})
	defer delete(no_container)

	_, err2 := open(no_container, allocator = alloc)
	testing.expect_value(t, err2, Epub_Error.Missing_Container)

	// 3. Container pointing to missing OPF.
	missing_opf := build_test_zip(t, {
		{"mimetype", "application/epub+zip", .Store},
		{"META-INF/container.xml", `<container version="1.0"><rootfiles><rootfile full-path="OEBPS/missing.opf" media-type="application/oebps-package+xml"/></rootfiles></container>`, .Deflate},
	})
	defer delete(missing_opf)

	_, err3 := open(missing_opf, allocator = alloc)
	testing.expect_value(t, err3, Epub_Error.Missing_Package_Document)

	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_real_corpus_if_present :: proc(t: ^testing.T) {
	corpus_dir :: "test_epubs"
	if !os.is_dir(corpus_dir) {
		return
	}

	entries, read_err := os.read_all_directory_by_path(corpus_dir, context.temp_allocator)
	if read_err != nil {
		return
	}

	tested := 0
	for entry in entries {
		if entry.type != .Regular || !strings.has_suffix(strings.to_lower(entry.name, context.temp_allocator), ".epub") {
			continue
		}

		full_path, join_err := filepath.join({corpus_dir, entry.name}, context.temp_allocator)
		testing.expect_value(t, join_err, nil)

		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		alloc := mem.tracking_allocator(&track)

		book, err := open(full_path, allocator = alloc)
		testing.expectf(t, err == nil, "Failed to open %s: %v", entry.name, err)
		if err == nil {
			testing.expectf(t, len(title(&book)) > 0, "%s: empty title", entry.name)
			testing.expectf(t, len(book.manifest) > 0, "%s: empty manifest", entry.name)
			testing.expectf(t, len(book.spine) > 0, "%s: empty spine", entry.name)
			testing.expectf(t, len(book.toc) > 0, "%s: empty TOC", entry.name)

			// Verify first spine item can be read cleanly.
			ch_bytes, ch_err := read_spine_item(&book, 0, alloc)
			testing.expectf(t, ch_err == nil && len(ch_bytes) > 0, "%s: failed to read spine[0]: %v", entry.name, ch_err)
			delete(ch_bytes, alloc)

			// Verify cover can be read if declared.
			if _, has_cov := cover_item(&book); has_cov {
				cov_bytes, cov_mime, cov_err := read_cover(&book, alloc)
				testing.expectf(t, cov_err == nil && len(cov_bytes) > 0 && len(cov_mime) > 0, "%s: failed to read cover: %v", entry.name, cov_err)
				delete(cov_bytes, alloc)
			}

			close(&book)
			tested += 1
		}

		testing.expectf(t, len(track.allocation_map) == 0, "%s leaked %d allocations", entry.name, len(track.allocation_map))
		testing.expectf(t, len(track.bad_free_array) == 0, "%s had %d bad frees", entry.name, len(track.bad_free_array))
		mem.tracking_allocator_destroy(&track)
	}

	testing.expect(t, tested > 0)
}

@(test)
test_cover_fallback_manifest_and_archive :: proc(t: ^testing.T) {
	container_xml :: `<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>`

	cover_bytes :: "\xFF\xD8\xFF\xE0REALCOVER"

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)

	opf_manifest_filename :: `<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Manifest Filename Cover</dc:title>
    <dc:identifier id="uid">id-1</dc:identifier>
    <dc:language>en</dc:language>
  </metadata>
  <manifest>
    <item id="cover" href="Text/cover.xhtml" media-type="application/xhtml+xml"/>
    <item id="Cover.jpg" href="Images/Cover.jpg" media-type="image/jpeg"/>
  </manifest>
  <spine><itemref idref="cover"/></spine>
</package>`

	epub1 := build_test_zip(t, {
		{"mimetype", "application/epub+zip", .Store},
		{"META-INF/container.xml", container_xml, .Deflate},
		{"OEBPS/content.opf", opf_manifest_filename, .Deflate},
		{"OEBPS/Text/cover.xhtml", "<html/>", .Deflate},
		{"OEBPS/Images/Cover.jpg", cover_bytes, .Store},
	})
	defer delete(epub1)

	b1, e1 := open(epub1, allocator = alloc)
	testing.expect_value(t, e1, nil)
	c1_item, c1_ok := cover_item(&b1)
	testing.expect(t, c1_ok)
	testing.expect_value(t, c1_item.path, "OEBPS/Images/Cover.jpg")
	c1_data, c1_mime, c1_err := read_cover(&b1, alloc)
	testing.expect_value(t, c1_err, nil)
	testing.expect_value(t, c1_mime, "image/jpeg")
	testing.expect_value(t, string(c1_data), cover_bytes)
	delete(c1_data, alloc)
	close(&b1)

	opf_unlisted_cover :: `<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Archive Only Cover</dc:title>
    <dc:identifier id="uid">id-2</dc:identifier>
    <dc:language>en</dc:language>
    <meta name="cover" content="cover"/>
  </metadata>
  <manifest>
    <item id="cover" href="Text/cover.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine><itemref idref="cover"/></spine>
</package>`

	epub2 := build_test_zip(t, {
		{"mimetype", "application/epub+zip", .Store},
		{"META-INF/container.xml", container_xml, .Deflate},
		{"OEBPS/content.opf", opf_unlisted_cover, .Deflate},
		{"OEBPS/Text/cover.xhtml", "<html/>", .Deflate},
		{"__MACOSX/OEBPS/Images/Cover.jpg", "JUNK", .Store},
		{"OEBPS/Images/Cover.jpg", cover_bytes, .Store},
	})
	defer delete(epub2)

	b2, e2 := open(epub2, allocator = alloc)
	testing.expect_value(t, e2, nil)
	_, c2_has_item := cover_item(&b2)
	testing.expect(t, !c2_has_item)
	testing.expect_value(t, b2.cover_archive_path, "OEBPS/Images/Cover.jpg")
	c2_data, c2_mime, c2_err := read_cover(&b2, alloc)
	testing.expect_value(t, c2_err, nil)
	testing.expect_value(t, c2_mime, "image/jpeg")
	testing.expect_value(t, string(c2_data), cover_bytes)
	delete(c2_data, alloc)
	close(&b2)

	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}
