#!/bin/sh
# Bloco 8, P2: teste da fronteira do projeto, Swift → Rust → Swift. Compila a fronteira
# em release (sem feature de testes, como o app), gera os bindings (em target/, fora do
# Git; nunca editados à mão, ADR 0002) e roda o teste. Tudo offline.
# Uso: ffi/tests/run-project-boundary-tests.sh   (a partir de qualquer pasta)
set -eu
ROOT=$(cd "$(dirname "$0")/../.." && pwd -P)
OUT="$ROOT/target/ffi-project-test"
cd "$ROOT"

cargo build --offline --release -q -p orka-ffi
rm -rf "$OUT/generated"
mkdir -p "$OUT"
cargo run --offline -q -p uniffi-bindgen -- generate \
    --library target/release/liborka_ffi.a --language swift --out-dir "$OUT/generated"

swiftc -O -swift-version 6 -target arm64-apple-macosx15.0 \
    -Xcc -fmodule-map-file="$OUT/generated/orka_ffiFFI.modulemap" -I "$OUT/generated" \
    "$OUT/generated/orka_ffi.swift" ffi/tests/swift-project/main.swift \
    -L target/release -lorka_ffi -o "$OUT/project-boundary-tests"

"$OUT/project-boundary-tests"
