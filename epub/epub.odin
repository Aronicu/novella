package epub

import "core:archive"
import _ "core:archive/zip"
import "core:io"
import "core:mem"
import "core:strings"

// Open an EPUB from a file path, byte slice, or seekable `io.Stream`.
open :: proc{open_from_path, open_from_bytes, open_from_stream}

// Open an EPUB file from disk. Call `close(&book)` when done.
open_from_path :: proc(path: string, allocator := context.allocator) -> (book: Book, err: Error) {
	a, a_err := archive.open_from_path(path, allocator = allocator)
	if a_err != nil {
		return {}, a_err
	}
	return init_book_from_archive(a, allocator)
}

// Open an EPUB held in memory. `data` must remain valid until `close(&book)` is called.
open_from_bytes :: proc(data: []u8, allocator := context.allocator) -> (book: Book, err: Error) {
	a, a_err := archive.open_from_bytes(data, allocator = allocator)
	if a_err != nil {
		return {}, a_err
	}
	return init_book_from_archive(a, allocator)
}

// Open an EPUB from a seekable `io.Stream`. The caller keeps ownership of the stream and must keep it open until `close(&book)`.
open_from_stream :: proc(stream: io.Stream, allocator := context.allocator) -> (book: Book, err: Error) {
	a, a_err := archive.open_from_stream(stream, allocator = allocator)
	if a_err != nil {
		return {}, a_err
	}
	return init_book_from_archive(a, allocator)
}

@(private)
init_book_from_archive :: proc(a: archive.Archive, backing_allocator: mem.Allocator) -> (book: Book, err: Error) {
	book.archive = a
	book.cover_manifest_index = -1

	defer if err != nil {
		close(&book)
	}

	if book.archive.format != .Zip {
		return book, Epub_Error.Not_A_Zip
	}

	arena, alloc_err := new(mem.Dynamic_Arena, backing_allocator)
	if alloc_err != nil {
		return book, alloc_err
	}
	mem.dynamic_arena_init(arena, block_allocator = backing_allocator, array_allocator = backing_allocator)
	book.arena = arena
	book.allocator = mem.dynamic_arena_allocator(arena)

	warnings := make([dynamic]Warning, book.allocator)

	// 1. Validate OCF mimetype (non-fatal warnings only).
	check_mimetype(&book, &warnings)

	// 2. Locate root OPF via META-INF/container.xml.
	pkg_path := parse_container(&book) or_return
	book.package_path = pkg_path
	book.package_dir  = package_dir_from_path(pkg_path, book.allocator)

	// 3. Parse optional META-INF/encryption.xml.
	parse_encryption(&book, &warnings)

	// 4. Parse OPF package document.
	guide_landmarks := parse_package_document(&book, &warnings) or_return

	// 5. Parse EPUB 3 Nav / EPUB 2 NCX navigation.
	parse_navigation(&book, guide_landmarks[:], &warnings)

	book.warnings = warnings[:]
	return book, nil
}

// Close the archive and free all memory allocated for `book`.
close :: proc(book: ^Book) {
	if book == nil {
		return
	}

	archive.close(&book.archive)

	if book.arena != nil {
		backing := book.arena.block_allocator
		mem.dynamic_arena_destroy(book.arena)
		free(book.arena, backing)
	}

	book^ = {}
}

// Return the book's primary title (preferring `Title_Type.Main`, falling back to the first title).
title :: proc(book: ^Book) -> string {
	for t in book.metadata.titles {
		if t.type == .Main && len(t.value) > 0 {
			return t.value
		}
	}
	if len(book.metadata.titles) > 0 {
		return book.metadata.titles[0].value
	}
	return ""
}

// Return the book's unique identifier value (matching `<package unique-identifier="...">`, or first identifier).
unique_identifier :: proc(book: ^Book) -> string {
	for ident in book.metadata.identifiers {
		if ident.is_unique {
			return ident.value
		}
	}
	if len(book.metadata.identifiers) > 0 {
		return book.metadata.identifiers[0].value
	}
	return ""
}

// Look up a manifest item by its OPF `id`.
find_manifest_by_id :: proc(book: ^Book, id: string) -> (^Manifest_Item, bool) {
	if idx, ok := book.manifest_by_id[id]; ok {
		return &book.manifest[idx], true
	}
	return nil, false
}

// Look up a manifest item by its normalized archive-root-relative path.
find_manifest_by_path :: proc(book: ^Book, path: string) -> (^Manifest_Item, bool) {
	norm := normalize_archive_path(path, context.temp_allocator)
	if idx, ok := book.manifest_by_path[norm]; ok {
		return &book.manifest[idx], true
	}
	return nil, false
}

// Return the resolved cover image manifest item, if one exists.
cover_item :: proc(book: ^Book) -> (^Manifest_Item, bool) {
	if book.cover_manifest_index >= 0 && book.cover_manifest_index < len(book.manifest) {
		return &book.manifest[book.cover_manifest_index], true
	}
	return nil, false
}

