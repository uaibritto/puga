#!/bin/sh
# Bloco 8, parte 2, E3: índice de caminhos (ADR 0007): estados, reconciliação, vagas
# (vez garantida e montagem travada) e medições com 10 mil e 100 mil arquivos. Offline.
# Uso: app/tests/run-project-index-tests.sh
set -eu
ROOT=$(cd "$(dirname "$0")/../.." && pwd -P)
OUT="$ROOT/target/project-index-test"
GEN="$OUT/generated"
cd "$ROOT"
cargo build --offline --release -q -p orka-ffi
rm -rf "$GEN"; mkdir -p "$GEN"
cargo run --offline -q -p uniffi-bindgen -- generate \
    --library target/release/liborka_ffi.a --language swift --out-dir "$GEN"
swiftc -O -wmo -swift-version 6 -target arm64-apple-macosx15.0 \
    -Xcc -fmodule-map-file="$GEN/orka_ffiFFI.modulemap" -I "$GEN" \
    "$GEN/orka_ffi.swift" $(ls app/Sources/*.swift | grep -v '/main.swift$') app/tests/project-index/main.swift \
    -Xlinker -dead_strip -L target/release -lorka_ffi -o "$OUT/project-index-tests"
"$OUT/project-index-tests"
