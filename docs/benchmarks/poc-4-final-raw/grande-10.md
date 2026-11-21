# PoC-4 — resultados brutos do harness

Documento grande: 10 MiB (Rust). Orçamento de tempo por cenário: 6 s.

> Memória — início da seção grande: pressão 1 (normal); swap total = 3072.00M  used = 1813.12M  free = 1258.88M  (encrypted); RSS do processo 7 MiB; árvores Tree-sitter vivas 0 MiB

### C4.4 — Parse inicial (tempo e memória da árvore)

| Linguagem | Documento | p50 | p95 | p99 | máx | amostras | memória da árvore | × o texto | trechos injetados |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| rust | 10 MiB | 1034.99 ms | 1276.50 ms | 1276.50 ms | 1276.50 ms | 5 | 423.2 MiB | 42.3× | 0 |

### C4.1 / C4.2 / C4.3 — Edição sequencial: custo na thread principal e latência até os estilos

| Linguagem | Documento | Cenário | p50 | p95 | p99 | máx | amostras |
| --- | --- | --- | --- | --- | --- | --- | --- |
| rust | 10 MiB | digitar com pares automáticos: thread principal (C4.1) | 4.2 µs | 7.8 µs | 22.4 µs | 167.7 µs | 142 |
| rust | 10 MiB | digitar com pares automáticos: edição → estilos (C4.2/C4.3) | 41.72 ms | 52.62 ms | 81.06 ms | 90.73 ms | 142 |
| rust | 10 MiB | digitar com pares automáticos: └ reparse incremental | 39.14 ms | 45.43 ms | 76.53 ms | 84.16 ms | 142 |
| rust | 10 MiB | digitar com pares automáticos: └ consulta do viewport | 270.2 µs | 323.2 µs | 359.4 µs | 365.9 µs | 142 |
| rust | 10 MiB | digitar sem pares automáticos: thread principal (C4.1) | 3.9 µs | 7.3 µs | 13.5 µs | 16.8 µs | 126 |
| rust | 10 MiB | digitar sem pares automáticos: edição → estilos (C4.2/C4.3) | 44.82 ms | 96.49 ms | 138.20 ms | 138.22 ms | 126 |
| rust | 10 MiB | digitar sem pares automáticos: └ reparse incremental | 41.39 ms | 92.25 ms | 119.27 ms | 122.40 ms | 126 |
| rust | 10 MiB | digitar sem pares automáticos: └ consulta do viewport | 271.3 µs | 328.8 µs | 374.3 µs | 880.2 µs | 126 |
| rust | 10 MiB | apagar (backspace): thread principal (C4.1) | 4.0 µs | 7.2 µs | 10.5 µs | 30.9 µs | 63 |
| rust | 10 MiB | apagar (backspace): edição → estilos (C4.2/C4.3) | 45.09 ms | 145.61 ms | 766.64 ms | 1124.97 ms | 63 |
| rust | 10 MiB | apagar (backspace): └ reparse incremental | 42.38 ms | 124.17 ms | 641.32 ms | 1054.99 ms | 63 |
| rust | 10 MiB | apagar (backspace): └ consulta do viewport | 267.1 µs | 386.2 µs | 392.4 µs | 469.4 µs | 63 |
| rust | 10 MiB | colar 10 linhas / desfazer: thread principal (C4.1) | 8.0 µs | 11.8 µs | 17.9 µs | 19.7 µs | 149 |
| rust | 10 MiB | colar 10 linhas / desfazer: edição → estilos (C4.2/C4.3) | 40.93 ms | 45.72 ms | 77.59 ms | 91.62 ms | 149 |
| rust | 10 MiB | colar 10 linhas / desfazer: └ reparse incremental | 38.77 ms | 42.85 ms | 75.21 ms | 89.56 ms | 149 |
| rust | 10 MiB | colar 10 linhas / desfazer: └ consulta do viewport | 243.0 µs | 294.1 µs | 360.6 µs | 1.83 ms | 149 |

### Pior caso — edições que mudam a interpretação do resto do documento

| Linguagem | Documento | Cenário | p50 | p95 | p99 | máx | amostras |
| --- | --- | --- | --- | --- | --- | --- | --- |
| rust | 10 MiB | abrir comentário de bloco `/*` no início: edição → estilos | 184.74 ms | 225.75 ms | 225.75 ms | 225.75 ms | 10 |
| rust | 10 MiB | abrir comentário de bloco `/*`: desfazer → estilos | 1041.01 ms | 1091.45 ms | 1091.45 ms | 1091.45 ms | 10 |
| rust | 10 MiB | abrir string `"` no início: edição → estilos | 39.27 ms | 45.86 ms | 45.86 ms | 45.86 ms | 10 |
| rust | 10 MiB | abrir string `"`: desfazer → estilos | 47.71 ms | 53.37 ms | 53.37 ms | 53.37 ms | 10 |

### Rolagem — nova consulta de viewport, sem reparse

| Linguagem | Documento | Cenário | p50 | p95 | p99 | máx | amostras |
| --- | --- | --- | --- | --- | --- | --- | --- |
| rust | 10 MiB | rolar → estilos do novo viewport | 213.0 µs | 262.8 µs | 289.9 µs | 297.7 µs | 200 |
| rust | 10 MiB | └ consulta do viewport | 207.8 µs | 249.2 µs | 274.5 µs | 282.7 µs | 200 |

### Digitação contínua em ritmo fixo — documento grande

| Linguagem | Documento | Cenário | p50 | p95 | p99 | máx | amostras |
| --- | --- | --- | --- | --- | --- | --- | --- |
| rust | 10 MiB (1 tecla a cada 30 ms) | cancelar sempre: tecla → estilos que a incluem (2 resultados, 148 cancelados) | 2297.81 ms | 4307.82 ms | 4488.34 ms | 4519.65 ms | 150 |
| rust | 10 MiB (1 tecla a cada 30 ms) | cancelar sempre: thread principal por tecla (C4.1) | 4.5 µs | 10.2 µs | 15.7 µs | 18.2 µs | 150 |
| rust | 10 MiB (1 tecla a cada 30 ms) | cancelar sempre: spans do quadro (deslocar + recortar) | 40.3 µs | 73.0 µs | 77.5 µs | 183.7 µs | 594 |
| rust | 10 MiB (1 tecla a cada 30 ms) | anti-inanição (padrão): tecla → estilos que a incluem (45 resultados, 87 cancelados) | 100.36 ms | 230.88 ms | 290.86 ms | 290.88 ms | 150 |
| rust | 10 MiB (1 tecla a cada 30 ms) | anti-inanição (padrão): thread principal por tecla (C4.1) | 4.4 µs | 7.6 µs | 12.1 µs | 13.2 µs | 150 |
| rust | 10 MiB (1 tecla a cada 30 ms) | anti-inanição (padrão): spans do quadro (deslocar + recortar) | 4.1 µs | 6.5 µs | 8.5 µs | 131.5 µs | 595 |

> Memória — fim: pressão 2 (aviso); swap total = 3072.00M  used = 1813.12M  free = 1258.88M  (encrypted); RSS do processo 473 MiB; árvores Tree-sitter vivas 0 MiB
