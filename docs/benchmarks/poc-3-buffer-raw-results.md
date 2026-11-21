# PoC-3 — Resultados brutos

Mac mini M1, 8 GB, macOS 26.7.3, `cargo bench` (perfil release), execução única em 2026-11-21. Relatório: [poc-3-buffer.md](poc-3-buffer.md).

## 1 MiB

| Implementação | Tamanho | Cenário | p50 | p99 | máx | amostras |
| --- | --- | --- | --- | --- | --- | --- |
| ropey | 1 MiB | carregar documento | 240.7 µs | 307.2 µs | 307.2 µs | 3 |
| ropey | 1 MiB | memória após carregar | 1.13× o texto | | | |
| ropey | 1 MiB | digitar 1 caractere | 125 ns | 209 ns | 4.8 µs | 1000 |
| ropey | 1 MiB | digitar 1 caractere + snapshot | 417 ns | 500 ns | 2.1 µs | 1000 |
| ropey | 1 MiB | edição aleatória | 583 ns | 1.8 µs | 2.5 µs | 1000 |
| ropey | 1 MiB | memória extra após 1.000 edições | 0.40 MiB | | | |
| ropey | 1 MiB | edição alternando 10%↔90% | 125 ns | 209 ns | 542 ns | 200 |
| ropey | 1 MiB | 1 tecla com 1.000 cursores | 201.2 µs | 411.9 µs | 411.9 µs | 10 |
| ropey | 1 MiB | linha → byte | 167 ns | 209 ns | 250 ns | 200 |
| ropey | 1 MiB | byte → linha | 83 ns | 125 ns | 125 ns | 200 |
| ropey | 1 MiB | byte → UTF-16 (absoluto) | 208 ns | 250 ns | 292 ns | 200 |
| ropey | 1 MiB | UTF-16 → byte (absoluto) | 291 ns | 583 ns | 750 ns | 200 |
| ropey | 1 MiB | ler viewport de 60 linhas | 1.3 µs | 3.9 µs | 12.7 µs | 200 |
| crop | 1 MiB | carregar documento | 136.2 µs | 233.3 µs | 233.3 µs | 3 |
| crop | 1 MiB | memória após carregar | 1.05× o texto | | | |
| crop | 1 MiB | digitar 1 caractere | 42 ns | 84 ns | 6.5 µs | 1000 |
| crop | 1 MiB | digitar 1 caractere + snapshot | 208 ns | 292 ns | 1.3 µs | 1000 |
| crop | 1 MiB | edição aleatória | 459 ns | 2.0 µs | 6.1 µs | 1000 |
| crop | 1 MiB | memória extra após 1.000 edições | 0.58 MiB | | | |
| crop | 1 MiB | edição alternando 10%↔90% | 42 ns | 167 ns | 1.3 µs | 200 |
| crop | 1 MiB | 1 tecla com 1.000 cursores | 68.0 µs | 392.9 µs | 392.9 µs | 10 |
| crop | 1 MiB | linha → byte | 208 ns | 500 ns | 583 ns | 200 |
| crop | 1 MiB | byte → linha | 125 ns | 167 ns | 209 ns | 200 |
| crop | 1 MiB | byte → UTF-16 (absoluto) | 125 ns | 167 ns | 208 ns | 200 |
| crop | 1 MiB | UTF-16 → byte (absoluto) | 166 ns | 292 ns | 417 ns | 200 |
| crop | 1 MiB | ler viewport de 60 linhas | 1.2 µs | 6.0 µs | 8.8 µs | 200 |
| piece table | 1 MiB | carregar documento | 856.4 µs | 1.03 ms | 1.03 ms | 3 |
| piece table | 1 MiB | memória após carregar | 1.25× o texto | | | |
| piece table | 1 MiB | digitar 1 caractere | 166 ns | 292 ns | 958 ns | 1000 |
| piece table | 1 MiB | digitar 1 caractere + snapshot | 375 ns | 1.5 µs | 4.5 µs | 1000 |
| piece table | 1 MiB | edição aleatória | 4.6 µs | 9.7 µs | 15.8 µs | 1000 |
| piece table | 1 MiB | memória extra após 1.000 edições | 0.10 MiB | | | |
| piece table | 1 MiB | edição alternando 10%↔90% | 167 ns | 459 ns | 2.1 µs | 200 |
| piece table | 1 MiB | 1 tecla com 1.000 cursores | 6.26 ms | 9.86 ms | 9.86 ms | 10 |
| piece table | 1 MiB | linha → byte | 750 ns | 1.5 µs | 6.1 µs | 200 |
| piece table | 1 MiB | byte → linha | 375 ns | 791 ns | 875 ns | 200 |
| piece table | 1 MiB | byte → UTF-16 (absoluto) | 1.6 µs | 2.8 µs | 2.9 µs | 200 |
| piece table | 1 MiB | UTF-16 → byte (absoluto) | 2.0 µs | 3.5 µs | 4.2 µs | 200 |
| piece table | 1 MiB | ler viewport de 60 linhas | 1.8 µs | 6.0 µs | 8.9 µs | 200 |
| gap buffer | 1 MiB | carregar documento | 484.2 µs | 507.8 µs | 507.8 µs | 3 |
| gap buffer | 1 MiB | memória após carregar | 1.25× o texto | | | |
| gap buffer | 1 MiB | digitar 1 caractere | 41 ns | 1.2 µs | 11.5 µs | 1000 |
| gap buffer | 1 MiB | digitar 1 caractere + snapshot | 331.5 µs | 381.4 µs | 434.5 µs | 1000 |
| gap buffer | 1 MiB | edição aleatória | 8.0 µs | 22.4 µs | 40.8 µs | 1000 |
| gap buffer | 1 MiB | memória extra após 1.000 edições | 0.02 MiB | | | |
| gap buffer | 1 MiB | edição alternando 10%↔90% | 19.4 µs | 23.5 µs | 27.1 µs | 200 |
| gap buffer | 1 MiB | 1 tecla com 1.000 cursores | 87.0 µs | 210.6 µs | 210.6 µs | 10 |
| gap buffer | 1 MiB | linha → byte | 42 ns | 84 ns | 250 ns | 200 |
| gap buffer | 1 MiB | byte → linha | 41 ns | 42 ns | 42 ns | 200 |
| gap buffer | 1 MiB | byte → UTF-16 (absoluto) | 133.8 µs | 274.8 µs | 279.0 µs | 200 |
| gap buffer | 1 MiB | UTF-16 → byte (absoluto) | 1.05 ms | 5.28 ms | 12.18 ms | 200 |
| gap buffer | 1 MiB | ler viewport de 60 linhas | 1.2 µs | 5.2 µs | 10.8 µs | 200 |

