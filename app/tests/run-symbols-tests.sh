#!/bin/sh
# Bloco 7: símbolos do documento na janela real (menu montado e capturado, sem abrir na tela).
# numa janela de verdade (abre uma janela por alguns segundos). Tudo offline.
# Uso: app/tests/run-symbols-tests.sh
set -eu
ROOT=$(cd "$(dirname "$0")/../.." && pwd -P)
OUT="$ROOT/target/symbols-test"
GEN="$OUT/generated"
cd "$ROOT"
cargo build --offline --release -q -p orka-ffi
rm -rf "$GEN"; mkdir -p "$GEN"
cargo run --offline -q -p uniffi-bindgen -- generate \
    --library target/release/liborka_ffi.a --language swift --out-dir "$GEN"
swiftc -O -wmo -swift-version 6 -target arm64-apple-macosx15.0 \
    -Xcc -fmodule-map-file="$GEN/orka_ffiFFI.modulemap" -I "$GEN" \
    "$GEN/orka_ffi.swift" $(ls app/Sources/*.swift | grep -v '/main.swift$') app/tests/symbols/main.swift \
    -Xlinker -dead_strip -L target/release -lorka_ffi -o "$OUT/symbols-tests"
"$OUT/symbols-tests"
