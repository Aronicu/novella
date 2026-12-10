# epub

A pure Odin EPUB 2 & EPUB 3 parser built exclusively on Odin's standard library (`core:archive/zip`, `core:encoding/xml`, `core:encoding/entity`).

## Features

- **Zero external dependencies**: Uses only Odin stdlib packages.
- **EPUB 2 & EPUB 3**: Parses OCF containers, OPF package metadata, manifests, reading spines, EPUB 3 Navigation Documents (`nav.xhtml`), EPUB 2 NCX (`toc.ncx`), and OPF `<guide>` landmarks.
- **Lenient with diagnostics**: Handles real-world quirks (hybrid Nav/NCX fallback, percent-encoded/relative paths, UTF-8 BOMs, HTML named entities) while collecting non-fatal `Warning` entries on `Book.warnings`.
- **Rich metadata**: Typed Dublin Core fields, EPUB 3 `refines="#id"` refinements (creator roles, `file-as`, `title-type`, `display-seq`, `belongs-to-collection` / `group-position`, `rendition:*`, `dcterms:modified`), Calibre series fallback, plus raw `<meta>` entries.
- **Lazy resource reading**: Keeps the archive open and reads chapters, images, and stylesheets on demand as `[]u8`, via `io.Writer`, or via streaming `io.Reader`.
- **Encryption awareness**: Parses `META-INF/encryption.xml` and distinguishes IDPF/Adobe font obfuscation from DRM encryption.
- **Explicit allocator & `#shared_nil` errors**: All allocations use the caller-supplied `allocator` (default `context.allocator`) and errors use `Error :: union #shared_nil`.

## Installation / Importing

Add this repository to your project (e.g. as a submodule or subdirectory) and import the root package:

```odin
import "path/to/epub"
```

Or pass `-collection:lib=path/to/libs` to `odin` and import `import "lib:epub"`.

## Quick Start

```odin
package main

import "core:fmt"
import "core:os"
import epub "."

main :: proc() {
	book, err := epub.open("book.epub")
	if err != nil {
		fmt.eprintfln("Failed to open EPUB: %v", err)
		os.exit(1)
	}
	defer epub.close(&book)

	fmt.printfln("Title: %s", epub.title(&book))
	fmt.printfln("Version: %v (%s)", book.version, book.version_string)
	fmt.printfln("Spine items: %d", len(book.spine))
	fmt.printfln("TOC entries: %d", len(book.toc))

	for w in book.warnings {
		fmt.printfln("Warning [%v]: %s", w.code, w.message)
	}

	if len(book.spine) > 0 {
		chapter_bytes, read_err := epub.read_spine_item(&book, 0)
		if read_err == nil {
			defer delete(chapter_bytes)
			fmt.printfln("First spine item size: %d bytes", len(chapter_bytes))
		}
	}

	if cover_bytes, media_type, cover_err := epub.read_cover(&book); cover_err == nil {
		defer delete(cover_bytes)
		fmt.printfln("Cover: %s (%d bytes)", media_type, len(cover_bytes))
	}
}
```

## API Overview

### Opening and Closing

`epub.open` is a procedure group supporting paths, byte slices, and seekable streams:

- `open(path: string, allocator := context.allocator) -> (Book, Error)` (`open_from_path`)
- `open(data: []u8, allocator := context.allocator) -> (Book, Error)` (`open_from_bytes`) — `data` must stay valid until `close(&book)`.
- `open(stream: io.Stream, allocator := context.allocator) -> (Book, Error)` (`open_from_stream`) — caller retains ownership of `stream` and must keep it open until `close(&book)`.
- `close(book: ^Book)` — closes the underlying archive and frees all memory allocated for `book`.

### Metadata, Manifest, Spine, and Navigation

- `title(book: ^Book) -> string` — returns the primary title (preferring `title-type="main"`).
- `unique_identifier(book: ^Book) -> string` — returns the identifier matching `<package unique-identifier="...">` or the first identifier.
- `find_manifest_by_id(book: ^Book, id: string) -> (^Manifest_Item, bool)`
- `find_manifest_by_path(book: ^Book, path: string) -> (^Manifest_Item, bool)`
- `cover_item(book: ^Book) -> (^Manifest_Item, bool)`
- `spine_manifest_item(book: ^Book, spine_index: int) -> (^Manifest_Item, bool)`
- `has_property(properties: []string, target: string) -> bool`

Key fields on `Book`:

- `book.version` (`Unknown`, `EPUB_2`, `EPUB_3`), `book.version_string`
- `book.metadata` (`titles`, `creators`, `contributors`, `languages`, `identifiers`, `publishers`, `descriptions`, `subjects`, `dates`, `rights`, `sources`, `modified`, `collections`, `rendition`, `cover_id`, `meta`)
- `book.manifest` (`[]Manifest_Item`)
- `book.spine` (`[]Spine_Item`), `book.page_progression_direction` (`Default`, `LTR`, `RTL`)
- `book.nav_source` (`None`, `EPUB3_Nav`, `EPUB2_NCX`), `book.toc` (`[]Toc_Entry`), `book.landmarks` (`[]Landmark`), `book.page_list` (`[]Page_Entry`)
- `book.warnings` (`[]Warning`)

### Reading Resources

- `read_resource(book: ^Book, archive_path: string, allocator := context.allocator) -> ([]u8, Error)` — caller owns the returned slice (`delete(data, allocator)`).
- `read_resource_to_writer(book: ^Book, archive_path: string, w: io.Writer) -> Error`
- `open_resource(book: ^Book, archive_path: string) -> (io.Reader, Error)` & `close_resource(r: io.Reader)`
- `read_manifest_item(book: ^Book, item: ^Manifest_Item, allocator := context.allocator) -> ([]u8, Error)`
- `read_spine_item(book: ^Book, spine_index: int, allocator := context.allocator) -> ([]u8, Error)`
- `read_cover(book: ^Book, allocator := context.allocator) -> (data: []u8, media_type: string, err: Error)`
- `list_archive_paths(book: ^Book, allocator := context.allocator) -> ([]string, Error)` — caller frees each string and the returned slice.

### Encryption & Path Helpers

- `is_encrypted(book: ^Book, archive_path: string) -> (Encryption_Kind, bool)`
- `has_drm(book: ^Book) -> bool` — `true` if any resource uses non-font-obfuscation encryption.
- `resolve_href(base_archive_path: string, raw_href: string, allocator := context.allocator) -> (archive_path: string, fragment: string)`
- `normalize_archive_path(path: string, allocator := context.allocator) -> string`
- `percent_decode(s: string, allocator := context.allocator) -> string`
- `split_href(raw_href: string) -> (path_part: string, fragment: string)`

### Errors

`epub.Error` is a `union #shared_nil` combining:

- `Epub_Error` (`Not_A_Zip`, `Missing_Container`, `Invalid_Container`, `Missing_Rootfile`, `Missing_Package_Document`, `Invalid_Package_Document`, `Resource_Not_Found`, `Spine_Index_Out_Of_Range`, `Cover_Not_Found`, `Encrypted_Resource`)
- `xml.Error`
- `archive.Error`
- `io.Error`
- `runtime.Allocator_Error`

## Example CLI

An inspector and resource extractor CLI is provided in `example/cli`:

```cmd
odin run example/cli -- inspect book.epub -all
odin run example/cli -- scan test_epubs
odin run example/cli -- read book.epub -spine:0
odin run example/cli -- extract book.epub OEBPS/Styles/style.css style.css
odin run example/cli -- extract-cover book.epub cover.jpg
```

## Tests

Run the unit and leak-tracking test suite with:

```powershell
odin test . -vet
```
