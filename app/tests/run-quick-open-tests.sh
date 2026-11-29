#!/bin/sh
# Bloco 8, parte 2, E4: abertura rápida (ADR 0007, Q8, Q9, Q11): painel, consulta, estados,
# teclado, VoiceOver e tempos com 100 mil arquivos, em janelas de verdade. Offline.
# Uso: app/tests/run-quick-open-tests.sh
set -eu
ROOT=$(cd "$(dirname "$0")/../.." && pwd -P)
OUT="$ROOT/target/quick-open-test"
GEN="$OUT/generated"
cd "$ROOT"
cargo build --offline --release -q -p orka-ffi
rm -rf "$GEN"; mkdir -p "$GEN"
cargo run --offline -q -p uniffi-bindgen -- generate \
    --library target/release/liborka_ffi.a --language swift --out-dir "$GEN"
swiftc -O -wmo -swift-version 6 -target arm64-apple-macosx15.0 \
    -Xcc -fmodule-map-file="$GEN/orka_ffiFFI.modulemap" -I "$GEN" \
    "$GEN/orka_ffi.swift" $(ls app/Sources/*.swift | grep -v '/main.swift$') app/tests/quick-open/main.swift \
    -Xlinker -dead_strip -L target/release -lorka_ffi -o "$OUT/quick-open-tests"
"$OUT/quick-open-tests"
