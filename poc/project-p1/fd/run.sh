#!/bin/sh
# Bloco 8, P1: limites e consumo de descritores do Puga.app (cópia de medição com sonda).
# Abre o app de três formas (pelo Finder, pelo `open` e direto do terminal), mede os
# limites recebidos, o consumo em cada cenário e quantos observadores O_EVTONLY cabem.
# Abre janelas na tela. Tudo offline. Pré-requisito: poc/project-p1/fd/build.sh.
# Uso: poc/project-p1/fd/run.sh   (resultado em target/p1/fd/out/resultados.txt)
set -eu
ROOT=$(cd "$(dirname "$0")/../../.." && pwd -P)
OUT="$ROOT/target/p1/fd"
APP="$OUT/Puga.app"
P="$OUT/out"
FX="$OUT/fixtures"
RES="$P/resultados.txt"
ID=dev.orka.Orka.p1fdprobe
[ -d "$APP" ] || { echo "rode antes poc/project-p1/fd/build.sh" >&2; exit 1; }

# Fixtures: 50 documentos pequenos e uma pasta de 10 mil entradas.
if [ ! -d "$FX/grande" ]; then
    mkdir -p "$FX/docs" "$FX/grande"
    i=1; while [ $i -le 50 ]; do printf 'linha %s\n' $i > "$FX/docs/doc$i.txt"; i=$((i+1)); done
    (cd "$FX/grande" && i=0; while [ $i -lt 10000 ]; do : > "f$i"; i=$((i+1)); done)
fi
: > "$RES"
say() { echo "$*" | tee -a "$RES"; }

pid_of() { pgrep -f "$APP/Contents/MacOS/Puga" | head -1; }
wait_ok() { # espera a sonda terminar o comando (linha "ok" nova)
    n=$(grep -c ' ok$' "$P/sonda.log" 2>/dev/null || true)
    echo "$1" > "$P/comando"
    t=0
    while [ "$(grep -c ' ok$' "$P/sonda.log")" -le "$n" ]; do sleep 0.1; t=$((t+1)); [ $t -lt 600 ] || { say "tempo esgotado: $1"; return; }; done
    grep -v ' ok$' "$P/sonda.log" | tail -1 | cut -d' ' -f2- | sed 's/^/    /' | tee -a "$RES"
}
breakdown() { # descritores numerados do processo, por tipo, pelo lsof
    lsof -nP -p "$1" 2>/dev/null | awk 'NR>1 && $4 ~ /^[0-9]+/ {
        t=$5; n=$NF;
        if (t=="REG" && n ~ /\.(ttf|otf|ttc|dfont)$/) t="REG fonte";
        else if (t=="REG" && n ~ /\.(db|sqlite|db-wal|db-shm)$/) t="REG banco";
        else if (t=="REG") t="REG outro";
        c[t]++ } END { for (k in c) printf "      %-12s %d\n", k, c[k] }' | sort | tee -a "$RES"
}
quit_app() {
    pid=$(pid_of || true)
    [ -n "$pid" ] || return 0
    osascript -e "tell application id \"$ID\" to quit" >/dev/null 2>&1 || true
    t=0; while kill -0 "$pid" 2>/dev/null && [ $t -lt 50 ]; do sleep 0.1; t=$((t+1)); done
    kill "$pid" 2>/dev/null || true; sleep 0.5
}
launch() { # $1 = finder | open | terminal
    quit_app; rm -f "$P/sonda.log" "$P/comando"
    case "$1" in
        finder) osascript -e "tell application \"Finder\" to open POSIX file \"$APP\"" >/dev/null ;;
        open) open -n "$APP" ;;
        terminal) "$APP/Contents/MacOS/Puga" >/dev/null 2>&1 & ;;
    esac
    t=0; while [ ! -s "$P/sonda.log" ] && [ $t -lt 100 ]; do sleep 0.1; t=$((t+1)); done
    sleep 3 # app pronto, janela sem título aberta
}
open_docs() { # abre N documentos no app já em execução
    n=$1; set --; i=1; while [ $i -le "$n" ]; do set -- "$@" "$FX/docs/doc$i.txt"; i=$((i+1)); done
    open -a "$APP" "$@"; sleep 3
}

