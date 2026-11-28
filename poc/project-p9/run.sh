#!/bin/sh
# Bloco 8, P9: baterias do projeto abertas PELO FINDER (o ambiente real de lançamento). O app
# eleva o limite flexível para 2.048 no lançamento (ProjectDescriptorLimit); a variante
# "rigido" reduz o limite rígido para 1.024 antes, para conferir a falha sem contorno.
# Cada bateria vira um .app de medição (em target/p9/apps) cujo executável é um roteiro que
# registra os limites recebidos e grava a saída em target/p9/logs. As baterias que não passam
# pelo lançamento do app chamam a mesma função do lançamento (ProjectDescriptorLimit).
# Abre janelas e imagens de disco temporárias. Sem sudo, sem rede. Leva cerca de 25 minutos.
# Uso: poc/project-p9/run.sh [bateria ...]   (padrão: todas; resultado em target/p9/resultados.md)
set -eu
ROOT=$(cd "$(dirname "$0")/../.." && pwd -P)
OUT="$ROOT/target/p9"
GEN="$OUT/generated"
cd "$ROOT"
mkdir -p "$OUT/bin" "$OUT/apps" "$OUT/logs" "$OUT/src"
cargo build --offline --release -q -p orka-ffi
rm -rf "$GEN"; mkdir -p "$GEN"
cargo run --offline -q -p uniffi-bindgen -- generate \
    --library target/release/liborka_ffi.a --language swift --out-dir "$GEN"
TESTS=${*:-"p9 project project-observation explorer project-stuck"}
# O `Process` do Foundation (que as baterias usam para hdiutil e pgrep; o Puga não usa) eleva
# o limite flexível do processo em 2.304. A biblioteca de medição mantém o limite do
# lançamento (ou o elevado pelo experimento) e registra cada tentativa ("PINO").
clang -dynamiclib -O2 poc/project-p9/pin.c -o "$OUT/pin.dylib"
for t in $TESTS; do
    if [ "$t" = p9 ]; then
        mkdir -p "$OUT/src/p9"; cp poc/project-p9/main.swift "$OUT/src/p9/main.swift"; src="$OUT/src/p9/main.swift"
    else
        src=app/tests/$t/main.swift
    fi
    swiftc -O -wmo -swift-version 6 -target arm64-apple-macosx15.0 \
        -Xcc -fmodule-map-file="$GEN/orka_ffiFFI.modulemap" -I "$GEN" \
        "$GEN/orka_ffi.swift" $(ls app/Sources/*.swift | grep -v '/main.swift$') "$src" \
        -Xlinker -dead_strip -L target/release -lorka_ffi -o "$OUT/bin/$t" 2>&1 | grep -E 'error' || true
done

bundle() { # $1 bateria, $2 variante (finder | rigido)
    app="$OUT/apps/$1-$2.app"
    rm -rf "$app"; mkdir -p "$app/Contents/MacOS"
    cp "$OUT/bin/$1" "$app/Contents/MacOS/bateria"
    log="$OUT/logs/$1-$2.log"
    {
        echo '#!/bin/sh'
        echo "exec >\"$log\" 2>&1"
        echo 'echo "LIMITES recebidos: flexível $(ulimit -Sn), rígido $(ulimit -Hn)"'
        # A elevação é do próprio app (lançamento); a biblioteca de medição só impede o
        # Foundation de elevar além disso.
        echo 'export ORKA_PIN_NOFILE=1 ORKA_PIN_ALLOW=2048'
        if [ "$2" = rigido ]; then
            echo 'ulimit -Hn 1024 && echo "LIMITES rígido reduzido para $(ulimit -Hn) antes do lançamento"'
        fi
        echo "DYLD_INSERT_LIBRARIES=\"$OUT/pin.dylib\" \"$app/Contents/MacOS/bateria\""
        echo 'echo "SAIDA $?"'
    } > "$app/Contents/MacOS/roteiro"
    chmod +x "$app/Contents/MacOS/roteiro"
    cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>roteiro</string>
<key>CFBundleIdentifier</key><string>dev.orka.p9.$(echo "$1" | tr -d '-').v$2</string>
<key>CFBundleName</key><string>P9 $1 $2</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
</dict></plist>
PLIST
    codesign --force --sign - "$app" >/dev/null 2>&1 || true
}

: > "$OUT/resultados.md"
say() { echo "$*" | tee -a "$OUT/resultados.md"; }
for t in $TESTS; do
    if [ "$t" = p9 ]; then VARIANTS="finder rigido"; else VARIANTS="finder"; fi
    for v in $VARIANTS; do
        bundle "$t" "$v"
        log="$OUT/logs/$t-$v.log"; rm -f "$log"
        osascript -e "tell application \"Finder\" to open POSIX file \"$OUT/apps/$t-$v.app\"" >/dev/null
        limit=900; s=0
        while ! grep -q '^SAIDA' "$log" 2>/dev/null; do
            sleep 2; s=$((s+2))
            # Uma chamada presa impede o processo de sair (limitação E): retoma os volumes.
            pid=$(pgrep -f "$OUT/apps/$t-$v.app/Contents/MacOS/bateria" | head -1 || true)
            if [ -n "$pid" ]; then case "$(ps -o stat= -p "$pid")" in *E*) pkill -CONT -u "$(id -u)" diskimages-helper || true ;; esac; fi
            [ $s -lt $limit ] || { say "TEMPO ESGOTADO: $t $v"; pkill -CONT -u "$(id -u)" diskimages-helper || true; break; }
        done
        say "### $t, variante $v"
        say "PINO: $(grep -c '^PINO mantido' "$log" || true) elevações do Foundation mantidas no limite do lançamento"
        grep -E '^LIMITES|^ELEVAÇÃO|^FALHA|ok, [0-9]+ falha|[0-9]+ ok, [0-9]+ falhas|^SAIDA|^     ' "$log" | grep -vE '^     (\||[0-9]+ \|)' | tee -a "$OUT/resultados.md"
        say ""
    done
done
