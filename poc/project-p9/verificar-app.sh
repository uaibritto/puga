#!/bin/sh
# Bloco 8, passo 3: o Puga.app FINAL (scripts/build-app.sh: assinado ad hoc, runtime
# endurecido) aberto pelo Finder. Confere, pelo log do sistema, o limite de descritores
# recebido e o usado depois do lançamento, abre uma pasta como projeto e confere a janela,
# os descritores do processo e que o app encerra sem queda.
# Efeito colateral: a pasta temporária entra em "Abrir recente" do Puga.
# Uso: poc/project-p9/verificar-app.sh   (resultado em target/p9/app-final.txt)
set -eu
ROOT=$(cd "$(dirname "$0")/../.." && pwd -P)
OUT="$ROOT/target/p9"
APP="$ROOT/target/app/Puga.app"
RES="$OUT/app-final.txt"
mkdir -p "$OUT"
: > "$RES"
swiftc -O "$ROOT/poc/project-p9/janelas.swift" -o "$OUT/janelas" 2>/dev/null
say() { echo "$*" | tee -a "$RES"; }
"$ROOT/scripts/build-app.sh" >/dev/null 2>&1
if pgrep -f "$APP/Contents/MacOS/Puga" >/dev/null; then say "FALHA o Puga já está aberto; feche-o antes"; exit 1; fi

FX=$(mktemp -d /tmp/orka-app-final.XXXXXX)
mkdir -p "$FX/projeto-final/src" "$FX/projeto-final/docs"
echo "fn main() {}" > "$FX/projeto-final/src/main.rs"

log stream --level info --style compact --predicate 'subsystem == "dev.orka.Orka" AND category == "descritores"' > "$OUT/app-final-log.txt" 2>/dev/null &
LOGPID=$!
sleep 1
osascript -e "tell application \"Finder\" to open POSIX file \"$APP\"" >/dev/null
t=0; while ! pgrep -f "$APP/Contents/MacOS/Puga" >/dev/null && [ $t -lt 50 ]; do sleep 0.2; t=$((t+1)); done
PID=$(pgrep -f "$APP/Contents/MacOS/Puga" | head -1 || true)
[ -n "$PID" ] || { say "FALHA o app não abriu pelo Finder"; kill $LOGPID; exit 1; }
sleep 3
say "app aberto pelo Finder: pid $PID"
say "descritores do processo depois do lançamento: $(lsof -p "$PID" 2>/dev/null | awk 'NR>1 && $4 ~ /^[0-9]/' | wc -l | tr -d ' ')"

open -a "$APP" "$FX/projeto-final"
sleep 3
# Títulos pelo servidor de janelas (o System Events não enxerga as janelas de outro processo
# sem permissão de acessibilidade para quem roda o roteiro).
WINS=$("$OUT/janelas" "$PID" | tr '\n' ';')
say "janelas: $WINS"
say "descritores abertos na pasta do projeto: $(lsof -p "$PID" 2>/dev/null | grep -c projeto-final || true)"
case "$WINS" in *projeto-final*) say "ok   pasta aberta como projeto (janela \"projeto-final\")" ;; *) say "FALHA a janela do projeto não apareceu" ;; esac
say "descritores do processo com o projeto aberto: $(lsof -p "$PID" 2>/dev/null | awk 'NR>1 && $4 ~ /^[0-9]/' | wc -l | tr -d ' ')"

osascript -e 'tell application id "dev.orka.Orka" to quit' >/dev/null 2>&1 || true
t=0; while kill -0 "$PID" 2>/dev/null && [ $t -lt 50 ]; do sleep 0.2; t=$((t+1)); done
if kill -0 "$PID" 2>/dev/null; then say "FALHA o app não encerrou"; else say "ok   o app encerrou normalmente"; fi
sleep 1
kill $LOGPID 2>/dev/null || true
LINE=$(grep -m1 "limite de descritores" "$OUT/app-final-log.txt" || true)
say "log do sistema: ${LINE:-nenhuma linha}"
case "$LINE" in *"recebido 256, em uso 2048"*) say "ok   limite recebido 256, em uso 2048" ;; *) say "FALHA limite no log diferente do esperado" ;; esac
CRASH=$(ls -t ~/Library/Logs/DiagnosticReports/Puga-* 2>/dev/null | head -1 || true)
if [ -n "$CRASH" ] && [ "$CRASH" -nt "$OUT/app-final-log.txt" ]; then say "FALHA relatório de queda: $CRASH"; else say "ok   nenhum relatório de queda"; fi
rm -rf "$FX"