say "# Bloco 8, P1: descritores do Puga.app ($(date '+%Y-%m-%d %H:%M'), $(sw_vers -productVersion) $(sw_vers -buildVersion), $(sysctl -n hw.model))"
say "launchctl limit maxfiles: $(launchctl limit maxfiles | awk '{print $2, $3}')"
say "kern.maxfilesperproc=$(sysctl -n kern.maxfilesperproc) kern.maxfiles=$(sysctl -n kern.maxfiles) em uso no sistema=$(sysctl -n kern.num_files)"
say "terminal (ulimit -n): $(ulimit -n)"

for how in finder open terminal; do
    launch $how
    say ""; say "## Aberto por: $how"
    grep 'limites ao iniciar' "$P/sonda.log" | cut -d' ' -f2- | sed 's/^/  /' | tee -a "$RES"
done

say ""; say "## Consumo (aberto pelo Finder; cada linha é um app novo)"
for n in 0 1 10 50; do
    launch finder
    [ "$n" -gt 0 ] && open_docs "$n"
    say "  documentos abertos: $n"
    wait_ok contar
    breakdown "$(pid_of)"
done

say ""; say "## Pico ao salvar (1 documento, 10 salvamentos, amostragem sem pausa)"
launch finder
cp "$FX/docs/doc1.txt" "$P/salvar.txt"
open -a "$APP" "$P/salvar.txt"; sleep 2
wait_ok contar
wait_ok "rapido 8"
osascript -e "tell application \"System Events\" to tell (first process whose bundle identifier is \"$ID\") to set frontmost to true" -e 'delay 0.7' \
    -e 'repeat 10 times' -e 'tell application "System Events" to keystroke "x"' -e 'delay 0.2' \
    -e 'tell application "System Events" to keystroke "s" using command down' -e 'delay 0.4' -e 'end repeat' >/dev/null 2>&1 \
    || say "    (automação de teclado indisponível: salvamento não medido)"
say "    salvamentos feitos: $(head -c 10 "$P/salvar.txt" | tr -cd x | wc -c | tr -d ' ') de 10"
wait_ok contar

say ""; say "## Projeto comum: um fluxo FSEvents na raiz (T3), com 0 documentos"
wait_ok "fsevents $FX/grande"

say ""; say "## Listagens (T1: openat relativo à pai), com 0 documentos"
launch finder
for k in 1 8 32; do wait_ok "listar $k $FX/grande"; done

say ""; say "## Observadores O_EVTONLY até EMFILE, no limite recebido do Finder"
for n in 0 50; do
    launch finder
    [ "$n" -gt 0 ] && open_docs "$n"
    say "  documentos abertos: $n"
    wait_ok "evtonly $FX/grande"
done

say ""; say "## Elevação do limite flexível dentro do app aberto pelo Finder"
launch finder
for v in 1024 2048 4096 10240 10241 20000; do wait_ok "elevar $v"; done
wait_ok "evtonly $FX/grande"

say ""; say "## Máximo de descritores observado pela amostragem (a cada 2 ms) no último app"
wait_ok contar
quit_app
say ""; say "fim"

# Fluxo FSEvents isolado, fora do app: custo do WatchRoot por profundidade da raiz.
clang -O2 -target arm64-apple-macosx15.0 "$ROOT/poc/project-p1/fd/fsevents-watchroot.c" -framework CoreServices -o "$OUT/fsevents-watchroot"
say ""; say "## FSEvents sem e com WatchRoot, por profundidade da raiz (processo à parte)"
for d in / /Users "$HOME" "$ROOT" "$FX/grande"; do
    "$OUT/fsevents-watchroot" "$d" | tee -a "$RES"; "$OUT/fsevents-watchroot" "$d" w | tee -a "$RES"
done
