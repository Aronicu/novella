package epub_simple

import "core:fmt"
import "core:os"
import "core:strings"
import epub "../.."

main :: proc() {
	if len(os.args) < 2 {
		fmt.eprintfln("Usage: %s <file.epub>", os.args[0])
		os.exit(1)
	}

	book, err := epub.open(os.args[1])
	if err != nil {
		fmt.eprintfln("Failed to open '%s': %v", os.args[1], err)
		os.exit(1)
	}
	defer epub.close(&book)

	book_title := epub.title(&book)
	if len(book_title) == 0 {
		book_title = "<none>"
	}
	fmt.printfln("Title: %s", book_title)

	author := "<none>"
	if len(book.metadata.creators) > 0 {
		names := make([dynamic]string, context.temp_allocator)
		for c in book.metadata.creators {
			if len(c.name) > 0 {
				append(&names, c.name)
			}
		}
		if len(names) > 0 {
			author = strings.join(names[:], ", ", context.temp_allocator)
		}
	}
	fmt.printfln("Author: %s", author)

	publisher := "<none>"
	if len(book.metadata.publishers) > 0 {
		publisher = strings.join(book.metadata.publishers, ", ", context.temp_allocator)
	}
	fmt.printfln("Publisher: %s", publisher)

	fmt.println("Table of Contents:")
	if len(book.toc) == 0 {
		fmt.println("  <none>")
	} else {
		print_toc(book.toc, 1)
	}
}

print_toc :: proc(entries: []epub.Toc_Entry, depth: int) {
	for e in entries {
		for _ in 0..<depth {
			fmt.print("  ")
		}
		fmt.printfln("- %s", e.label)
		if len(e.children) > 0 {
			print_toc(e.children, depth + 1)
		}
	}
}
