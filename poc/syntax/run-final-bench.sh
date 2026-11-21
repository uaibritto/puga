#!/bin/bash
# Benchmark final da PoC-4 com monitor de memória.
#
# Uso: poc/syntax/run-final-bench.sh <pasta de saída> <fase>
#   fase "pequenos": consultas, parse, latência, pior caso, rolagem, formato e ritmo (1 MiB e linha longa)
#   fase "grande-N": seção do documento grande com N MiB (Rust)
#
# O monitor amostra a cada 2 s: nível de pressão de memória do macOS
# (kern.memorystatus_vm_pressure_level: 1 normal, 2 aviso, 4 crítica), swap e
# memória livre. Interrompe o benchmark (SIGTERM, depois SIGKILL) se a pressão
# ficar crítica ou se a swap livre cair abaixo de 256 MB, e registra o motivo.
set -euo pipefail

out_dir="$1"
phase="$2"
cd "$(dirname "$0")"
mkdir -p "$out_dir"

binary=$(cargo bench --no-run --message-format=json 2>/dev/null \
    | grep '"executable":"[^"]*syntax_benchmarks' | sed 's/.*"executable":"\([^"]*\)".*/\1/' | tail -1)
[ -x "$binary" ] || { echo "binário do benchmark não encontrado" >&2; exit 1; }

case "$phase" in
    pequenos) export ORKA_BENCH_ONLY="consultas,parse,latencia,piorcaso,rolagem,formato,ritmo" ;;
    grande-*) export ORKA_BENCH_ONLY="grande"; export ORKA_BENCH_LARGE_MIB="${phase#grande-}" ;;
    *) echo "fase desconhecida: $phase" >&2; exit 1 ;;
esac

result="$out_dir/$phase.md"
memlog="$out_dir/$phase-memoria.tsv"
timelog="$out_dir/$phase-time.txt"
echo -e "segundos\tpressao\tswap_usado_MB\tswap_livre_MB\tlivre_pct\trss_bench_MB" > "$memlog"

/usr/bin/time -l "$binary" --bench > "$result" 2> "$timelog" &
bench_pid=$!
start=$(date +%s)
abort_reason=""
while kill -0 "$bench_pid" 2>/dev/null; do
    level=$(sysctl -n kern.memorystatus_vm_pressure_level)
    swap=$(sysctl -n vm.swapusage)
    used=$(echo "$swap" | sed 's/.*used = \([0-9.]*\)M.*/\1/')
    free=$(echo "$swap" | sed 's/.*free = \([0-9.]*\)M.*/\1/')
    free_pct=$(memory_pressure -Q 2>/dev/null | sed -n 's/.*percentage: \([0-9]*\)%.*/\1/p')
    child=$(pgrep -P "$bench_pid" 2>/dev/null | head -1 || true)
    rss=$(ps -o rss= -p "${child:-$bench_pid}" 2>/dev/null | tr -d ' ' || echo 0)
    echo -e "$(( $(date +%s) - start ))\t$level\t$used\t$free\t$free_pct\t$(( ${rss:-0} / 1024 ))" >> "$memlog"
    if [ "$level" = "4" ]; then
        abort_reason="pressão de memória crítica (nível 4)"
    elif [ "${free%.*}" -lt 256 ]; then
        abort_reason="swap livre abaixo de 256 MB (${free} MB)"
    fi
    if [ -n "$abort_reason" ]; then
        echo "INTERROMPIDO aos $(( $(date +%s) - start )) s: $abort_reason" | tee -a "$result" "$memlog"
        pkill -TERM -P "$bench_pid" 2>/dev/null || true
        kill -TERM "$bench_pid" 2>/dev/null || true
        sleep 3
        pkill -KILL -P "$bench_pid" 2>/dev/null || true
        kill -KILL "$bench_pid" 2>/dev/null || true
        break
    fi
    sleep 2
done
wait "$bench_pid" 2>/dev/null || true
echo "fase $phase: $(( $(date +%s) - start )) s${abort_reason:+ — interrompida: $abort_reason}"
