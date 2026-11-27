#!/bin/sh
# Bloco 8, RB3: digitação durante enxurrada de 50 mil arquivos com o explorador na tela,
# alternada com digitação sem projeto (abre janelas por cerca de 1 minuto). Tudo offline.
# Uso: app/tests/run-project-storm-tests.sh   (ORKA_STORM=n muda o tamanho da enxurrada)
set -eu
ROOT=$(cd "$(dirname "$0")/../.." && pwd -P)
OUT="$ROOT/target/project-storm"
GEN="$OUT/generated"
cd "$ROOT"
cargo build --offline --release -q -p orka-ffi
rm -rf "$GEN"; mkdir -p "$GEN"
cargo run --offline -q -p uniffi-bindgen -- generate \
    --library target/release/liborka_ffi.a --language swift --out-dir "$GEN"
swiftc -O -wmo -swift-version 6 -target arm64-apple-macosx15.0 \
    -Xcc -fmodule-map-file="$GEN/orka_ffiFFI.modulemap" -I "$GEN" \
    "$GEN/orka_ffi.swift" $(ls app/Sources/*.swift | grep -v '/main.swift$') app/tests/project-storm/main.swift \
    -Xlinker -dead_strip -L target/release -lorka_ffi -o "$OUT/project-storms"
"$OUT/project-storms"
