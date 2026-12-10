package epub_cli

import "core:flags"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import epub "../.."

main :: proc() {
	args := os.args[1:]
	if len(args) == 0 {
		print_usage()
		os.exit(1)
	}

	cmd := args[0]
	switch cmd {
	case "inspect":
		cmd_inspect("epub-cli inspect", args[1:])
	case "read":
		cmd_read(args[1:])
	case "extract":
		cmd_extract(args[1:])
	case "extract-cover":
		cmd_extract_cover(args[1:])
	case "scan":
		cmd_scan(args[1:])
	case "-h", "-help", "help":
		print_usage()
	case:
		// Convenience: allow passing an .epub path directly as shorthand for `inspect`.
		if strings.has_suffix(strings.to_lower(cmd, context.temp_allocator), ".epub") {
			cmd_inspect("epub-cli", args)
		} else {
			fmt.eprintfln("Unknown command: %s\n", cmd)
			print_usage()
			os.exit(1)
		}
	}
}

print_usage :: proc() {
	fmt.println("epub-cli - Inspect and extract resources from EPUB 2 & EPUB 3 files")
	fmt.println()
	fmt.println("Usage:")
	fmt.println("  epub-cli inspect <file.epub> [-meta] [-toc] [-spine] [-manifest] [-landmarks] [-pages] [-warnings] [-raw-meta] [-all]")
	fmt.println("  epub-cli read <file.epub> (<archive-path> | -spine:<index>)")
	fmt.println("  epub-cli extract <file.epub> <archive-path> <output-file>")
	fmt.println("  epub-cli extract-cover <file.epub> <output-file>")
	fmt.println("  epub-cli scan <file-or-dir> [more...]")
	fmt.println()
	fmt.println("Run `epub-cli <command> -help` for command-specific flags.")
}

parse_subcommand :: proc(program: string, args: []string, model: ^$T) {
	sub_args := make([]string, len(args) + 1, context.temp_allocator)
	sub_args[0] = program
	copy(sub_args[1:], args)
	flags.parse_or_exit(model, sub_args, .Odin)
}

