#!/bin/sh
# Bloco 8, P4: adaptadores de observação e conferência periódica da raiz, com o laço principal real, sem
# janela. Cria arquivos numa pasta temporária e uma imagem de disco que é ejetada e remontada
# (hdiutil, sem sudo). Tudo offline.
# Uso: app/tests/run-project-observation-tests.sh
set -eu
ROOT=$(cd "$(dirname "$0")/../.." && pwd -P)
OUT="$ROOT/target/project-observation-test"
GEN="$OUT/generated"
cd "$ROOT"
cargo build --offline --release -q -p orka-ffi
rm -rf "$GEN"; mkdir -p "$GEN"
cargo run --offline -q -p uniffi-bindgen -- generate \
    --library target/release/liborka_ffi.a --language swift --out-dir "$GEN"
swiftc -O -wmo -swift-version 6 -target arm64-apple-macosx15.0 \
    -Xcc -fmodule-map-file="$GEN/orka_ffiFFI.modulemap" -I "$GEN" \
    "$GEN/orka_ffi.swift" $(ls app/Sources/*.swift | grep -v '/main.swift$') app/tests/project-observation/main.swift \
    -Xlinker -dead_strip -L target/release -lorka_ffi -o "$OUT/project-observation-tests"
"$OUT/project-observation-tests"
