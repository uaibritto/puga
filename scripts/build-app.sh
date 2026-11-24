#!/bin/sh
# Monta o Puga.app (bloco 1). Tudo offline: não baixa nada nem instala ferramentas.
#   1. núcleo e fronteira em release (sem a feature de testes);
#   2. bindings Swift gerados pelo UniFFI (em target/, fora do Git; nunca editados);
#   3. app compilado com swiftc (Swift 6, macOS 15), sem Xcode project, com -dead_strip
#      (remove código da biblioteca estática que ninguém chama, como o de rede do std);
#   4. pacote .app montado e assinado ad hoc, com hardened runtime.
# Saída: target/app/Puga.app
# Uso: scripts/build-app.sh   (a partir de qualquer pasta)
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd -P)
OUT="$ROOT/target/app"
GEN="$OUT/generated"
APP="$OUT/Puga.app"
cd "$ROOT"

echo "==> núcleo e fronteira (release, offline)" >&2
cargo build --offline --release -q -p orka-ffi

echo "==> bindings Swift (UniFFI)" >&2
rm -rf "$GEN"
mkdir -p "$GEN"
cargo run --offline -q -p uniffi-bindgen -- generate \
    --library target/release/liborka_ffi.a --language swift --out-dir "$GEN"

echo "==> app (swiftc)" >&2
swiftc -O -wmo -swift-version 6 -target arm64-apple-macosx15.0 \
    -Xcc -fmodule-map-file="$GEN/orka_ffiFFI.modulemap" -I "$GEN" \
    "$GEN/orka_ffi.swift" app/Sources/*.swift \
    -Xlinker -dead_strip -L target/release -lorka_ffi -o "$OUT/Puga"

echo "==> pacote e assinatura" >&2
# Atualiza o pacote no lugar: a pasta Puga.app não é apagada, só o conteúdo. O Dock
# guarda o ícone fixado como um bookmark para esta pasta; recriá-la quebra o bookmark,
# e o ícone fixado passa a recusar arquivos arrastados (bloco 4, D1).
mkdir -p "$APP"
rm -rf "$APP/Contents"
mkdir -p "$APP/Contents/MacOS"
cp "$OUT/Puga" "$APP/Contents/MacOS/Puga"
cp app/Info.plist "$APP/Contents/Info.plist"
plutil -lint -s "$APP/Contents/Info.plist"
codesign --force --sign - --options runtime "$APP"
codesign --verify --strict "$APP"

echo "$APP"