cmd_inspect :: proc(program: string, args: []string) {
	Inspect_Options :: struct {
		file:      string `args:"pos=0,required" usage:"Path to the .epub file."`,
		meta:      bool   `usage:"Show metadata summary."`,
		toc:       bool   `usage:"Show table of contents."`,
		spine:     bool   `usage:"Show spine items."`,
		manifest:  bool   `usage:"Show manifest items."`,
		landmarks: bool   `usage:"Show landmarks."`,
		pages:     bool   `usage:"Show page list."`,
		warnings:  bool   `usage:"Show parser warnings."`,
		raw_meta:  bool   `usage:"Show raw <meta> entries."`,
		all:       bool   `usage:"Show all sections."`,
	}

	opts: Inspect_Options
	parse_subcommand(program, args, &opts)

	if opts.all {
		opts.meta      = true
		opts.toc       = true
		opts.spine     = true
		opts.manifest  = true
		opts.landmarks = true
		opts.pages     = true
		opts.warnings  = true
		opts.raw_meta  = true
	} else if !(opts.meta || opts.toc || opts.spine || opts.manifest || opts.landmarks || opts.pages || opts.warnings || opts.raw_meta) {
		opts.meta      = true
		opts.toc       = true
		opts.spine     = true
		opts.landmarks = true
		opts.warnings  = true
	}

	book, err := epub.open(opts.file)
	if err != nil {
		fmt.eprintfln("Failed to open '%s': %v", opts.file, err)
		os.exit(1)
	}
	defer epub.close(&book)

	if opts.meta {
		print_metadata(&book, opts.file)
	}
	if opts.warnings {
		print_warnings(&book)
	}
	if opts.landmarks && len(book.landmarks) > 0 {
		fmt.printfln("\n=== Landmarks (%d) ===", len(book.landmarks))
		for lm in book.landmarks {
			if len(lm.fragment) > 0 {
				fmt.printfln("  [%-16s] %-24s -> %s#%s", lm.type, lm.title, lm.path, lm.fragment)
			} else {
				fmt.printfln("  [%-16s] %-24s -> %s", lm.type, lm.title, lm.path)
			}
		}
	}
	if opts.toc {
		fmt.printfln("\n=== Table of Contents (source: %v, top-level: %d) ===", book.nav_source, len(book.toc))
		print_toc(book.toc, 1)
	}
	if opts.pages && len(book.page_list) > 0 {
		fmt.printfln("\n=== Page List (%d) ===", len(book.page_list))
		limit := min(len(book.page_list), 25)
		for i := 0; i < limit; i += 1 {
			p := book.page_list[i]
			if len(p.fragment) > 0 {
				fmt.printfln("  p.%-6s -> %s#%s", p.label, p.path, p.fragment)
			} else {
				fmt.printfln("  p.%-6s -> %s", p.label, p.path)
			}
		}
		if len(book.page_list) > limit {
			fmt.printfln("  ... (%d more pages)", len(book.page_list) - limit)
		}
	}
	if opts.spine {
		fmt.printfln("\n=== Spine (%d items, direction: %v) ===", len(book.spine), book.page_progression_direction)
		for s, i in book.spine {
			linear_tag := "" if s.linear else " [non-linear]"
			if item, ok := epub.spine_manifest_item(&book, i); ok {
				fmt.printfln("  %3d. %-24s -> %s (%s)%s", i, s.idref, item.path, item.media_type, linear_tag)
			} else {
				fmt.printfln("  %3d. %-24s -> <MISSING MANIFEST ITEM>%s", i, s.idref, linear_tag)
			}
		}
	}
	if opts.manifest {
		fmt.printfln("\n=== Manifest (%d items) ===", len(book.manifest))
		for item in book.manifest {
			if len(item.properties) > 0 {
				props := strings.join(item.properties, " ", context.temp_allocator)
				fmt.printfln("  %-24s | %-30s | %s [%s]", item.id, item.media_type, item.path, props)
			} else {
				fmt.printfln("  %-24s | %-30s | %s", item.id, item.media_type, item.path)
			}
		}
	}
	if opts.raw_meta {
		fmt.printfln("\n=== Raw <meta> Entries (%d) ===", len(book.metadata.meta))
		for entry in book.metadata.meta {
			key := entry.property if len(entry.property) > 0 else entry.name
			if len(entry.refines) > 0 {
				fmt.printfln("  %-32s (refines %s) = %s", key, entry.refines, entry.content)
			} else {
				fmt.printfln("  %-32s = %s", key, entry.content)
			}
		}
	}
}

print_metadata :: proc(book: ^epub.Book, file_path: string) {
	m := &book.metadata
	fmt.printfln("=== EPUB Summary: %s ===", file_path)
	fmt.printfln("  Version:    %v (raw: %q)", book.version, book.version_string)
	fmt.printfln("  Package:    %s", book.package_path)
	fmt.printfln("  Title:      %s", epub.title(book))
	if len(m.titles) > 1 {
		for t, i in m.titles {
			fmt.printfln("    title[%d]: %s (type=%v, file-as=%q)", i, t.value, t.type, t.file_as)
		}
	}
	if len(m.creators) > 0 {
		fmt.println("  Creators:")
		for c in m.creators {
			if len(c.role) > 0 {
				fmt.printfln("    - %s (role: %s)", c.name, c.role)
			} else {
				fmt.printfln("    - %s", c.name)
			}
		}
	}
	if len(m.collections) > 0 {
		fmt.println("  Collections:")
		for col in m.collections {
			fmt.printfln("    - %s (type=%q, position=%q)", col.name, col.type, col.position)
		}
	}
	if len(m.languages) > 0 {
		fmt.printfln("  Languages:  %s", strings.join(m.languages, ", ", context.temp_allocator))
	}
	if uid := epub.unique_identifier(book); len(uid) > 0 {
		fmt.printfln("  Identifier: %s", uid)
	}
	if len(m.publishers) > 0 {
		fmt.printfln("  Publishers: %s", strings.join(m.publishers, ", ", context.temp_allocator))
	}
	if len(m.modified) > 0 {
		fmt.printfln("  Modified:   %s", m.modified)
	}
	if len(m.subjects) > 0 {
		limit := min(len(m.subjects), 6)
		joined := strings.join(m.subjects[:limit], ", ", context.temp_allocator)
		if len(m.subjects) > limit {
			fmt.printfln("  Subjects:   %s (+%d more)", joined, len(m.subjects) - limit)
		} else {
			fmt.printfln("  Subjects:   %s", joined)
		}
	}
	if cover, ok := epub.cover_item(book); ok {
		fmt.printfln("  Cover:      %s (%s, id=%s)", cover.path, cover.media_type, cover.id)
	} else {
		fmt.println("  Cover:      <none>")
	}
	fmt.printfln("  Counts:     manifest=%d, spine=%d, toc=%d, landmarks=%d, pages=%d, encrypted=%d (drm=%v)",
		len(book.manifest), len(book.spine), count_toc_entries(book.toc), len(book.landmarks), len(book.page_list),
		len(book.encrypted_resources), epub.has_drm(book))
}

