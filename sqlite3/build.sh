#!/usr/bin/env sh
set -e

DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
cd "$DIR"

CC=${CC:-cc}
AR=${AR:-ar}
CFLAGS="-O2 -fPIC -DSQLITE_THREADSAFE=1 -DSQLITE_ENABLE_FTS5 -DSQLITE_ENABLE_RTREE -DSQLITE_ENABLE_MATH_FUNCTIONS -DSQLITE_ENABLE_STAT4"

if [ "$(uname -s)" = "Darwin" ]; then
    mkdir -p lib/darwin
    $CC -arch x86_64 -mmacosx-version-min=10.12 -c $CFLAGS src/sqlite3.c -o lib/darwin/sqlite3-x86_64.o
    $AR rcs lib/darwin/libsqlite3-x86_64.a lib/darwin/sqlite3-x86_64.o
    $CC -arch arm64 -mmacosx-version-min=10.12 -c $CFLAGS src/sqlite3.c -o lib/darwin/sqlite3-arm64.o
    $AR rcs lib/darwin/libsqlite3-arm64.a lib/darwin/sqlite3-arm64.o
    lipo -create lib/darwin/libsqlite3-x86_64.a lib/darwin/libsqlite3-arm64.a -output lib/darwin/libsqlite3.a
    rm -f lib/darwin/sqlite3-x86_64.o lib/darwin/sqlite3-arm64.o lib/darwin/libsqlite3-x86_64.a lib/darwin/libsqlite3-arm64.a
else
    mkdir -p lib
    $CC -c $CFLAGS src/sqlite3.c -o lib/sqlite3.o
    $AR rcs lib/libsqlite3.a lib/sqlite3.o
    rm -f lib/sqlite3.o
fi
