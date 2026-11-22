#!/bin/sh
# E3 (bloco 3): testes da edição na janela real (DocumentWindowController e TextViewport),
# numa janela de verdade (abre uma janela por alguns segundos). Tudo offline.
# Uso: app/tests/run-editing-tests.sh
set -eu
ROOT=$(cd "$(dirname "$0")/../.." && pwd -P)
OUT="$ROOT/target/editing-test"
GEN="$OUT/generated"
cd "$ROOT"
cargo build --offline --release -q -p orka-ffi
rm -rf "$GEN"; mkdir -p "$GEN"
cargo run --offline -q -p uniffi-bindgen -- generate \
    --library target/release/liborka_ffi.a --language swift --out-dir "$GEN"
swiftc -O -wmo -swift-version 6 -target arm64-apple-macosx15.0 \
    -Xcc -fmodule-map-file="$GEN/orka_ffiFFI.modulemap" -I "$GEN" \
    "$GEN/orka_ffi.swift" $(ls app/Sources/*.swift | grep -v '/main.swift$') app/tests/editing/main.swift \
    -Xlinker -dead_strip -L target/release -lorka_ffi -o "$OUT/editing-tests"
"$OUT/editing-tests"
