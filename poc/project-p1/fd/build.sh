#!/bin/sh
# Bloco 8, P1: monta uma CÓPIA de medição do Puga.app com a sonda de descritores (probe.c).
# Mesmas fontes, mesmas opções e mesma assinatura do scripts/build-app.sh; a diferença é
# a sonda ligada ao executável e outro identificador de pacote, para não se confundir com
# o Puga.app de produção no LaunchServices. Tudo offline.
# Saída: target/p1/fd/Puga.app   (a sonda escreve em target/p1/fd/out/)
set -eu
ROOT=$(cd "$(dirname "$0")/../../.." && pwd -P)
HERE="$ROOT/poc/project-p1/fd"
OUT="$ROOT/target/p1/fd"
GEN="$OUT/generated"
APP="$OUT/Puga.app"
PROBE_OUT="$OUT/out"
cd "$ROOT"
mkdir -p "$OUT" "$PROBE_OUT"

cargo build --offline --release -q -p orka-ffi
rm -rf "$GEN"; mkdir -p "$GEN"
cargo run --offline -q -p uniffi-bindgen -- generate \
    --library target/release/liborka_ffi.a --language swift --out-dir "$GEN"

clang -c -O2 -Wall -Wextra -target arm64-apple-macosx15.0 \
    -DPROBE_DIR="\"$PROBE_OUT\"" "$HERE/probe.c" -o "$OUT/probe.o"

swiftc -O -wmo -swift-version 6 -target arm64-apple-macosx15.0 \
    -Xcc -fmodule-map-file="$GEN/orka_ffiFFI.modulemap" -I "$GEN" \
    "$GEN/orka_ffi.swift" app/Sources/*.swift "$OUT/probe.o" \
    -Xlinker -dead_strip -L target/release -lorka_ffi -o "$OUT/Puga"
# -dead_strip não remove o construtor (fica em __mod_init_func); conferir:
nm "$OUT/Puga" | grep -q probe_start || { echo "sonda ausente do executável" >&2; exit 1; }

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$OUT/Puga" "$APP/Contents/MacOS/Puga"
cp app/Info.plist "$APP/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string dev.orka.Orka.p1fdprobe "$APP/Contents/Info.plist"
plutil -lint -s "$APP/Contents/Info.plist"
codesign --force --sign - --options runtime "$APP"
codesign --verify --strict "$APP"
echo "$APP"
