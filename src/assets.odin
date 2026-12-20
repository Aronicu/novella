package main

import "core:strings"

STATIC_ADMIN_UPLOAD_JS :: #load("../static/admin_upload.js")
STATIC_COVER_FALLBACK_PNG :: #load("../static/cover-fallback.png")
STATIC_ICON_ICO :: #load("../static/icon.ico")
STATIC_ICON_PNG :: #load("../static/icon.png")
STATIC_LOGO_PNG :: #load("../static/logo.png")
STATIC_READER_JS :: #load("../static/reader.js")
STATIC_STYLE_CSS :: #load("../static/style.css")
STATIC_THEME_INIT_JS :: #load("../static/theme-init.js")
STATIC_THEME_JS :: #load("../static/theme.js")

Embedded_Static_Asset :: struct {
	name: string,
	data: []byte,
}

EMBEDDED_STATIC_ASSETS :: [?]Embedded_Static_Asset{
	{"admin_upload.js", STATIC_ADMIN_UPLOAD_JS},
	{"cover-fallback.png", STATIC_COVER_FALLBACK_PNG},
	{"icon.ico", STATIC_ICON_ICO},
	{"icon.png", STATIC_ICON_PNG},
	{"logo.png", STATIC_LOGO_PNG},
	{"reader.js", STATIC_READER_JS},
	{"style.css", STATIC_STYLE_CSS},
	{"theme-init.js", STATIC_THEME_INIT_JS},
	{"theme.js", STATIC_THEME_JS},
}

lookup_embedded_static_asset :: proc(route_suffix: string) -> (name: string, data: []byte, ok: bool) {
	trimmed := strings.trim_left(route_suffix, "/")
	if len(trimmed) == 0 {
		return "", nil, false
	}
	for asset in EMBEDDED_STATIC_ASSETS {
		if asset.name == trimmed {
			return asset.name, asset.data, true
		}
	}
	return "", nil, false
}

extract_cover_route_path :: proc(route_suffix: string) -> (cover_path: string, ok: bool) {
	if strings.has_prefix(route_suffix, "/covers/") {
		return route_suffix[len("/covers"):], true
	}
	return "", false
}
