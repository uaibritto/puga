#!/bin/sh
# Bloco 8, P1, segunda entrega: medições de C3 que faltavam, no Puga.app aberto pelo
# Finder (cópia de medição com a sonda): instantâneo de recuperação, painel Abrir,
# fechar documentos (vazamento), elevação efetiva a 2.048 e o app funcionando com
# descritores acima de FD_SETSIZE (1.024). Abre janelas e usa automação de teclado.
# Pré-requisitos: poc/project-p1/fd/build.sh e poc/project-p1/fd/run.sh (fixtures).
# Uso: poc/project-p1/fd/run-c3.sh   (resultado em target/p1/fd/out/resultados-c3.txt)
set -eu
ROOT=$(cd "$(dirname "$0")/../../.." && pwd -P)
OUT="$ROOT/target/p1/fd"
APP="$OUT/Puga.app"
P="$OUT/out"
FX="$OUT/fixtures"
RES="$P/resultados-c3.txt"
ID=dev.orka.Orka.p1fdprobe
REC="$HOME/Library/Application Support/dev.orka.Orka/Recovery.noindex"
[ -d "$APP" ] && [ -d "$FX/docs" ] || { echo "rode antes build.sh e run.sh" >&2; exit 1; }
: > "$RES"
say() { echo "$*" | tee -a "$RES"; }
pid_of() { pgrep -f "$APP/Contents/MacOS/Puga" | head -1; }
wait_ok() {
    n=$(grep -c ' ok$' "$P/sonda.log" 2>/dev/null || true)
    echo "$1" > "$P/comando"
    t=0
    while [ "$(grep -c ' ok$' "$P/sonda.log")" -le "$n" ]; do sleep 0.1; t=$((t+1)); [ $t -lt 600 ] || { say "tempo esgotado: $1"; return; }; done
    grep -v ' ok$' "$P/sonda.log" | tail -1 | cut -d' ' -f2- | sed 's/^/    /' | tee -a "$RES"
}
keys() { # script AppleScript de teclado, com o app na frente
    osascript -e "tell application \"System Events\" to tell (first process whose bundle identifier is \"$ID\") to set frontmost to true" -e 'delay 0.7' "$@" >/dev/null
}
quit_app() {
    pid=$(pid_of || true); [ -n "$pid" ] || return 0
    osascript -e "tell application id \"$ID\" to quit" >/dev/null 2>&1 || true
    t=0; while kill -0 "$pid" 2>/dev/null && [ $t -lt 50 ]; do sleep 0.1; t=$((t+1)); done
    kill "$pid" 2>/dev/null || true; sleep 0.5
}
launch() {
    quit_app; rm -f "$P/sonda.log" "$P/comando"
    osascript -e "tell application \"Finder\" to open POSIX file \"$APP\"" >/dev/null
    t=0; while [ ! -s "$P/sonda.log" ] && [ $t -lt 100 ]; do sleep 0.1; t=$((t+1)); done
    sleep 3
}
open_docs() { n=$1; set --; i=1; while [ $i -le "$n" ]; do set -- "$@" "$FX/docs/doc$i.txt"; i=$((i+1)); done; open -a "$APP" "$@"; sleep 3; }
rec_files() { find "$REC" -type f ! -name .lock 2>/dev/null | wc -l | tr -d ' '; }

say "# Bloco 8, P1: C3, medições complementares ($(date '+%Y-%m-%d %H:%M'), macOS $(sw_vers -productVersion) $(sw_vers -buildVersion))"
[ "$(pgrep -f '/Puga.app/Contents/MacOS/Puga' | grep -v "$(pid_of || echo x)" | head -1)" = "" ] || { say "o Puga.app de produção está aberto: feche-o (a pasta de recuperação é compartilhada)"; exit 1; }
say "arquivos na pasta de recuperação antes: $(rec_files)"

say ""; say "## Instantâneo de recuperação (1 documento com alteração não salva, espera de 4 s)"
launch
cp "$FX/docs/doc1.txt" "$P/recuperar.txt"
open -a "$APP" "$P/recuperar.txt"; sleep 2
wait_ok contar
wait_ok "rapido 8"
keys -e 'tell application "System Events" to keystroke "y"' -e 'delay 4'
say "    arquivos de recuperação durante a alteração: $(rec_files)"
wait_ok contar
keys -e 'tell application "System Events" to keystroke "s" using command down' -e 'delay 1'
say "    depois de salvar: arquivos de recuperação=$(rec_files)"

say ""; say "## Painel Abrir (⌘O, 2 s aberto, Esc)"
wait_ok "rapido 6"
keys -e 'tell application "System Events" to keystroke "o" using command down' -e 'delay 2'
wait_ok contar
keys -e 'tell application "System Events" to key code 53' -e 'delay 1'
wait_ok contar

say ""; say "## Fechar documentos: 3 ciclos de abrir 50 e fechar 49 (fechar a última janela encerra o app)"
launch
wait_ok contar
c=1
while [ $c -le 3 ]; do
    open_docs 50
    say "  ciclo $c, 50 abertos:"; wait_ok contar
    keys -e 'repeat 49 times' -e 'tell application "System Events" to keystroke "w" using command down' -e 'delay 0.15' -e 'end repeat' -e 'delay 1'
    sleep 1
    say "  ciclo $c, depois de fechar 49:"; wait_ok contar
    c=$((c+1))
done

say ""; say "## Elevar o limite a 2.048 no app aberto pelo Finder"
launch
wait_ok limites
wait_ok "elevar 2048"
wait_ok limites
wait_ok "evtonly $FX/grande"

say ""; say "## App funcionando com descritores acima de FD_SETSIZE (1.024)"
wait_ok "segurar 1500 $FX/grande"
cp "$FX/docs/doc1.txt" "$P/alto.txt"
open -a "$APP" "$P/alto.txt"; sleep 2
wait_ok contar
keys -e 'tell application "System Events" to keystroke "z"' -e 'delay 0.3' -e 'tell application "System Events" to keystroke "s" using command down' -e 'delay 1' \
     -e 'tell application "System Events" to keystroke "o" using command down' -e 'delay 2' -e 'tell application "System Events" to key code 53' -e 'delay 1'
say "    documento salvo com descritores altos: $(head -c 1 "$P/alto.txt" | grep -q z && echo sim || echo NÃO)"
say "    app ainda em execução: $(pid_of >/dev/null && echo sim || echo NÃO)"
wait_ok contar
wait_ok soltar
quit_app
say ""; say "arquivos na pasta de recuperação depois: $(rec_files)"
say "fim"
