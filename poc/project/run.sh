#!/bin/sh
# Bloco 8, P0: medições de listagem, ordem do Finder, NSOutlineView e FSEvents.
# Código descartável, sem dependências, tudo offline. Abre uma janela durante a medição
# da barra lateral (a parte de acessibilidade precisa da permissão de acessibilidade).
# Uso: poc/project/run.sh <pasta-de-trabalho>   (cria ~300 mil arquivos vazios nela)
set -eu
HERE=$(cd "$(dirname "$0")" && pwd -P)
WORK=${1:?pasta de trabalho}
B="$HERE/build"
mkdir -p "$B"
cd "$HERE/rust"
cargo test --offline --release -q
cargo run --offline --release -q --bin fixtures -- "$WORK/p0"
if [ ! -d "$WORK/p0/flat10k" ]; then
    mkdir -p "$WORK/p0/flat10k"
    (cd "$WORK/p0/flat" && ls | head -10000 | while IFS= read -r f; do : > "$WORK/p0/flat10k/$f"; done)
fi
cargo run --offline --release -q --bin bench -- "$WORK/p0"
cd "$HERE"
swiftc -O -wmo -swift-version 6 -target arm64-apple-macosx15.0 -import-objc-header swift/p0.h \
    swift/listing.swift -L rust/target/release -lp0_listing -o "$B/listing"
swiftc -O -swift-version 6 -target arm64-apple-macosx15.0 swift/sort.swift -o "$B/sort"
swiftc -O -swift-version 6 -target arm64-apple-macosx15.0 swift/outline.swift -o "$B/outline"
swiftc -O -swift-version 5 -target arm64-apple-macosx15.0 swift/fsevents.swift -o "$B/fsevents"
swiftc -O -swift-version 5 -target arm64-apple-macosx15.0 swift/kqueue.swift -o "$B/kqueue"
"$B/listing" "$WORK/p0"
"$B/sort" "$WORK/p0/flat"
"$B/outline" "$WORK/p0"
"$B/fsevents" "$WORK/p0-fse"
"$B/fsevents" "$WORK/p0-fse" matrix
# Raízes amplas: 2 minutos observando a pasta do usuário e "/" (só contagens).
"$B/fsevents" "$WORK/p0-fse" broad
# T3-K: kqueue por pasta (cenários, enxurrada contínua e espaçada, escala, raízes amplas).
"$B/kqueue" "$WORK" scenarios
"$B/kqueue" "$WORK" storm
KQ_THROTTLE_MS=50 "$B/kqueue" "$WORK" storm
"$B/kqueue" "$WORK" scale "$WORK/p0/tree"
"$B/kqueue" "$WORK" broad
# exFAT e ejeção: imagem de disco temporária (hdiutil create/attach -nobrowse); ver p0-volume-eject.txt.
