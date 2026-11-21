# PoC-2 — Resultados brutos

Mac mini M1, 8 GB, macOS 26.7.3, Swift 6.4.2 (`-swift-version 6`, alvo macOS 15), Rust 1.99.1 (release, LTO thin, `panic = abort`). Gerado por `poc/ffi/build-and-run.sh` em 2026-11-21. Relatório: [poc-2-ffi.md](poc-2-ffi.md).

Três execuções completas e consecutivas. Documento de 10 MiB.

## Execução 1

| Fronteira | Cenário | p50 | p99 | máx | amostras |
| --- | --- | --- | --- | --- | --- |
| Rust puro (sem fronteira) | tecla: inserir + viewport 60 linhas | 8.7 µs | 10.1 µs | 55.7 µs | 2000 |
| Rust puro (sem fronteira) | viewport 150 linhas | 13.5 µs | 18.2 µs | 56.5 µs | 2000 |
| C ABI manual | criar documento de 10 MiB | 4.73 ms | 5.92 ms | 5.92 ms | 5 |
| C ABI manual | chamada trivial (média) | 1 ns | | | 1000000 |
| C ABI manual | inserir 1 caractere | 84 ns | 125 ns | 53.0 µs | 2000 |
| C ABI manual | tecla: inserir + viewport 60 linhas | 22.5 µs | 26.6 µs | 59.1 µs | 2000 |
| C ABI manual | viewport 150 linhas | 25.6 µs | 31.8 µs | 52.5 µs | 2000 |
| C ABI manual | rolagem: viewport 150 linhas, +3 linhas | 25.1 µs | 28.8 µs | 49.3 µs | 2000 |
| C ABI manual | apagar 1 caractere | 83 ns | 84 ns | 3.2 µs | 1000 |
| C ABI manual | evento Rust → Swift (outra thread) | 83 ns | 125 ns | 291 ns | 500 |
| UniFFI (registros) | criar documento de 10 MiB | 2.90 ms | 5.60 ms | 5.60 ms | 5 |
| UniFFI (registros) | chamada trivial (média) | 17 ns | | | 1000000 |
| UniFFI (registros) | inserir 1 caractere | 167 ns | 250 ns | 58.0 µs | 2000 |
| UniFFI (registros) | tecla: inserir + viewport 60 linhas | 87.7 µs | 103.7 µs | 143.8 µs | 2000 |
| UniFFI (registros) | viewport 150 linhas | 184.8 µs | 211.0 µs | 265.3 µs | 2000 |
| UniFFI (registros) | rolagem: viewport 150 linhas, +3 linhas | 184.7 µs | 213.8 µs | 299.1 µs | 2000 |
| UniFFI (registros) | apagar 1 caractere | 83 ns | 125 ns | 3.7 µs | 1000 |
| UniFFI (registros) | evento Rust → Swift (outra thread) | 458 ns | 667 ns | 2.0 µs | 500 |
| UniFFI (bytes empacotados) | criar documento de 10 MiB | 2.37 ms | 3.98 ms | 3.98 ms | 5 |
| UniFFI (bytes empacotados) | chamada trivial (média) | 14 ns | | | 1000000 |
| UniFFI (bytes empacotados) | inserir 1 caractere | 166 ns | 167 ns | 10.4 µs | 2000 |
| UniFFI (bytes empacotados) | tecla: inserir + viewport 60 linhas | 27.8 µs | 34.5 µs | 82.3 µs | 2000 |
| UniFFI (bytes empacotados) | viewport 150 linhas | 33.7 µs | 39.0 µs | 59.9 µs | 2000 |
| UniFFI (bytes empacotados) | rolagem: viewport 150 linhas, +3 linhas | 33.5 µs | 38.2 µs | 60.2 µs | 2000 |
| UniFFI (bytes empacotados) | apagar 1 caractere | 83 ns | 125 ns | 2.2 µs | 1000 |
| UniFFI (bytes empacotados) | evento Rust → Swift (outra thread) | 458 ns | 791 ns | 2.0 µs | 500 |
| swift-bridge | criar documento de 10 MiB | 4.99 ms | 7.12 ms | 7.12 ms | 5 |
| swift-bridge | chamada trivial (média) | 1 ns | | | 1000000 |
| swift-bridge | inserir 1 caractere | 125 ns | 167 ns | 55.0 µs | 2000 |
| swift-bridge | tecla: inserir + viewport 60 linhas | 22.9 µs | 26.8 µs | 1.68 ms | 2000 |
| swift-bridge | viewport 150 linhas | 25.8 µs | 32.3 µs | 59.5 µs | 2000 |
| swift-bridge | rolagem: viewport 150 linhas, +3 linhas | 25.5 µs | 28.7 µs | 47.6 µs | 2000 |
| swift-bridge | apagar 1 caractere | 83 ns | 84 ns | 4.5 µs | 1000 |
| swift-bridge | evento Rust → Swift (outra thread) | 83 ns | 125 ns | 166 ns | 500 |