## 100 MiB

| Implementação | Tamanho | Cenário | p50 | p99 | máx | amostras |
| --- | --- | --- | --- | --- | --- | --- |
| ropey | 100 MiB | carregar documento | 29.63 ms | 39.27 ms | 39.27 ms | 3 |
| ropey | 100 MiB | memória após carregar | 1.14× o texto | | | |
| ropey | 100 MiB | digitar 1 caractere | 167 ns | 209 ns | 12.3 µs | 1000 |
| ropey | 100 MiB | digitar 1 caractere + snapshot | 542 ns | 667 ns | 7.8 µs | 1000 |
| ropey | 100 MiB | edição aleatória | 1.0 µs | 5.0 µs | 11.7 µs | 1000 |
| ropey | 100 MiB | memória extra após 1.000 edições | 0.63 MiB | | | |
| ropey | 100 MiB | edição alternando 10%↔90% | 125 ns | 333 ns | 6.1 µs | 200 |
| ropey | 100 MiB | 1 tecla com 1.000 cursores | 307.1 µs | 571.4 µs | 571.4 µs | 10 |
| ropey | 100 MiB | linha → byte | 250 ns | 666 ns | 1.2 µs | 200 |
| ropey | 100 MiB | byte → linha | 125 ns | 208 ns | 500 ns | 200 |
| ropey | 100 MiB | byte → UTF-16 (absoluto) | 250 ns | 292 ns | 417 ns | 200 |
| ropey | 100 MiB | UTF-16 → byte (absoluto) | 459 ns | 1.2 µs | 1.7 µs | 200 |
| ropey | 100 MiB | ler viewport de 60 linhas | 1.6 µs | 5.6 µs | 6.4 µs | 200 |
| crop | 100 MiB | carregar documento | 13.49 ms | 26.20 ms | 26.20 ms | 3 |
| crop | 100 MiB | memória após carregar | 1.05× o texto | | | |
| crop | 100 MiB | digitar 1 caractere | 42 ns | 84 ns | 10.9 µs | 1000 |
| crop | 100 MiB | digitar 1 caractere + snapshot | 250 ns | 375 ns | 7.8 µs | 1000 |
| crop | 100 MiB | edição aleatória | 1.0 µs | 2.9 µs | 10.5 µs | 1000 |
| crop | 100 MiB | memória extra após 1.000 edições | 1.43 MiB | | | |
| crop | 100 MiB | edição alternando 10%↔90% | 83 ns | 750 ns | 13.0 µs | 200 |
| crop | 100 MiB | 1 tecla com 1.000 cursores | 116.6 µs | 944.7 µs | 944.7 µs | 10 |
| crop | 100 MiB | linha → byte | 291 ns | 500 ns | 625 ns | 200 |
| crop | 100 MiB | byte → linha | 167 ns | 250 ns | 250 ns | 200 |
| crop | 100 MiB | byte → UTF-16 (absoluto) | 166 ns | 250 ns | 250 ns | 200 |
| crop | 100 MiB | UTF-16 → byte (absoluto) | 292 ns | 791 ns | 1.2 µs | 200 |
| crop | 100 MiB | ler viewport de 60 linhas | 1.3 µs | 4.8 µs | 5.8 µs | 200 |
| piece table | 100 MiB | carregar documento | 84.64 ms | 114.48 ms | 114.48 ms | 3 |
| piece table | 100 MiB | memória após carregar | 1.16× o texto | | | |
| piece table | 100 MiB | digitar 1 caractere | 166 ns | 292 ns | 9.7 µs | 1000 |
| piece table | 100 MiB | digitar 1 caractere + snapshot | 375 ns | 2.5 µs | 139.3 µs | 1000 |
| piece table | 100 MiB | edição aleatória | 6.0 µs | 11.3 µs | 18.6 µs | 1000 |
| piece table | 100 MiB | memória extra após 1.000 edições | 0.10 MiB | | | |
| piece table | 100 MiB | edição alternando 10%↔90% | 167 ns | 3.2 µs | 6.4 µs | 200 |
| piece table | 100 MiB | 1 tecla com 1.000 cursores | 6.27 ms | 9.91 ms | 9.91 ms | 10 |
| piece table | 100 MiB | linha → byte | 1.3 µs | 8.4 µs | 10.6 µs | 200 |
| piece table | 100 MiB | byte → linha | 459 ns | 834 ns | 875 ns | 200 |
| piece table | 100 MiB | byte → UTF-16 (absoluto) | 1.9 µs | 3.3 µs | 37.2 µs | 200 |
| piece table | 100 MiB | UTF-16 → byte (absoluto) | 2.7 µs | 4.8 µs | 6.9 µs | 200 |
| piece table | 100 MiB | ler viewport de 60 linhas | 2.1 µs | 3.8 µs | 6.8 µs | 200 |
| gap buffer | 100 MiB | carregar documento | 53.77 ms | 55.27 ms | 55.27 ms | 3 |
| gap buffer | 100 MiB | memória após carregar | 1.16× o texto | | | |
| gap buffer | 100 MiB | digitar 1 caractere | 41 ns | 165.8 µs | 1.78 ms | 1000 |
| gap buffer | 100 MiB | digitar 1 caractere + snapshot | 37.84 ms | 54.27 ms | 54.73 ms | 104 |
| gap buffer | 100 MiB | edição aleatória | 1.67 ms | 6.50 ms | 32.06 ms | 1000 |
| gap buffer | 100 MiB | memória extra após 1.000 edições | 0.02 MiB | | | |
| gap buffer | 100 MiB | edição alternando 10%↔90% | 3.38 ms | 4.49 ms | 4.52 ms | 200 |
| gap buffer | 100 MiB | 1 tecla com 1.000 cursores | 9.33 ms | 11.32 ms | 11.32 ms | 10 |
| gap buffer | 100 MiB | linha → byte | 708 ns | 1.3 µs | 1.8 µs | 200 |
| gap buffer | 100 MiB | byte → linha | 83 ns | 125 ns | 125 ns | 200 |
| gap buffer | 100 MiB | byte → UTF-16 (absoluto) | 13.83 ms | 27.74 ms | 27.98 ms | 200 |
| gap buffer | 100 MiB | UTF-16 → byte (absoluto) | 103.17 ms | 206.80 ms | 206.80 ms | 39 |
| gap buffer | 100 MiB | ler viewport de 60 linhas | 2.3 µs | 6.7 µs | 11.3 µs | 200 |
