#!/usr/bin/env sh
set -e

DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
cd "$DIR"

MODE="${1:-release}"

get_version() {
    ver="$(git describe --tags --exact-match --match 'release*' 2>/dev/null || true)"
    if [ -n "$ver" ]; then
        printf '%s' "$ver"
        return
    fi
    date_part="$(git log -1 --format=%cd --date=format:%Y-%m 2>/dev/null || true)"
    hash_part="$(git rev-parse --short HEAD 2>/dev/null || true)"
    if [ -n "$date_part" ] && [ -n "$hash_part" ]; then
        printf 'dev-%s-%s' "$date_part" "$hash_part"
        return
    fi
    printf 'dev'
}

NOVELLA_VERSION="$(get_version)"

ensure_sqlite3() {
    if [ "$(uname -s)" = "Darwin" ]; then
        if [ ! -f "sqlite3/lib/darwin/libsqlite3.a" ]; then
            sh sqlite3/build.sh
        fi
    elif [ "$(uname -s)" = "Linux" ]; then
        if [ ! -f "sqlite3/lib/libsqlite3.a" ]; then
            sh sqlite3/build.sh
        fi
    fi
}

case "$MODE" in
    release)
        ensure_sqlite3
        mkdir -p build
        odin build src -out:build/novella -o:speed -extra-linker-flags:"-landroid_pthread_stub" -define:NOVELLA_VERSION="$NOVELLA_VERSION"
        ;;
    debug)
        ensure_sqlite3
        mkdir -p build
        odin build src -out:build/novella -debug -o:none -extra-linker-flags:"-landroid_pthread_stub" -define:NOVELLA_VERSION="$NOVELLA_VERSION"
        ;;
    test)
        ensure_sqlite3
        mkdir -p build
        odin test src -out:build/novella_test -define:NOVELLA_VERSION="$NOVELLA_VERSION"
        ;;
    *)
        echo "Usage: $0 [release|debug|test]" >&2
        exit 1
        ;;
esac