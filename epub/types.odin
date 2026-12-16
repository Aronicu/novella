package epub

import "base:runtime"
import "core:archive"
import _ "core:archive/zip"
import "core:encoding/xml"
import "core:io"
import "core:mem"

Epub_Error :: enum {
	None = 0,
	Not_A_Zip,
	Missing_Container,
	Invalid_Container,
	Missing_Rootfile,
	Missing_Package_Document,
	Invalid_Package_Document,
	Resource_Not_Found,
	Spine_Index_Out_Of_Range,
	Cover_Not_Found,
	Encrypted_Resource,
}

Error :: union #shared_nil {
	Epub_Error,
	xml.Error,
	archive.Error,
	io.Error,
	runtime.Allocator_Error,
}

Warning_Code :: enum {
	Missing_Mimetype,
	Invalid_Mimetype,
	Compressed_Mimetype,
	Mimetype_Not_First,
	Missing_Title,
	Missing_Identifier,
	Missing_Language,
	Missing_Modified_Timestamp,
	Missing_Unique_Identifier,
	Invalid_Manifest_Item,
	Duplicate_Manifest_Id,
	Missing_Manifest_File,
	Invalid_Spine_Reference,
	Missing_Navigation,
	Navigation_Parse_Error,
	Invalid_Guide_Reference,
	Encryption_Parse_Error,
	Unknown_Encryption,
}

Warning :: struct {
	code:    Warning_Code,
	message: string,
}

Version :: enum {
	Unknown,
	EPUB_2,
	EPUB_3,
}

Page_Progression_Direction :: enum {
	Default,
	LTR,
	RTL,
}

Title_Type :: enum {
	Unknown,
	Main,
	Subtitle,
	Short,
	Collection,
	Edition,
	Expanded,
}

Title :: struct {
	value:       string,
	id:          string,
	lang:        string,
	dir:         string,
	file_as:     string,
	type:        Title_Type,
	display_seq: int,
}

Creator :: struct {
	name:        string,
	id:          string,
	role:        string,
	role_scheme: string,
	file_as:     string,
	lang:        string,
	display_seq: int,
}

Identifier :: struct {
	value:     string,
	id:        string,
	scheme:    string,
	is_unique: bool,
}

Collection :: struct {
	name:     string,
	id:       string,
	type:     string,
	position: string,
}

Meta_Entry :: struct {
	name:     string,
	property: string,
	content:  string,
	id:       string,
	refines:  string,
	scheme:   string,
	lang:     string,
}

Rendition_Metadata :: struct {
	layout:      string,
	orientation: string,
	spread:      string,
	flow:        string,
}

Metadata :: struct {
	titles:       []Title,
	creators:     []Creator,
	contributors: []Creator,
	languages:    []string,
	identifiers:  []Identifier,
	publishers:   []string,
	descriptions: []string,
	subjects:     []string,
	dates:        []string,
	rights:       []string,
	sources:      []string,
	modified:     string,
	collections:  []Collection,
	rendition:    Rendition_Metadata,
	cover_id:     string,
	meta:         []Meta_Entry,
}

Manifest_Item :: struct {
	id:            string,
	href:          string,
	path:          string,
	media_type:    string,
	properties:    []string,
	fallback:      string,
	media_overlay: string,
}

Spine_Item :: struct {
	idref:          string,
	id:             string,
	linear:         bool,
	properties:     []string,
	manifest_index: int,
}

Toc_Entry :: struct {
	label:      string,
	href:       string,
	path:       string,
	fragment:   string,
	id:         string,
	play_order: int,
	children:   []Toc_Entry,
}

Landmark :: struct {
	type:     string,
	title:    string,
	href:     string,
	path:     string,
	fragment: string,
}

Page_Entry :: struct {
	label:    string,
	href:     string,
	path:     string,
	fragment: string,
}

Encryption_Kind :: enum {
	Unknown,
	Font_Obfuscation_IDPF,
	Font_Obfuscation_Adobe,
	Encrypted,
}

Encrypted_Resource :: struct {
	path:      string,
	algorithm: string,
	kind:      Encryption_Kind,
}

Navigation_Source :: enum {
	None,
	EPUB3_Nav,
	EPUB2_NCX,
}

Book :: struct {
	archive:                    archive.Archive,
	arena:                      ^mem.Dynamic_Arena,
	allocator:                  mem.Allocator,

	version:                    Version,
	version_string:             string,
	unique_identifier_id:       string,
	package_path:               string,
	package_dir:                string,

	metadata:                   Metadata,
	manifest:                   []Manifest_Item,
	manifest_by_id:             map[string]int,
	manifest_by_path:           map[string]int,

	spine:                      []Spine_Item,
	page_progression_direction: Page_Progression_Direction,
	toc_id:                     string,

	nav_source:                 Navigation_Source,
	toc:                        []Toc_Entry,
	landmarks:                  []Landmark,
	page_list:                  []Page_Entry,

	encrypted_resources:        []Encrypted_Resource,
	encrypted_by_path:          map[string]int,

	cover_manifest_index:       int,
	cover_archive_path:         string,
	cover_media_type:           string,
	warnings:                   []Warning,
}
