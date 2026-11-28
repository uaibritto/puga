#!/bin/sh
# Bloco 8, P8: chamadas presas num volume que não responde (vagas por montagem e globais,
# conferências, estados, volume morto, remontagem). Imagens com o diskimages-helper suspenso; sem sudo, sem rede; cerca de 4 min.
# Uso: app/tests/run-project-stuck-tests.sh
set -eu
ROOT=$(cd "$(dirname "$0")/../.." && pwd -P)
OUT="$ROOT/target/project-stuck"
GEN="$OUT/generated"
cd "$ROOT"
cargo build --offline --release -q -p orka-ffi
rm -rf "$GEN"; mkdir -p "$GEN"
cargo run --offline -q -p uniffi-bindgen -- generate \
    --library target/release/liborka_ffi.a --language swift --out-dir "$GEN"
swiftc -O -wmo -swift-version 6 -target arm64-apple-macosx15.0 \
    -Xcc -fmodule-map-file="$GEN/orka_ffiFFI.modulemap" -I "$GEN" \
    "$GEN/orka_ffi.swift" $(ls app/Sources/*.swift | grep -v '/main.swift$') app/tests/project-stuck/main.swift \
    -Xlinker -dead_strip -L target/release -lorka_ffi -o "$OUT/project-stuck"
# Uma chamada presa impede o processo de sair (P7, limitação E): se o teste parar no meio
# com um volume suspenso, o vigia retoma os volumes (SIGCONT nos diskimages-helper) para o
# processo conseguir terminar.
"$OUT/project-stuck" &
PID=$!
(
    while kill -0 "$PID" 2>/dev/null; do
        case "$(ps -o stat= -p "$PID" 2>/dev/null)" in
            *E*) pkill -CONT -u "$(id -u)" diskimages-helper || true ;;
        esac
        sleep 2
    done
) &
wait "$PID"
