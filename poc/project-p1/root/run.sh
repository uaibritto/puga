#!/bin/sh
# Bloco 8, P1: A2 × A3 (acompanhar a raiz) no APFS interno e em imagens APFS e exFAT.
# Imagens de disco temporárias (hdiutil create/attach -nobrowse), sem sudo, em target/.
# Tudo offline. Uso: poc/project-p1/root/run.sh   (resultado em target/p1/root/resultados.md)
set -eu
ROOT=$(cd "$(dirname "$0")/../../.." && pwd -P)
OUT="$ROOT/target/p1/root"
BIN="$OUT/root"
RES="$OUT/resultados.md"
mkdir -p "$OUT"
clang -fobjc-arc -O2 -Wall -Wextra -target arm64-apple-macosx15.0 -framework Foundation \
    "$ROOT/poc/project-p1/root/root.m" -o "$BIN"

detach_all() { for m in "$OUT/mnt-apfs" "$OUT/mnt-exfat"; do hdiutil detach -quiet "$m" 2>/dev/null || true; done; }
detach_all
rm -f "$OUT/apfs.dmg" "$OUT/exfat.dmg"
hdiutil create -quiet -size 64m -fs APFS -volname P1APFS "$OUT/apfs.dmg"
hdiutil create -quiet -size 64m -fs ExFAT -volname P1EXFAT "$OUT/exfat.dmg"
mkdir -p "$OUT/mnt-apfs" "$OUT/mnt-exfat"
hdiutil attach -quiet -nobrowse -mountpoint "$OUT/mnt-apfs" "$OUT/apfs.dmg"
hdiutil attach -quiet -nobrowse -mountpoint "$OUT/mnt-exfat" "$OUT/exfat.dmg"
trap detach_all EXIT

{
echo "# Bloco 8, P1: A2 × A3 ($(date '+%Y-%m-%d %H:%M'), macOS $(sw_vers -productVersion) $(sw_vers -buildVersion))"
echo
echo '| Volume | Cenário | Avisos do kqueue (A2) | Caminho antigo depois | A2: `F_GETPATH` cru | A2 com conferência de identidade | A3: `fsgetpath` com conferência | Identidade pelo descritor (A2) |'
echo "| --- | --- | --- | --- | --- | --- | --- | --- |"
"$BIN" "APFS interno" "$OUT/work" "" "$OUT/mnt-apfs"
"$BIN" "imagem APFS" "$OUT/mnt-apfs/work" "$OUT/apfs.dmg"
"$BIN" "imagem exFAT" "$OUT/mnt-exfat/work" "$OUT/exfat.dmg"
} > "$RES" 2> "$OUT/resumo.txt"
echo "volumes de rede montados: $(mount | grep -ciE 'smbfs|nfs|afpfs|webdav' || true)" >> "$OUT/resumo.txt"
cat "$RES"; cat "$OUT/resumo.txt"
