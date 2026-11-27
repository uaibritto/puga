#!/bin/sh
# Bloco 8, P7: listagens presas num volume que de fato não responde (imagem de disco com o
# `diskimages-helper` do usuário suspenso por SIGSTOP). Sem sudo, sem rede. Abre e ejeta
# imagens temporárias; leva cerca de 2 minutos.
# Uso: poc/project-p7/run.sh   (resultado em target/p7/resultados.md)
set -eu
ROOT=$(cd "$(dirname "$0")/../.." && pwd -P)
OUT="$ROOT/target/p7"
GEN="$OUT/generated"
cd "$ROOT"
mkdir -p "$OUT/sessao-src"
cargo build --offline --release -q -p orka-ffi
rm -rf "$GEN"; mkdir -p "$GEN"
cargo run --offline -q -p uniffi-bindgen -- generate \
    --library target/release/liborka_ffi.a --language swift --out-dir "$GEN"
swiftc -O -swift-version 6 -target arm64-apple-macosx15.0 poc/project-p7/main.swift -o "$OUT/chamadas"
cp poc/project-p7/sessao.swift "$OUT/sessao-src/main.swift"
swiftc -O -wmo -swift-version 6 -target arm64-apple-macosx15.0 \
    -Xcc -fmodule-map-file="$GEN/orka_ffiFFI.modulemap" -I "$GEN" \
    "$GEN/orka_ffi.swift" $(ls app/Sources/*.swift | grep -v '/main.swift$') "$OUT/sessao-src/main.swift" \
    -Xlinker -dead_strip -L target/release -lorka_ffi -o "$OUT/sessao"
{
    "$OUT/chamadas" "" "$OUT/imagem"
    echo
    "$OUT/sessao" 2>/dev/null
} | tee "$OUT/resultados.md"
