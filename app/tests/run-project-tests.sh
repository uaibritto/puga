#!/bin/sh
# Bloco 8, P3: camada Swift do projeto (ProjectSession) com o laço principal real, sem
# janela. Cria ~170 mil arquivos vazios numa pasta temporária e uma imagem de disco
# (hdiutil, sem sudo). Tudo offline.
# Uso: app/tests/run-project-tests.sh
set -eu
ROOT=$(cd "$(dirname "$0")/../.." && pwd -P)
OUT="$ROOT/target/project-test"
GEN="$OUT/generated"
cd "$ROOT"
cargo build --offline --release -q -p orka-ffi
rm -rf "$GEN"; mkdir -p "$GEN"
cargo run --offline -q -p uniffi-bindgen -- generate \
    --library target/release/liborka_ffi.a --language swift --out-dir "$GEN"
swiftc -O -wmo -swift-version 6 -target arm64-apple-macosx15.0 \
    -Xcc -fmodule-map-file="$GEN/orka_ffiFFI.modulemap" -I "$GEN" \
    "$GEN/orka_ffi.swift" $(ls app/Sources/*.swift | grep -v '/main.swift$') app/tests/project/main.swift \
    -Xlinker -dead_strip -L target/release -lorka_ffi -o "$OUT/project-tests"
"$OUT/project-tests"
