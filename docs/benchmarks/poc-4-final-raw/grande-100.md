# PoC-4 — resultados brutos do harness

Documento grande: 100 MiB (Rust). Orçamento de tempo por cenário: 6 s.

> Memória — início da seção grande: pressão 1 (normal); swap total = 3072.00M  used = 1813.12M  free = 1258.88M  (encrypted); RSS do processo 7 MiB; árvores Tree-sitter vivas 0 MiB

### C4.4 — Parse inicial (tempo e memória da árvore)

| Linguagem | Documento | p50 | p95 | p99 | máx | amostras | memória da árvore | × o texto | trechos injetados |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| rust | 100 MiB | 12628.84 ms | 12628.84 ms | 12628.84 ms | 12628.84 ms | 1 | 4206.2 MiB | 42.1× | 0 |

### C4.1 / C4.2 / C4.3 — Edição sequencial: custo na thread principal e latência até os estilos

| Linguagem | Documento | Cenário | p50 | p95 | p99 | máx | amostras |
| --- | --- | --- | --- | --- | --- | --- | --- |
| rust | 100 MiB | digitar com pares automáticos: thread principal (C4.1) | 166.2 µs | 166.2 µs | 166.2 µs | 166.2 µs | 2 |
| rust | 100 MiB | digitar com pares automáticos: edição → estilos (C4.2/C4.3) | 3526.97 ms | 3526.97 ms | 3526.97 ms | 3526.97 ms | 2 |
| rust | 100 MiB | digitar com pares automáticos: └ reparse incremental | 2293.78 ms | 2293.78 ms | 2293.78 ms | 2293.78 ms | 2 |
| rust | 100 MiB | digitar com pares automáticos: └ consulta do viewport | 2.90 ms | 2.90 ms | 2.90 ms | 2.90 ms | 2 |
| rust | 100 MiB | digitar sem pares automáticos: thread principal (C4.1) | 52.7 µs | 52.7 µs | 52.7 µs | 52.7 µs | 2 |
| rust | 100 MiB | digitar sem pares automáticos: edição → estilos (C4.2/C4.3) | 3595.12 ms | 3595.12 ms | 3595.12 ms | 3595.12 ms | 2 |
| rust | 100 MiB | digitar sem pares automáticos: └ reparse incremental | 2420.30 ms | 2420.30 ms | 2420.30 ms | 2420.30 ms | 2 |
| rust | 100 MiB | digitar sem pares automáticos: └ consulta do viewport | 3.38 ms | 3.38 ms | 3.38 ms | 3.38 ms | 2 |
| rust | 100 MiB | apagar (backspace): thread principal (C4.1) | 24.2 µs | 24.2 µs | 24.2 µs | 24.2 µs | 2 |
| rust | 100 MiB | apagar (backspace): edição → estilos (C4.2/C4.3) | 3342.52 ms | 3342.52 ms | 3342.52 ms | 3342.52 ms | 2 |
| rust | 100 MiB | apagar (backspace): └ reparse incremental | 2201.80 ms | 2201.80 ms | 2201.80 ms | 2201.80 ms | 2 |
| rust | 100 MiB | apagar (backspace): └ consulta do viewport | 2.99 ms | 2.99 ms | 2.99 ms | 2.99 ms | 2 |
| rust | 100 MiB | colar 10 linhas / desfazer: thread principal (C4.1) | 34.6 µs | 34.6 µs | 34.6 µs | 34.6 µs | 2 |
| rust | 100 MiB | colar 10 linhas / desfazer: edição → estilos (C4.2/C4.3) | 3441.77 ms | 3441.77 ms | 3441.77 ms | 3441.77 ms | 2 |
| rust | 100 MiB | colar 10 linhas / desfazer: └ reparse incremental | 2257.30 ms | 2257.30 ms | 2257.30 ms | 2257.30 ms | 2 |
| rust | 100 MiB | colar 10 linhas / desfazer: └ consulta do viewport | 672.8 µs | 672.8 µs | 672.8 µs | 672.8 µs | 2 |

### Pior caso — edições que mudam a interpretação do resto do documento

| Linguagem | Documento | Cenário | p50 | p95 | p99 | máx | amostras |
| --- | --- | --- | --- | --- | --- | --- | --- |
| rust | 100 MiB | abrir comentário de bloco `/*` no início: edição → estilos | 3830.86 ms | 3830.86 ms | 3830.86 ms | 3830.86 ms | 2 |
| rust | 100 MiB | abrir comentário de bloco `/*`: desfazer → estilos | 13787.49 ms | 13787.49 ms | 13787.49 ms | 13787.49 ms | 2 |
| rust | 100 MiB | abrir string `"` no início: edição → estilos | 3751.49 ms | 3751.49 ms | 3751.49 ms | 3751.49 ms | 2 |
| rust | 100 MiB | abrir string `"`: desfazer → estilos | 3487.44 ms | 3487.44 ms | 3487.44 ms | 3487.44 ms | 2 |

### Rolagem — nova consulta de viewport, sem reparse

| Linguagem | Documento | Cenário | p50 | p95 | p99 | máx | amostras |
| --- | --- | --- | --- | --- | --- | --- | --- |
| rust | 100 MiB | rolar → estilos do novo viewport | 281.2 µs | 489.3 µs | 1.80 ms | 4.33 ms | 200 |
| rust | 100 MiB | └ consulta do viewport | 274.6 µs | 460.9 µs | 1.78 ms | 4.32 ms | 200 |

### Digitação contínua em ritmo fixo — documento grande

| Linguagem | Documento | Cenário | p50 | p95 | p99 | máx | amostras |
| --- | --- | --- | --- | --- | --- | --- | --- |
| rust | 100 MiB (1 tecla a cada 30 ms) | cancelar sempre: tecla → estilos que a incluem (2 resultados, 149 cancelados) | 5924.64 ms | 7935.09 ms | 8114.08 ms | 8146.54 ms | 150 |
| rust | 100 MiB (1 tecla a cada 30 ms) | cancelar sempre: thread principal por tecla (C4.1) | 4.3 µs | 13.8 µs | 212.6 µs | 3.33 ms | 150 |
| rust | 100 MiB (1 tecla a cada 30 ms) | cancelar sempre: spans do quadro (deslocar + recortar) | 41.5 µs | 74.5 µs | 165.3 µs | 8.50 ms | 592 |
| rust | 100 MiB (1 tecla a cada 30 ms) | anti-inanição (padrão): tecla → estilos que a incluem (4 resultados, 4 cancelados) | 8222.14 ms | 10229.88 ms | 10412.13 ms | 10441.59 ms | 150 |
| rust | 100 MiB (1 tecla a cada 30 ms) | anti-inanição (padrão): thread principal por tecla (C4.1) | 6.3 µs | 18.9 µs | 688.1 µs | 773.1 µs | 150 |
| rust | 100 MiB (1 tecla a cada 30 ms) | anti-inanição (padrão): spans do quadro (deslocar + recortar) | 44.8 µs | 80.5 µs | 115.5 µs | 2.83 ms | 601 |

> Memória — fim: pressão 1 (normal); swap total = 4096.00M  used = 3029.06M  free = 1066.94M  (encrypted); RSS do processo 2392 MiB; árvores Tree-sitter vivas 0 MiB
