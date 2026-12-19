#!/usr/bin/env sh
set -e

DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
cd "$DIR"

MODE="${1:-release}"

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
        odin build . -out:build/novella -o:speed -extra-linker-flags:"-landroid_pthread_stub"
        ;;
    debug)
        ensure_sqlite3
        mkdir -p build
        odin build . -out:build/novella -debug -o:none -extra-linker-flags:"-landroid_pthread_stub"
        ;;
    test)
        ensure_sqlite3
        mkdir -p build
        odin test . -out:build/novella_test
        ;;
    *)
        echo "Usage: $0 [release|debug|test]" >&2
        exit 1
        ;;
esac