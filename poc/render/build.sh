#!/bin/sh
# PoC-1 — compila o núcleo Rust, gera os bindings UniFFI e monta o .app.
# Uso: poc/render/build.sh
#      poc/render/build.sh --run    (também executa todos os benchmarks)
set -eu

cd "$(dirname "$0")"
APP=build/OrkaRenderPoC.app
mkdir -p "$APP/Contents/MacOS"

echo "==> Rust (release)" >&2
(cd rust && cargo build --release --quiet -p poc_render_core && cargo build --release --quiet -p uniffi-bindgen)

echo "==> UniFFI: gerando bindings Swift" >&2
(cd rust && cargo run --release --quiet -p uniffi-bindgen -- generate \
    --library target/release/libpoc_render_core.a --language swift --out-dir ../swift/generated >&2)

echo "==> Swift (Swift 6, alvo macOS 15)" >&2
swiftc -O -wmo -swift-version 6 -target arm64-apple-macosx15.0 \
    -Xcc -fmodule-map-file=swift/generated/poc_render_coreFFI.modulemap -I swift/generated \
    swift/generated/poc_render_core.swift swift/CoreTextEditorView.swift swift/TextKit2Editor.swift \
    swift/Harness.swift swift/main.swift \
    -L rust/target/release -lpoc_render_core -o "$APP/Contents/MacOS/OrkaRenderPoC"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>OrkaRenderPoC</string>
    <key>CFBundleIdentifier</key><string>dev.orka.poc.render</string>
    <key>CFBundleName</key><string>Orka PoC-1</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

echo "==> Pronto: $APP" >&2

if [ "${1:-}" = "--run" ]; then
    echo "| Editor | Documento | Cenário | p50 | p99 | máx | amostras | observação |"
    echo "| --- | --- | --- | --- | --- | --- | --- | --- |"
    for document in 1mib longline 100mib; do
        for editor in coretext textkit2; do
            # TextKit 2 com 100 MiB: 90 s para abrir e ~10 GB de memória no Mac de
            # referência (8 GB), levando o sistema ao swap. Só roda com ORKA_RUN_TK2_100MIB=1.
            if [ "$editor$document" = "textkit2100mib" ] && [ "${ORKA_RUN_TK2_100MIB:-0}" != "1" ]; then
                continue
            fi
            "$APP/Contents/MacOS/OrkaRenderPoC" --bench "$editor" "$document"
        done
    done
fi
