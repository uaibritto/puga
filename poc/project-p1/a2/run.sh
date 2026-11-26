#!/bin/sh
# Bloco 8, P1: testes do A2 experimental e do orçamento de descritores.
# APFS interno + imagens APFS e exFAT temporárias (hdiutil create/attach -nobrowse, sem
# sudo), em target/. Tudo offline. Uso: poc/project-p1/a2/run.sh [repetições]
# Saída: target/p1/a2/resultados.txt (linhas RESULTADO de cada execução).
set -eu
ROOT=$(cd "$(dirname "$0")/../../.." && pwd -P)
OUT="$ROOT/target/p1/a2"
RES="$OUT/resultados.txt"
N=${1:-1}
export CARGO_TARGET_DIR="$OUT/cargo"
mkdir -p "$OUT"
cd "$ROOT/poc/project-p1/a2"
cargo build --offline -q --tests

detach_all() { for m in "$OUT/mnt-apfs" "$OUT/mnt-exfat"; do hdiutil detach -quiet "$m" 2>/dev/null || true; done; }
detach_all
rm -f "$OUT/apfs.dmg" "$OUT/exfat.dmg"
hdiutil create -quiet -size 64m -fs APFS -volname P1A2APFS "$OUT/apfs.dmg"
hdiutil create -quiet -size 64m -fs ExFAT -volname P1A2EXFAT "$OUT/exfat.dmg"
mkdir -p "$OUT/mnt-apfs" "$OUT/mnt-exfat"
hdiutil attach -quiet -nobrowse -mountpoint "$OUT/mnt-apfs" "$OUT/apfs.dmg"
hdiutil attach -quiet -nobrowse -mountpoint "$OUT/mnt-exfat" "$OUT/exfat.dmg"
trap detach_all EXIT
export P1_A2_VOLUMES="imagem APFS=$OUT/mnt-apfs/work;imagem exFAT=$OUT/mnt-exfat/work"
export P1_A2_IMAGES="imagem APFS=$OUT/mnt-apfs=$OUT/apfs.dmg;imagem exFAT=$OUT/mnt-exfat=$OUT/exfat.dmg"

: > "$RES"
i=1
while [ $i -le "$N" ]; do
    echo "## execução $i ($(date '+%Y-%m-%d %H:%M'), macOS $(sw_vers -productVersion) $(sw_vers -buildVersion))" >> "$RES"
    # Em sequência: o teste de vazamento conta os descritores do processo inteiro.
    cargo test --offline -q -- --test-threads=1 --nocapture 2>&1 \
        | sed -e "s#$ROOT#<repo>#g" -e "s#$HOME#~#g" | tee -a "$RES" | grep -E "test result|FAILED|panicked" || true
    i=$((i+1))
done
echo "falhas: $(grep -c 'FAILED' "$RES" || true)"