## Execução 2

| Fronteira | Cenário | p50 | p99 | máx | amostras |
| --- | --- | --- | --- | --- | --- |
| Rust puro (sem fronteira) | tecla: inserir + viewport 60 linhas | 17.4 µs | 21.9 µs | 124.5 µs | 2000 |
| Rust puro (sem fronteira) | viewport 150 linhas | 18.8 µs | 26.8 µs | 34.7 µs | 2000 |
| C ABI manual | criar documento de 10 MiB | 4.78 ms | 5.94 ms | 5.94 ms | 5 |
| C ABI manual | chamada trivial (média) | 1 ns | | | 1000000 |
| C ABI manual | inserir 1 caractere | 84 ns | 125 ns | 53.0 µs | 2000 |
| C ABI manual | tecla: inserir + viewport 60 linhas | 22.5 µs | 28.5 µs | 47.4 µs | 2000 |
| C ABI manual | viewport 150 linhas | 25.5 µs | 30.1 µs | 48.5 µs | 2000 |
| C ABI manual | rolagem: viewport 150 linhas, +3 linhas | 25.3 µs | 30.2 µs | 45.0 µs | 2000 |
| C ABI manual | apagar 1 caractere | 83 ns | 84 ns | 2.0 µs | 1000 |
| C ABI manual | evento Rust → Swift (outra thread) | 42 ns | 292 ns | 7.7 µs | 500 |
| UniFFI (registros) | criar documento de 10 MiB | 2.61 ms | 4.59 ms | 4.59 ms | 5 |
| UniFFI (registros) | chamada trivial (média) | 15 ns | | | 1000000 |
| UniFFI (registros) | inserir 1 caractere | 166 ns | 167 ns | 51.4 µs | 2000 |
| UniFFI (registros) | tecla: inserir + viewport 60 linhas | 89.7 µs | 126.5 µs | 235.7 µs | 2000 |
| UniFFI (registros) | viewport 150 linhas | 192.1 µs | 265.9 µs | 310.0 µs | 2000 |
| UniFFI (registros) | rolagem: viewport 150 linhas, +3 linhas | 189.9 µs | 249.5 µs | 442.0 µs | 2000 |
| UniFFI (registros) | apagar 1 caractere | 83 ns | 125 ns | 2.7 µs | 1000 |
| UniFFI (registros) | evento Rust → Swift (outra thread) | 500 ns | 750 ns | 6.7 µs | 500 |
| UniFFI (bytes empacotados) | criar documento de 10 MiB | 2.49 ms | 3.96 ms | 3.96 ms | 5 |
| UniFFI (bytes empacotados) | chamada trivial (média) | 14 ns | | | 1000000 |
| UniFFI (bytes empacotados) | inserir 1 caractere | 167 ns | 209 ns | 11.6 µs | 2000 |
| UniFFI (bytes empacotados) | tecla: inserir + viewport 60 linhas | 28.8 µs | 45.1 µs | 114.4 µs | 2000 |
| UniFFI (bytes empacotados) | viewport 150 linhas | 34.0 µs | 52.2 µs | 82.9 µs | 2000 |
| UniFFI (bytes empacotados) | rolagem: viewport 150 linhas, +3 linhas | 33.8 µs | 49.8 µs | 82.7 µs | 2000 |
| UniFFI (bytes empacotados) | apagar 1 caractere | 83 ns | 125 ns | 2.6 µs | 1000 |
| UniFFI (bytes empacotados) | evento Rust → Swift (outra thread) | 417 ns | 792 ns | 3.1 µs | 500 |
| swift-bridge | criar documento de 10 MiB | 4.37 ms | 5.78 ms | 5.78 ms | 5 |
| swift-bridge | chamada trivial (média) | 1 ns | | | 1000000 |
| swift-bridge | inserir 1 caractere | 125 ns | 167 ns | 52.8 µs | 2000 |
| swift-bridge | tecla: inserir + viewport 60 linhas | 22.3 µs | 32.5 µs | 720.2 µs | 2000 |
| swift-bridge | viewport 150 linhas | 26.0 µs | 35.4 µs | 56.4 µs | 2000 |
| swift-bridge | rolagem: viewport 150 linhas, +3 linhas | 25.7 µs | 34.7 µs | 43.3 µs | 2000 |
| swift-bridge | apagar 1 caractere | 83 ns | 84 ns | 2.3 µs | 1000 |
| swift-bridge | evento Rust → Swift (outra thread) | 83 ns | 125 ns | 1.5 µs | 500 |

