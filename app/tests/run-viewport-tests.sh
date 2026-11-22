#!/bin/sh
# E4 (bloco 2): testes e medições da superfície de texto com a TextScrollView real,
# numa janela de verdade (abre uma janela por alguns segundos). Tudo offline.
# Uso: app/tests/run-viewport-tests.sh
set -eu
ROOT=$(cd "$(dirname "$0")/../.." && pwd -P)
OUT="$ROOT/target/viewport-test"
GEN="$OUT/generated"
cd "$ROOT"
cargo build --offline --release -q -p orka-ffi
rm -rf "$GEN"; mkdir -p "$GEN"
cargo run --offline -q -p uniffi-bindgen -- generate \
    --library target/release/liborka_ffi.a --language swift --out-dir "$GEN"
swiftc -O -wmo -swift-version 6 -target arm64-apple-macosx15.0 \
    -Xcc -fmodule-map-file="$GEN/orka_ffiFFI.modulemap" -I "$GEN" \
    "$GEN/orka_ffi.swift" app/Sources/CoreBridge.swift app/Sources/TextViewport.swift \
    app/Sources/DocumentWindowController.swift app/tests/viewport/main.swift \
    -Xlinker -dead_strip -L target/release -lorka_ffi -o "$OUT/viewport-tests"
"$OUT/viewport-tests"
