#!/bin/bash
# Validação final da PoC-4: roda uma fase do harness de validação num processo
# próprio, sob o monitor de memória (mesmas regras do run-final-bench.sh).
#
# Uso: poc/syntax/run-validation.sh <pasta de saída> <modo> <execução> [cenário T4] [documento T4]
#   modo: t1 | t2 | t4 | t5 | t5utf16 | t6
#
# O monitor amostra a cada 2 s o nível de pressão de memória do macOS
# (1 normal, 2 aviso, 4 crítica), a swap e a memória livre, e interrompe a fase
# (SIGTERM, depois SIGKILL) se a pressão ficar crítica ou a swap livre cair
# abaixo de 256 MB.
set -euo pipefail

out_dir="$1"
mode="$2"
run="$3"
scenario="${4:-}"
doc="${5:-}"
cd "$(dirname "$0")"
mkdir -p "$out_dir/execucao"

binary=$(cargo bench --bench validation_benchmarks --no-run --message-format=json 2>/dev/null \
    | grep '"executable":"[^"]*validation_benchmarks' | sed 's/.*"executable":"\([^"]*\)".*/\1/' | tail -1)
[ -x "$binary" ] || { echo "binário de validação não encontrado" >&2; exit 1; }

export ORKA_VALIDATION_OUT="$out_dir" ORKA_VALIDATION_MODE="$mode" ORKA_RUN="$run"
tag="$mode-$run"
if [ -n "$scenario" ]; then
    export ORKA_T4_SCENARIO="$scenario" ORKA_T4_DOC="$doc"
    tag="$mode-$scenario-$doc-$run"
fi
memlog="$out_dir/execucao/$tag-memoria.tsv"
timelog="$out_dir/execucao/$tag-time.txt"
stdout="$out_dir/execucao/$tag-saida.txt"
echo -e "segundos\tpressao\tswap_usado_MB\tswap_livre_MB\tlivre_pct" > "$memlog"

/usr/bin/time -l "$binary" --bench > "$stdout" 2> "$timelog" &
pid=$!
start=$(date +%s)
abort=""
while kill -0 "$pid" 2>/dev/null; do
    level=$(sysctl -n kern.memorystatus_vm_pressure_level)
    swap=$(sysctl -n vm.swapusage)
    used=$(echo "$swap" | sed 's/.*used = \([0-9.]*\)M.*/\1/')
    free=$(echo "$swap" | sed 's/.*free = \([0-9.]*\)M.*/\1/')
    pct=$(memory_pressure -Q 2>/dev/null | sed -n 's/.*percentage: \([0-9]*\)%.*/\1/p')
    echo -e "$(( $(date +%s) - start ))\t$level\t$used\t$free\t$pct" >> "$memlog"
    if [ "$level" = "4" ]; then abort="pressão de memória crítica"; fi
    if [ "${free%.*}" -lt 256 ]; then abort="swap livre abaixo de 256 MB"; fi
    if [ -n "$abort" ]; then
        echo "INTERROMPIDO aos $(( $(date +%s) - start )) s: $abort" | tee -a "$stdout" "$memlog"
        pkill -TERM -P "$pid" 2>/dev/null || true; kill -TERM "$pid" 2>/dev/null || true
        sleep 3
        pkill -KILL -P "$pid" 2>/dev/null || true; kill -KILL "$pid" 2>/dev/null || true
        break
    fi
    sleep 2
done
wait "$pid" 2>/dev/null || true
echo "$tag: $(( $(date +%s) - start )) s${abort:+ — interrompida: $abort}"
