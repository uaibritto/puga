#!/bin/sh
# Bloco 4, D4: conveniências de edição (Enter com indentação, Tab e ⇧Tab em bloco,
# detecção, ⌘L, linha e coluna), em janelas de verdade. Tudo offline.
# Uso: app/tests/run-conveniences-tests.sh
set -eu
ROOT=$(cd "$(dirname "$0")/../.." && pwd -P)
OUT="$ROOT/target/conveniences-test"
GEN="$OUT/generated"
cd "$ROOT"
cargo build --offline --release -q -p orka-ffi
rm -rf "$GEN"; mkdir -p "$GEN"
cargo run --offline -q -p uniffi-bindgen -- generate \
    --library target/release/liborka_ffi.a --language swift --out-dir "$GEN"
swiftc -O -wmo -swift-version 6 -target arm64-apple-macosx15.0 \
    -Xcc -fmodule-map-file="$GEN/orka_ffiFFI.modulemap" -I "$GEN" \
    "$GEN/orka_ffi.swift" $(ls app/Sources/*.swift | grep -v '/main.swift$') app/tests/conveniences/main.swift \
    -Xlinker -dead_strip -L target/release -lorka_ffi -o "$OUT/conveniences-tests"
"$OUT/conveniences-tests"
