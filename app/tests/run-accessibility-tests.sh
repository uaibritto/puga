#!/bin/sh
# E7 (bloco 3, R6): bateria de acessibilidade, sucessora da validação da PoC-1 (AX, NAV,
# SEL, LL), pela API de acessibilidade real (AXUIElement), numa janela de verdade.
# Precisa da permissão de acessibilidade para o processo que roda o teste. Tudo offline.
# Uso: app/tests/run-accessibility-tests.sh
set -eu
ROOT=$(cd "$(dirname "$0")/../.." && pwd -P)
OUT="$ROOT/target/accessibility-test"
GEN="$OUT/generated"
cd "$ROOT"
cargo build --offline --release -q -p orka-ffi
rm -rf "$GEN"; mkdir -p "$GEN"
cargo run --offline -q -p uniffi-bindgen -- generate \
    --library target/release/liborka_ffi.a --language swift --out-dir "$GEN"
swiftc -O -wmo -swift-version 6 -target arm64-apple-macosx15.0 \
    -Xcc -fmodule-map-file="$GEN/orka_ffiFFI.modulemap" -I "$GEN" \
    "$GEN/orka_ffi.swift" $(ls app/Sources/*.swift | grep -v '/main.swift$') app/tests/accessibility/main.swift \
    -Xlinker -dead_strip -L target/release -lorka_ffi -o "$OUT/accessibility-tests"
"$OUT/accessibility-tests"