print_warnings :: proc(book: ^epub.Book) {
	if len(book.warnings) == 0 {
		fmt.println("\n=== Warnings (0) ===")
		fmt.println("  None")
		return
	}
	fmt.printfln("\n=== Warnings (%d) ===", len(book.warnings))
	for w in book.warnings {
		fmt.printfln("  [%v] %s", w.code, w.message)
	}
}

print_toc :: proc(entries: []epub.Toc_Entry, depth: int) {
	for e in entries {
		for _ in 0..<depth {
			fmt.print("  ")
		}
		if len(e.fragment) > 0 {
			fmt.printfln("- %s -> %s#%s", e.label, e.path, e.fragment)
		} else if len(e.path) > 0 {
			fmt.printfln("- %s -> %s", e.label, e.path)
		} else {
			fmt.printfln("- %s", e.label)
		}
		if len(e.children) > 0 {
			print_toc(e.children, depth + 1)
		}
	}
}

count_toc_entries :: proc(entries: []epub.Toc_Entry) -> int {
	total := len(entries)
	for e in entries {
		total += count_toc_entries(e.children)
	}
	return total
}

cmd_read :: proc(args: []string) {
	Read_Options :: struct {
		file:         string `args:"pos=0,required" usage:"Path to the .epub file."`,
		archive_path: string `args:"pos=1" usage:"Resource path inside the EPUB archive."`,
		spine:        int    `usage:"Read spine item by 0-based index."`,
	}

	read_flag_checker :: proc(model: rawptr, name: string, value: any, args_tag: string) -> string {
		if name == "spine" {
			if value.(int) < 0 {
				return "Spine index must be >= 0."
			}
		}
		return ""
	}

	opts := Read_Options{spine = -1}
	flags.register_flag_checker(read_flag_checker)
	defer flags.register_flag_checker(nil)
	parse_subcommand("epub-cli read", args, &opts)

	if opts.spine >= 0 && len(opts.archive_path) > 0 {
		fmt.eprintln("Error: specify either <archive-path> or -spine:<index>, not both")
		os.exit(1)
	}
	if opts.spine < 0 && len(opts.archive_path) == 0 {
		fmt.eprintln("Error: specify <archive-path> or -spine:<index>")
		os.exit(1)
	}

	book, err := epub.open(opts.file)
	if err != nil {
		fmt.eprintfln("Failed to open '%s': %v", opts.file, err)
		os.exit(1)
	}
	defer epub.close(&book)

	data: []u8
	read_err: epub.Error
	if opts.spine >= 0 {
		data, read_err = epub.read_spine_item(&book, opts.spine)
	} else {
		data, read_err = epub.read_resource(&book, opts.archive_path)
	}

	if read_err != nil {
		fmt.eprintfln("Failed to read resource: %v", read_err)
		os.exit(1)
	}
	defer delete(data)

	_, _ = os.write(os.stdout, data)
}