## Execução 3

| Fronteira | Cenário | p50 | p99 | máx | amostras |
| --- | --- | --- | --- | --- | --- |
| Rust puro (sem fronteira) | tecla: inserir + viewport 60 linhas | 15.8 µs | 20.6 µs | 125.4 µs | 2000 |
| Rust puro (sem fronteira) | viewport 150 linhas | 17.4 µs | 23.3 µs | 32.0 µs | 2000 |
| C ABI manual | criar documento de 10 MiB | 4.95 ms | 5.96 ms | 5.96 ms | 5 |
| C ABI manual | chamada trivial (média) | 1 ns | | | 1000000 |
| C ABI manual | inserir 1 caractere | 84 ns | 125 ns | 59.4 µs | 2000 |
| C ABI manual | tecla: inserir + viewport 60 linhas | 22.7 µs | 28.8 µs | 82.1 µs | 2000 |
| C ABI manual | viewport 150 linhas | 25.7 µs | 29.0 µs | 48.2 µs | 2000 |
| C ABI manual | rolagem: viewport 150 linhas, +3 linhas | 25.7 µs | 30.5 µs | 51.2 µs | 2000 |
| C ABI manual | apagar 1 caractere | 83 ns | 84 ns | 5.4 µs | 1000 |
| C ABI manual | evento Rust → Swift (outra thread) | 83 ns | 125 ns | 334 ns | 500 |
| UniFFI (registros) | criar documento de 10 MiB | 2.80 ms | 5.41 ms | 5.41 ms | 5 |
| UniFFI (registros) | chamada trivial (média) | 16 ns | | | 1000000 |
| UniFFI (registros) | inserir 1 caractere | 167 ns | 209 ns | 59.2 µs | 2000 |
| UniFFI (registros) | tecla: inserir + viewport 60 linhas | 93.3 µs | 265.4 µs | 13.52 ms | 2000 |
| UniFFI (registros) | viewport 150 linhas | 185.1 µs | 209.5 µs | 221.8 µs | 2000 |
| UniFFI (registros) | rolagem: viewport 150 linhas, +3 linhas | 184.9 µs | 208.2 µs | 237.5 µs | 2000 |
| UniFFI (registros) | apagar 1 caractere | 83 ns | 125 ns | 4.3 µs | 1000 |
| UniFFI (registros) | evento Rust → Swift (outra thread) | 417 ns | 1.1 µs | 12.4 µs | 500 |
| UniFFI (bytes empacotados) | criar documento de 10 MiB | 2.38 ms | 3.79 ms | 3.79 ms | 5 |
| UniFFI (bytes empacotados) | chamada trivial (média) | 14 ns | | | 1000000 |
| UniFFI (bytes empacotados) | inserir 1 caractere | 166 ns | 208 ns | 9.9 µs | 2000 |
| UniFFI (bytes empacotados) | tecla: inserir + viewport 60 linhas | 27.6 µs | 36.0 µs | 58.2 µs | 2000 |
| UniFFI (bytes empacotados) | viewport 150 linhas | 33.8 µs | 40.0 µs | 67.6 µs | 2000 |
| UniFFI (bytes empacotados) | rolagem: viewport 150 linhas, +3 linhas | 33.8 µs | 42.4 µs | 135.6 µs | 2000 |
| UniFFI (bytes empacotados) | apagar 1 caractere | 83 ns | 125 ns | 2.9 µs | 1000 |
| UniFFI (bytes empacotados) | evento Rust → Swift (outra thread) | 458 ns | 667 ns | 1.2 µs | 500 |
| swift-bridge | criar documento de 10 MiB | 4.35 ms | 5.31 ms | 5.31 ms | 5 |
| swift-bridge | chamada trivial (média) | 1 ns | | | 1000000 |
| swift-bridge | inserir 1 caractere | 125 ns | 125 ns | 51.6 µs | 2000 |
| swift-bridge | tecla: inserir + viewport 60 linhas | 25.0 µs | 53.5 µs | 956.2 µs | 2000 |
| swift-bridge | viewport 150 linhas | 25.9 µs | 33.0 µs | 56.8 µs | 2000 |
| swift-bridge | rolagem: viewport 150 linhas, +3 linhas | 25.7 µs | 31.2 µs | 59.6 µs | 2000 |
| swift-bridge | apagar 1 caractere | 83 ns | 84 ns | 2.0 µs | 1000 |
| swift-bridge | evento Rust → Swift (outra thread) | 83 ns | 125 ns | 292 ns | 500 |
