**Definitions**

* **OCF (Open Container Format):** The ZIP packaging specification that defines how files and directories are organized inside an `.epub` archive.
* **OPF (Open Packaging Format):** The `.opf` XML specification governing book metadata, resource manifests, and reading order.
* **Dublin Core (`dc:`):** A standardized set of metadata vocabulary elements (e.g., `dc:title`, `dc:creator`, `dc:language`, `dc:identifier`) used to describe the publication.
* **Manifest:** The `<manifest>` section in the `.opf` listing every file in the archive along with its unique `id`, file path (`href`), and MIME `media-type`.
* **Spine:** The `<spine>` section in the `.opf` that defines the linear reading sequence by referencing manifest `id`s.
* **NCX (Navigation Center eXtended):** The legacy XML table of contents format (`toc.ncx`) carried over from the DAISY digital talking book standard for EPUB 2.

---

**Common (Required in Both)**

* **`mimetype`**: Uncompressed plain-text file at the root containing `application/epub+zip`.
* **`META-INF/container.xml`**: XML file pointing to the root `.opf` package document.
* **Package Document (`.opf`)**: Central XML file containing `<metadata>`, `<manifest>`, and `<spine>`.
* **Content Documents (`.xhtml`)**: Actual chapters, front matter, and back matter.
* **Stylesheets & Media**: CSS files, images, and fonts declared in the `.opf` manifest.

**EPUB 2**

* **Navigation Control File (`toc.ncx`)**: Required XML file defining the hierarchical Table of Contents (referenced via `<spine toc="...">`).
* **`<guide>` Element**: Optional section inside the `.opf` for structural landmarks (cover, title page, TOC).
* **Content & Styling Specs**: XHTML 1.1 and CSS 2.1.

**EPUB 3**

* **Navigation Document (`nav.xhtml`)**: Required XHTML5 file containing `<nav epub:type="toc">` and declared with `properties="nav"` in the `.opf` manifest (`toc.ncx` becomes optional).
* **Modified Timestamp**: Required `<meta property="dcterms:modified">` tag inside `<metadata>` in the `.opf` (`version="3.0"`).
* **Content & Styling Specs**: HTML5 serialized as XHTML5, CSS3, SVG, WebP, WOFF/WOFF2 fonts, and native audio/video (`<audio>`, `<video>`).