// Return the manifest item referenced by `book.spine[spine_index]`.
spine_manifest_item :: proc(book: ^Book, spine_index: int) -> (^Manifest_Item, bool) {
	if spine_index < 0 || spine_index >= len(book.spine) {
		return nil, false
	}
	idx := book.spine[spine_index].manifest_index
	if idx < 0 || idx >= len(book.manifest) {
		return nil, false
	}
	return &book.manifest[idx], true
}

// Check whether an archive path is listed in `META-INF/encryption.xml`.
is_encrypted :: proc(book: ^Book, archive_path: string) -> (Encryption_Kind, bool) {
	norm := normalize_archive_path(archive_path, context.temp_allocator)
	if idx, ok := book.encrypted_by_path[norm]; ok {
		return book.encrypted_resources[idx].kind, true
	}
	return .Unknown, false
}

// Return true if the EPUB contains any DRM/non-font-obfuscation encrypted resources.
has_drm :: proc(book: ^Book) -> bool {
	for enc in book.encrypted_resources {
		if enc.kind == .Encrypted || enc.kind == .Unknown {
			return true
		}
	}
	return false
}

// Read any resource inside the EPUB archive by its archive-root-relative path.
// Caller owns the returned byte slice and must free it with `delete(data, allocator)`.
read_resource :: proc(book: ^Book, archive_path: string, allocator := context.allocator) -> (data: []u8, err: Error) {
	norm := normalize_archive_path(archive_path, context.temp_allocator)
	return read_archive_entry(&book.archive, norm, allocator)
}

// Stream any resource inside the EPUB archive directly to an `io.Writer`.
read_resource_to_writer :: proc(book: ^Book, archive_path: string, w: io.Writer) -> Error {
	norm := normalize_archive_path(archive_path, context.temp_allocator)
	fi, find_err := archive.find(&book.archive, norm)
	if find_err != nil {
		if find_err == archive.General_Error.Not_Found {
			return Epub_Error.Resource_Not_Found
		}
		return find_err
	}
	return archive.extract(&book.archive, fi.handle, w)
}

// Open an `io.Reader` for streaming an archive resource. Close it with `close_resource(r)`.
open_resource :: proc(book: ^Book, archive_path: string) -> (r: io.Reader, err: Error) {
	norm := normalize_archive_path(archive_path, context.temp_allocator)
	fi, find_err := archive.find(&book.archive, norm)
	if find_err != nil {
		if find_err == archive.General_Error.Not_Found {
			return {}, Epub_Error.Resource_Not_Found
		}
		return {}, find_err
	}
	reader, a_err := archive.open_member(&book.archive, fi.handle)
	if a_err != nil {
		return {}, a_err
	}
	return reader, nil
}

// Close an `io.Reader` opened by `open_resource`.
close_resource :: proc(r: io.Reader) {
	archive.close_member(r)
}

// Read the raw bytes of a manifest item. Caller owns the returned slice.
read_manifest_item :: proc(book: ^Book, item: ^Manifest_Item, allocator := context.allocator) -> (data: []u8, err: Error) {
	if item == nil {
		return nil, Epub_Error.Resource_Not_Found
	}
	return read_resource(book, item.path, allocator)
}

// Read the raw bytes of the spine item at `spine_index`. Caller owns the returned slice.
read_spine_item :: proc(book: ^Book, spine_index: int, allocator := context.allocator) -> (data: []u8, err: Error) {
	if spine_index < 0 || spine_index >= len(book.spine) {
		return nil, Epub_Error.Spine_Index_Out_Of_Range
	}
	item, ok := spine_manifest_item(book, spine_index)
	if !ok {
		return nil, Epub_Error.Resource_Not_Found
	}
	return read_manifest_item(book, item, allocator)
}

// Read the raw bytes of the book's cover image and return its MIME media-type.
// Caller owns the returned byte slice (the `media_type` string borrows from `book`).
read_cover :: proc(book: ^Book, allocator := context.allocator) -> (data: []u8, media_type: string, err: Error) {
	if item, ok := cover_item(book); ok {
		bytes := read_manifest_item(book, item, allocator) or_return
		mime := item.media_type
		if len(mime) == 0 {
			mime = book.cover_media_type
		}
		return bytes, mime, nil
	}
	if len(book.cover_archive_path) > 0 {
		bytes := read_archive_entry(&book.archive, book.cover_archive_path, allocator) or_return
		return bytes, book.cover_media_type, nil
	}
	return nil, "", Epub_Error.Cover_Not_Found
}

// List all member paths in the underlying ZIP archive. Caller owns the slice and each string.
list_archive_paths :: proc(book: ^Book, allocator := context.allocator) -> (paths: []string, err: Error) {
	it := archive.iterator_create(&book.archive)
	defer archive.iterator_destroy(&it)

	list := make([dynamic]string, allocator)
	defer if err != nil {
		for s in list {
			delete(s, allocator)
		}
		delete(list)
	}

	for fi in archive.iterate(&it) {
		append(&list, strings.clone(fi.path, allocator))
	}
	if _, it_err := archive.iterator_error(&it); it_err != nil {
		return nil, it_err
	}
	return list[:], nil
}
