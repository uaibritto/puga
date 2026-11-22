#!/bin/sh
# B5.13 — compila a fronteira com a feature de testes, gera os bindings Swift, compila
# e roda o teste Swift → Rust → Swift. Tudo offline; os bindings gerados ficam em
# target/ (fora do Git), nunca editados à mão (ADR 0002).
# Uso: ffi/tests/run-boundary-tests.sh   (a partir de qualquer pasta)
set -eu
ROOT=$(cd "$(dirname "$0")/../.." && pwd -P)
OUT="$ROOT/target/ffi-test"
cd "$ROOT"

cargo build --offline --release -q -p orka-ffi --features fault-injection
rm -rf "$OUT/generated"
mkdir -p "$OUT"
cargo run --offline -q -p uniffi-bindgen -- generate \
    --library target/release/liborka_ffi.a --language swift --out-dir "$OUT/generated"

swiftc -O -swift-version 6 -target arm64-apple-macosx15.0 \
    -Xcc -fmodule-map-file="$OUT/generated/orka_ffiFFI.modulemap" -I "$OUT/generated" \
    "$OUT/generated/orka_ffi.swift" ffi/tests/swift/main.swift \
    -L target/release -lorka_ffi -o "$OUT/boundary-tests"

"$OUT/boundary-tests"
