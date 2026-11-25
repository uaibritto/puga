#!/bin/sh
# Bloco 6, S2: destaque de sintaxe na janela real (pixels nas aparências clara e escura,
# R4, transições de modo, temporizador). A biblioteca é compilada com a feature
# `fault-injection`, que só acrescenta o orçamento injetável usado pelos testes das
# transições. Abre janelas por alguns segundos. Tudo offline.
# Uso: app/tests/run-syntax-tests.sh
set -eu
ROOT=$(cd "$(dirname "$0")/../.." && pwd -P)
OUT="$ROOT/target/syntax-test"
GEN="$OUT/generated"
cd "$ROOT"
cargo build --offline --release -q -p orka-ffi --features fault-injection --target-dir "$OUT/cargo"
rm -rf "$GEN"; mkdir -p "$GEN"
cargo run --offline -q -p uniffi-bindgen -- generate \
    --library "$OUT/cargo/release/liborka_ffi.a" --language swift --out-dir "$GEN"
swiftc -O -wmo -swift-version 6 -target arm64-apple-macosx15.0 \
    -Xcc -fmodule-map-file="$GEN/orka_ffiFFI.modulemap" -I "$GEN" \
    "$GEN/orka_ffi.swift" $(ls app/Sources/*.swift | grep -v '/main.swift$') app/tests/syntax/main.swift \
    -Xlinker -dead_strip -L "$OUT/cargo/release" -lorka_ffi -o "$OUT/syntax-tests"
"$OUT/syntax-tests"