cmd_extract :: proc(args: []string) {
	Extract_Options :: struct {
		file:         string `args:"pos=0,required" usage:"Path to the .epub file."`,
		archive_path: string `args:"pos=1,required" usage:"Resource path inside the EPUB archive."`,
		output_file:  string `args:"pos=2,required" usage:"Destination output file path."`,
	}

	opts: Extract_Options
	parse_subcommand("epub-cli extract", args, &opts)

	book, err := epub.open(opts.file)
	if err != nil {
		fmt.eprintfln("Failed to open '%s': %v", opts.file, err)
		os.exit(1)
	}
	defer epub.close(&book)

	data, read_err := epub.read_resource(&book, opts.archive_path)
	if read_err != nil {
		fmt.eprintfln("Failed to read '%s': %v", opts.archive_path, read_err)
		os.exit(1)
	}
	defer delete(data)

	if write_err := os.write_entire_file(opts.output_file, data); write_err != nil {
		fmt.eprintfln("Failed to write '%s': %v", opts.output_file, write_err)
		os.exit(1)
	}
	fmt.printfln("Extracted %d bytes from '%s' -> '%s'", len(data), opts.archive_path, opts.output_file)
}

cmd_extract_cover :: proc(args: []string) {
	Extract_Cover_Options :: struct {
		file:        string `args:"pos=0,required" usage:"Path to the .epub file."`,
		output_file: string `args:"pos=1,required" usage:"Destination output file path."`,
	}

	opts: Extract_Cover_Options
	parse_subcommand("epub-cli extract-cover", args, &opts)

	book, err := epub.open(opts.file)
	if err != nil {
		fmt.eprintfln("Failed to open '%s': %v", opts.file, err)
		os.exit(1)
	}
	defer epub.close(&book)

	data, media_type, read_err := epub.read_cover(&book)
	if read_err != nil {
		fmt.eprintfln("Failed to read cover: %v", read_err)
		os.exit(1)
	}
	defer delete(data)

	if write_err := os.write_entire_file(opts.output_file, data); write_err != nil {
		fmt.eprintfln("Failed to write '%s': %v", opts.output_file, write_err)
		os.exit(1)
	}
	fmt.printfln("Extracted cover (%s, %d bytes) -> '%s'", media_type, len(data), opts.output_file)
}

collect_scan_target :: proc(files: ^[dynamic]string, arg: string) {
	if os.is_dir(arg) {
		entries, read_err := os.read_all_directory_by_path(arg, context.temp_allocator)
		if read_err != nil {
			fmt.eprintfln("Failed to read directory '%s': %v", arg, read_err)
			return
		}
		for entry in entries {
			if entry.type == .Regular && strings.has_suffix(strings.to_lower(entry.name, context.temp_allocator), ".epub") {
				full, join_err := filepath.join({arg, entry.name}, context.allocator)
				if join_err == nil {
					append(files, full)
				}
			}
		}
	} else {
		append(files, strings.clone(arg))
	}
}

cmd_scan :: proc(args: []string) {
	Scan_Options :: struct {
		target:   string          `args:"pos=0,required" usage:"EPUB file or directory to scan."`,
		overflow: [dynamic]string `usage:"Additional EPUB files or directories to scan."`,
	}

	opts: Scan_Options
	defer delete(opts.overflow)
	parse_subcommand("epub-cli scan", args, &opts)

	files := make([dynamic]string)
	defer {
		for f in files {
			delete(f)
		}
		delete(files)
	}

	collect_scan_target(&files, opts.target)
	for arg in opts.overflow {
		collect_scan_target(&files, arg)
	}

	if len(files) == 0 {
		fmt.println("No .epub files found.")
		return
	}

	ok_count := 0
	for path in files {
		book, err := epub.open(path)
		if err != nil {
			fmt.printfln("[FAIL] %s -> %v", path, err)
			continue
		}
		ok_count += 1
		cover_status := "yes"
		if _, has_cover := epub.cover_item(&book); !has_cover {
			cover_status = "no"
		}
		fmt.printfln("[OK]   %-6v | spine=%3d | toc=%3d | cover=%-3s | warn=%2d | %s",
			book.version, len(book.spine), count_toc_entries(book.toc), cover_status, len(book.warnings), epub.title(&book))
		epub.close(&book)
	}
	fmt.printfln("\nScanned %d file(s): %d OK, %d failed.", len(files), ok_count, len(files) - ok_count)
}
