# PoC-4 — Resultados brutos (benchmark final)

- **Máquina:** Mac mini M1, 8 GB, macOS 26.7.3, Rust 1.99.1, perfil release (`opt-level 3`, `debug = 1`).
- **Data:** 2026-11-21. **Código medido:** commit `c813410` (branch `claude/poc-4-syntax-3d46c8`).
- **Condições:** PoC-5 parada (nenhum processo dela em execução). Outros apps do usuário abertos (navegador, Claude, VS Code). Thread do harness com QoS *user interactive*; worker com QoS *user initiated*.
- **Como reproduzir:** `poc/syntax/run-final-bench.sh <pasta> pequenos`, `grande-10`, `grande-100`.
- **Arquivos por fase** em [`poc-4-final-raw/`](poc-4-final-raw/): saída do harness (`.md`), memória amostrada a cada 2 s (`-memoria.tsv`: nível de pressão 1 normal / 2 aviso / 4 crítica, swap, % livre, RSS) e `/usr/bin/time -l` (`-time.txt`).
- **Resultados exploratórios** (anteriores, para comparação): [poc-4-syntax-exploratory-results.md](poc-4-syntax-exploratory-results.md).

Observação: a linha "Documento grande: 100 MiB" no topo da fase `pequenos` é só o valor padrão impresso; essa fase não mede o documento grande.

## Estado da memória antes da medição

Coletado antes da fase 1: pressão **2 (aviso)**; swap 1.821 MB usados de 3.072 MB; memória livre 35% (`memory_pressure`); ~1,4 GB em páginas livres + inativas + especulativas; 2,1 GB "wired". No início da fase 1 a pressão já tinha voltado a 1 (normal).

## Resumo de memória por fase

| Fase | Duração | Pico de RSS (`time -l`) | Monitor |
| --- | --- | --- | --- |
| pequenos (1 MiB e linha longa) | 81.49 s | 212 MB | pressão máxima 1; swap usado máximo 1813 MB; menor memória livre 40%; maior RSS amostrado 212 MB; 40 amostras |
| grande-10 (Rust 10 MiB) | 63.86 s | 899 MB | pressão máxima 2; swap usado máximo 1813 MB; menor memória livre 38%; maior RSS amostrado 888 MB; 32 amostras |
| grande-100 (Rust 100 MiB) | 259.06 s | 2572 MB | pressão máxima 2; swap usado máximo 3234 MB; menor memória livre 30%; maior RSS amostrado 2555 MB; 127 amostras |

Na fase de 100 MiB a swap do sistema passou de 1.813 MB para até 3.234 MB usados, e o macOS ampliou o arquivo de swap de 3 para 4 GB. O tempo de sistema foi de 67 s em 259 s, com 29 milhões de *page reclaims*: compressão e paginação de memória. Nenhuma amostra chegou à pressão crítica, então o monitor não interrompeu a fase. As latências de 100 MiB refletem esse estado de memória sob pressão.

## Fase 1 — documentos de 1 MiB e linha de 100 mil caracteres

> Memória — início da seção consultas: pressão 1 (normal); swap total = 3072.00M  used = 1813.12M  free = 1258.88M  (encrypted); RSS do processo 2 MiB; árvores Tree-sitter vivas 0 MiB

### Compilação das consultas de destaque (uma vez por processo)

| Linguagem | Tempo | Padrões | Capturas mapeadas / total |
| --- | --- | --- | --- |
| rust | 27.05 ms | 94 | 21 / 21 |
| typescript | 24.13 ms | 34 | 21 / 22 |
| markdown | 4.46 ms | 11 | 7 / 8 |
| markdown_inline | 2.08 ms | 10 | 7 / 7 |
| swift | 162.62 ms | 70 | 39 / 40 |

> Memória — início da seção parse: pressão 1 (normal); swap total = 3072.00M  used = 1813.12M  free = 1258.88M  (encrypted); RSS do processo 24 MiB; árvores Tree-sitter vivas 0 MiB

### C4.4 — Parse inicial (tempo e memória da árvore)

| Linguagem | Documento | p50 | p95 | p99 | máx | amostras | memória da árvore | × o texto | trechos injetados |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| rust | 1 MiB | 106.28 ms | 176.16 ms | 176.16 ms | 176.16 ms | 5 | 42.6 MiB | 42.6× | 0 |
| typescript | 1 MiB | 98.20 ms | 99.28 ms | 99.28 ms | 99.28 ms | 5 | 37.0 MiB | 36.9× | 0 |
| markdown | 1 MiB | 568.46 ms | 606.09 ms | 606.09 ms | 606.09 ms | 5 | 114.3 MiB | 114.3× | 15792 |
| swift | 1 MiB | 180.16 ms | 195.13 ms | 195.13 ms | 195.13 ms | 5 | 43.8 MiB | 43.7× | 0 |
| typescript | linha de 100 mil caracteres | 16.26 ms | 17.67 ms | 17.67 ms | 17.67 ms | 5 | 7.0 MiB | 73.0× | 0 |

> Memória — início da seção latencia: pressão 1 (normal); swap total = 3072.00M  used = 1813.12M  free = 1258.88M  (encrypted); RSS do processo 136 MiB; árvores Tree-sitter vivas 0 MiB

### C4.1 / C4.2 / C4.3 — Edição sequencial: custo na thread principal e latência até os estilos

| Linguagem | Documento | Cenário | p50 | p95 | p99 | máx | amostras |
| --- | --- | --- | --- | --- | --- | --- | --- |
| rust | 1 MiB | digitar com pares automáticos: thread principal (C4.1) | 1.7 µs | 4.6 µs | 8.2 µs | 27.0 µs | 400 |
| rust | 1 MiB | digitar com pares automáticos: edição → estilos (C4.2/C4.3) | 2.68 ms | 4.17 ms | 4.71 ms | 5.16 ms | 400 |
| rust | 1 MiB | digitar com pares automáticos: └ reparse incremental | 2.31 ms | 3.68 ms | 4.17 ms | 4.69 ms | 400 |
| rust | 1 MiB | digitar com pares automáticos: └ consulta do viewport | 216.7 µs | 272.1 µs | 308.1 µs | 462.6 µs | 400 |
| rust | 1 MiB | digitar sem pares automáticos: thread principal (C4.1) | 2.0 µs | 4.8 µs | 6.7 µs | 22.9 µs | 400 |
| rust | 1 MiB | digitar sem pares automáticos: edição → estilos (C4.2/C4.3) | 2.90 ms | 47.87 ms | 55.89 ms | 236.27 ms | 400 |
| rust | 1 MiB | digitar sem pares automáticos: └ reparse incremental | 2.52 ms | 43.75 ms | 54.72 ms | 233.40 ms | 400 |
| rust | 1 MiB | digitar sem pares automáticos: └ consulta do viewport | 222.0 µs | 294.0 µs | 331.2 µs | 556.8 µs | 400 |
| rust | 1 MiB | apagar (backspace): thread principal (C4.1) | 1.9 µs | 5.2 µs | 6.7 µs | 11.2 µs | 400 |
| rust | 1 MiB | apagar (backspace): edição → estilos (C4.2/C4.3) | 2.98 ms | 12.53 ms | 72.93 ms | 94.76 ms | 400 |
| rust | 1 MiB | apagar (backspace): └ reparse incremental | 2.61 ms | 11.16 ms | 59.07 ms | 87.51 ms | 400 |
| rust | 1 MiB | apagar (backspace): └ consulta do viewport | 197.6 µs | 264.8 µs | 284.7 µs | 368.4 µs | 400 |
| rust | 1 MiB | colar 10 linhas / desfazer: thread principal (C4.1) | 3.8 µs | 7.9 µs | 11.6 µs | 14.4 µs | 400 |
| rust | 1 MiB | colar 10 linhas / desfazer: edição → estilos (C4.2/C4.3) | 2.49 ms | 3.34 ms | 3.94 ms | 4.18 ms | 400 |
| rust | 1 MiB | colar 10 linhas / desfazer: └ reparse incremental | 2.14 ms | 2.96 ms | 3.49 ms | 3.66 ms | 400 |
| rust | 1 MiB | colar 10 linhas / desfazer: └ consulta do viewport | 202.0 µs | 232.0 µs | 259.1 µs | 289.3 µs | 400 |
| typescript | 1 MiB | digitar com pares automáticos: thread principal (C4.1) | 1.3 µs | 3.0 µs | 4.1 µs | 9.7 µs | 400 |
| typescript | 1 MiB | digitar com pares automáticos: edição → estilos (C4.2/C4.3) | 2.15 ms | 3.02 ms | 3.87 ms | 26.32 ms | 400 |
| typescript | 1 MiB | digitar com pares automáticos: └ reparse incremental | 1.73 ms | 2.53 ms | 3.30 ms | 13.28 ms | 400 |
| typescript | 1 MiB | digitar com pares automáticos: └ consulta do viewport | 263.2 µs | 305.0 µs | 328.0 µs | 339.0 µs | 400 |
| typescript | 1 MiB | digitar sem pares automáticos: thread principal (C4.1) | 1.2 µs | 3.5 µs | 5.8 µs | 11.1 µs | 400 |
| typescript | 1 MiB | digitar sem pares automáticos: edição → estilos (C4.2/C4.3) | 2.13 ms | 3.05 ms | 4.05 ms | 7.38 ms | 400 |
| typescript | 1 MiB | digitar sem pares automáticos: └ reparse incremental | 1.72 ms | 2.54 ms | 3.47 ms | 5.68 ms | 400 |
| typescript | 1 MiB | digitar sem pares automáticos: └ consulta do viewport | 264.9 µs | 304.0 µs | 341.4 µs | 819.5 µs | 400 |
| typescript | 1 MiB | apagar (backspace): thread principal (C4.1) | 1.3 µs | 5.9 µs | 8.2 µs | 20.9 µs | 240 |
| typescript | 1 MiB | apagar (backspace): edição → estilos (C4.2/C4.3) | 1.97 ms | 210.36 ms | 221.88 ms | 271.70 ms | 240 |
| typescript | 1 MiB | apagar (backspace): └ reparse incremental | 1.61 ms | 207.14 ms | 218.61 ms | 267.51 ms | 240 |
| typescript | 1 MiB | apagar (backspace): └ consulta do viewport | 225.5 µs | 428.1 µs | 449.9 µs | 475.2 µs | 240 |
| typescript | 1 MiB | colar 10 linhas / desfazer: thread principal (C4.1) | 1.9 µs | 3.0 µs | 5.9 µs | 10.0 µs | 400 |
| typescript | 1 MiB | colar 10 linhas / desfazer: edição → estilos (C4.2/C4.3) | 1.69 ms | 1.73 ms | 1.81 ms | 2.18 ms | 400 |
| typescript | 1 MiB | colar 10 linhas / desfazer: └ reparse incremental | 1.35 ms | 1.38 ms | 1.40 ms | 1.75 ms | 400 |
| typescript | 1 MiB | colar 10 linhas / desfazer: └ consulta do viewport | 221.8 µs | 234.0 µs | 247.0 µs | 284.8 µs | 400 |
| markdown | 1 MiB | digitar com pares automáticos: thread principal (C4.1) | 1.3 µs | 3.2 µs | 6.0 µs | 8.8 µs | 400 |
| markdown | 1 MiB | digitar com pares automáticos: edição → estilos (C4.2/C4.3) | 3.17 ms | 9.91 ms | 18.58 ms | 142.04 ms | 400 |
| markdown | 1 MiB | digitar com pares automáticos: └ reparse incremental | 2.33 ms | 8.53 ms | 16.28 ms | 128.60 ms | 400 |
| markdown | 1 MiB | digitar com pares automáticos: └ injeções | 409.3 µs | 493.1 µs | 534.8 µs | 8.57 ms | 400 |
| markdown | 1 MiB | digitar com pares automáticos: └ consulta do viewport | 177.0 µs | 227.5 µs | 258.6 µs | 282.2 µs | 400 |
| markdown | 1 MiB | digitar sem pares automáticos: thread principal (C4.1) | 1.3 µs | 3.6 µs | 6.9 µs | 19.0 µs | 400 |
| markdown | 1 MiB | digitar sem pares automáticos: edição → estilos (C4.2/C4.3) | 3.20 ms | 9.84 ms | 18.87 ms | 137.86 ms | 400 |
| markdown | 1 MiB | digitar sem pares automáticos: └ reparse incremental | 2.36 ms | 8.44 ms | 16.47 ms | 124.68 ms | 400 |
| markdown | 1 MiB | digitar sem pares automáticos: └ injeções | 413.9 µs | 457.1 µs | 496.4 µs | 578.5 µs | 400 |
| markdown | 1 MiB | digitar sem pares automáticos: └ consulta do viewport | 181.4 µs | 217.0 µs | 251.5 µs | 2.13 ms | 400 |
| markdown | 1 MiB | apagar (backspace): thread principal (C4.1) | 2.1 µs | 5.6 µs | 9.8 µs | 30.6 µs | 400 |
| markdown | 1 MiB | apagar (backspace): edição → estilos (C4.2/C4.3) | 6.78 ms | 14.20 ms | 19.23 ms | 135.35 ms | 400 |
| markdown | 1 MiB | apagar (backspace): └ reparse incremental | 5.67 ms | 11.99 ms | 16.82 ms | 122.29 ms | 400 |
| markdown | 1 MiB | apagar (backspace): └ injeções | 389.9 µs | 642.0 µs | 728.1 µs | 7.05 ms | 400 |
| markdown | 1 MiB | apagar (backspace): └ consulta do viewport | 154.6 µs | 202.4 µs | 224.8 µs | 600.3 µs | 400 |
| markdown | 1 MiB | colar 10 linhas / desfazer: thread principal (C4.1) | 2.7 µs | 7.0 µs | 9.5 µs | 91.7 µs | 400 |
| markdown | 1 MiB | colar 10 linhas / desfazer: edição → estilos (C4.2/C4.3) | 3.18 ms | 9.96 ms | 19.13 ms | 135.16 ms | 400 |
| markdown | 1 MiB | colar 10 linhas / desfazer: └ reparse incremental | 2.50 ms | 8.64 ms | 16.79 ms | 122.20 ms | 400 |
| markdown | 1 MiB | colar 10 linhas / desfazer: └ injeções | 272.2 µs | 302.0 µs | 338.5 µs | 397.0 µs | 400 |
| markdown | 1 MiB | colar 10 linhas / desfazer: └ consulta do viewport | 162.1 µs | 193.8 µs | 243.7 µs | 271.7 µs | 400 |
| swift | 1 MiB | digitar com pares automáticos: thread principal (C4.1) | 1.0 µs | 2.2 µs | 4.8 µs | 14.1 µs | 400 |
| swift | 1 MiB | digitar com pares automáticos: edição → estilos (C4.2/C4.3) | 1.50 ms | 1.94 ms | 2.00 ms | 5.06 ms | 400 |
| swift | 1 MiB | digitar com pares automáticos: └ reparse incremental | 1.18 ms | 1.54 ms | 1.60 ms | 4.52 ms | 400 |
| swift | 1 MiB | digitar com pares automáticos: └ consulta do viewport | 210.9 µs | 254.8 µs | 275.7 µs | 293.4 µs | 400 |
| swift | 1 MiB | digitar sem pares automáticos: thread principal (C4.1) | 958 ns | 2.9 µs | 4.0 µs | 13.8 µs | 400 |
| swift | 1 MiB | digitar sem pares automáticos: edição → estilos (C4.2/C4.3) | 1.51 ms | 1.86 ms | 2.36 ms | 4.98 ms | 400 |
| swift | 1 MiB | digitar sem pares automáticos: └ reparse incremental | 1.20 ms | 1.54 ms | 1.97 ms | 4.47 ms | 400 |
| swift | 1 MiB | digitar sem pares automáticos: └ consulta do viewport | 205.5 µs | 235.3 µs | 278.9 µs | 434.2 µs | 400 |
| swift | 1 MiB | apagar (backspace): thread principal (C4.1) | 1.3 µs | 4.0 µs | 5.8 µs | 13.7 µs | 400 |
| swift | 1 MiB | apagar (backspace): edição → estilos (C4.2/C4.3) | 1.65 ms | 38.07 ms | 238.19 ms | 344.13 ms | 400 |
| swift | 1 MiB | apagar (backspace): └ reparse incremental | 1.35 ms | 34.29 ms | 223.06 ms | 338.27 ms | 400 |
| swift | 1 MiB | apagar (backspace): └ consulta do viewport | 177.4 µs | 921.2 µs | 12.05 ms | 18.09 ms | 400 |
| swift | 1 MiB | colar 10 linhas / desfazer: thread principal (C4.1) | 1.1 µs | 2.0 µs | 4.2 µs | 9.2 µs | 400 |
| swift | 1 MiB | colar 10 linhas / desfazer: edição → estilos (C4.2/C4.3) | 1.30 ms | 1.34 ms | 1.37 ms | 4.83 ms | 400 |
| swift | 1 MiB | colar 10 linhas / desfazer: └ reparse incremental | 1.03 ms | 1.05 ms | 1.07 ms | 4.31 ms | 400 |
| swift | 1 MiB | colar 10 linhas / desfazer: └ consulta do viewport | 179.8 µs | 191.3 µs | 202.6 µs | 246.2 µs | 400 |
| typescript | linha de 100 mil caracteres | digitar com pares automáticos: thread principal (C4.1) | 834 ns | 2.6 µs | 5.6 µs | 12.8 µs | 400 |
| typescript | linha de 100 mil caracteres | digitar com pares automáticos: edição → estilos (C4.2/C4.3) | 4.00 ms | 4.89 ms | 5.86 ms | 36.23 ms | 400 |
| typescript | linha de 100 mil caracteres | digitar com pares automáticos: └ reparse incremental | 2.24 ms | 3.01 ms | 3.93 ms | 6.69 ms | 400 |
| typescript | linha de 100 mil caracteres | digitar com pares automáticos: └ consulta do viewport | 1.56 ms | 1.69 ms | 1.89 ms | 21.52 ms | 400 |
| typescript | linha de 100 mil caracteres | digitar sem pares automáticos: thread principal (C4.1) | 1.0 µs | 3.5 µs | 4.8 µs | 7.1 µs | 400 |
| typescript | linha de 100 mil caracteres | digitar sem pares automáticos: edição → estilos (C4.2/C4.3) | 4.35 ms | 6.22 ms | 8.79 ms | 9.67 ms | 400 |
| typescript | linha de 100 mil caracteres | digitar sem pares automáticos: └ reparse incremental | 2.55 ms | 4.21 ms | 6.57 ms | 7.22 ms | 400 |
| typescript | linha de 100 mil caracteres | digitar sem pares automáticos: └ consulta do viewport | 1.57 ms | 1.70 ms | 1.85 ms | 1.93 ms | 400 |
| typescript | linha de 100 mil caracteres | apagar (backspace): thread principal (C4.1) | 959 ns | 3.2 µs | 5.1 µs | 10.8 µs | 400 |
| typescript | linha de 100 mil caracteres | apagar (backspace): edição → estilos (C4.2/C4.3) | 4.29 ms | 7.20 ms | 8.88 ms | 48.75 ms | 400 |
| typescript | linha de 100 mil caracteres | apagar (backspace): └ reparse incremental | 2.55 ms | 5.17 ms | 6.47 ms | 16.35 ms | 400 |
| typescript | linha de 100 mil caracteres | apagar (backspace): └ consulta do viewport | 1.51 ms | 1.61 ms | 1.76 ms | 16.66 ms | 400 |
| typescript | linha de 100 mil caracteres | colar 10 linhas / desfazer: thread principal (C4.1) | 1.0 µs | 1.7 µs | 3.0 µs | 4.3 µs | 400 |
| typescript | linha de 100 mil caracteres | colar 10 linhas / desfazer: edição → estilos (C4.2/C4.3) | 1.58 ms | 1.62 ms | 1.64 ms | 1.73 ms | 400 |
| typescript | linha de 100 mil caracteres | colar 10 linhas / desfazer: └ reparse incremental | 22.8 µs | 24.8 µs | 29.9 µs | 50.5 µs | 400 |
| typescript | linha de 100 mil caracteres | colar 10 linhas / desfazer: └ consulta do viewport | 1.55 ms | 1.59 ms | 1.60 ms | 1.67 ms | 400 |

> Memória — início da seção piorcaso: pressão 1 (normal); swap total = 3072.00M  used = 1813.12M  free = 1258.88M  (encrypted); RSS do processo 190 MiB; árvores Tree-sitter vivas 0 MiB

### Pior caso — edições que mudam a interpretação do resto do documento

| Linguagem | Documento | Cenário | p50 | p95 | p99 | máx | amostras |
| --- | --- | --- | --- | --- | --- | --- | --- |
| rust | 1 MiB | abrir comentário de bloco `/*` no início: edição → estilos | 18.38 ms | 18.66 ms | 18.66 ms | 18.66 ms | 10 |
| rust | 1 MiB | abrir comentário de bloco `/*`: desfazer → estilos | 103.05 ms | 153.97 ms | 153.97 ms | 153.97 ms | 10 |
| rust | 1 MiB | abrir string `"` no início: edição → estilos | 2.36 ms | 3.62 ms | 3.62 ms | 3.62 ms | 10 |
| rust | 1 MiB | abrir string `"`: desfazer → estilos | 2.48 ms | 2.60 ms | 2.60 ms | 2.60 ms | 10 |
| typescript | 1 MiB | abrir comentário de bloco `/*` no início: edição → estilos | 1.49 ms | 1.91 ms | 1.91 ms | 1.91 ms | 10 |
| typescript | 1 MiB | abrir comentário de bloco `/*`: desfazer → estilos | 1.92 ms | 2.01 ms | 2.01 ms | 2.01 ms | 10 |
| typescript | 1 MiB | abrir string `"` no início: edição → estilos | 1.66 ms | 2.06 ms | 2.06 ms | 2.06 ms | 10 |
| typescript | 1 MiB | abrir string `"`: desfazer → estilos | 1.71 ms | 1.76 ms | 1.76 ms | 1.76 ms | 10 |
| markdown | 1 MiB | abrir bloco de código ``` no início: edição → estilos | 18.56 ms | 141.81 ms | 141.81 ms | 141.81 ms | 10 |
| markdown | 1 MiB | abrir bloco de código ```: desfazer → estilos | 10.11 ms | 19.16 ms | 19.16 ms | 19.16 ms | 10 |
| markdown | 1 MiB | abrir comentário HTML no início: edição → estilos | 363.77 ms | 414.04 ms | 414.04 ms | 414.04 ms | 10 |
| markdown | 1 MiB | abrir comentário HTML: desfazer → estilos | 571.83 ms | 609.84 ms | 609.84 ms | 609.84 ms | 10 |
| swift | 1 MiB | abrir comentário de bloco `/*` no início: edição → estilos | 11.79 ms | 14.96 ms | 14.96 ms | 14.96 ms | 10 |
| swift | 1 MiB | abrir comentário de bloco `/*`: desfazer → estilos | 1.32 ms | 1.37 ms | 1.37 ms | 1.37 ms | 10 |
| swift | 1 MiB | abrir string `"` no início: edição → estilos | 1.65 ms | 5.14 ms | 5.14 ms | 5.14 ms | 10 |
| swift | 1 MiB | abrir string `"`: desfazer → estilos | 1.61 ms | 1.74 ms | 1.74 ms | 1.74 ms | 10 |

> Memória — início da seção rolagem: pressão 1 (normal); swap total = 3072.00M  used = 1813.12M  free = 1258.88M  (encrypted); RSS do processo 211 MiB; árvores Tree-sitter vivas 0 MiB

### Rolagem — nova consulta de viewport, sem reparse

| Linguagem | Documento | Cenário | p50 | p95 | p99 | máx | amostras |
| --- | --- | --- | --- | --- | --- | --- | --- |
| rust | 1 MiB | rolar → estilos do novo viewport | 194.8 µs | 210.1 µs | 221.4 µs | 268.5 µs | 200 |
| rust | 1 MiB | └ consulta do viewport | 191.3 µs | 207.2 µs | 216.2 µs | 238.8 µs | 200 |
| typescript | 1 MiB | rolar → estilos do novo viewport | 229.0 µs | 247.8 µs | 252.3 µs | 255.5 µs | 200 |
| typescript | 1 MiB | └ consulta do viewport | 225.2 µs | 244.3 µs | 249.1 µs | 251.8 µs | 200 |
| markdown | 1 MiB | rolar → estilos do novo viewport | 151.3 µs | 163.3 µs | 175.9 µs | 207.4 µs | 200 |
| markdown | 1 MiB | └ consulta do viewport | 147.3 µs | 158.0 µs | 167.5 µs | 194.4 µs | 200 |
| swift | 1 MiB | rolar → estilos do novo viewport | 174.0 µs | 186.4 µs | 203.7 µs | 250.9 µs | 200 |
| swift | 1 MiB | └ consulta do viewport | 171.0 µs | 182.5 µs | 200.1 µs | 243.9 µs | 200 |
| typescript | linha de 100 mil caracteres | rolar na horizontal → estilos da nova janela | 1.55 ms | 1.70 ms | 1.81 ms | 1.87 ms | 200 |
| typescript | linha de 100 mil caracteres | └ consulta do viewport | 1.55 ms | 1.69 ms | 1.80 ms | 1.86 ms | 200 |

> Memória — início da seção formato: pressão 1 (normal); swap total = 3072.00M  used = 1813.12M  free = 1258.88M  (encrypted); RSS do processo 211 MiB; árvores Tree-sitter vivas 0 MiB

### Formato dos spans para a fronteira (viewport de 60 linhas)

| Linguagem | Documento | spans | bytes do viewport | empacotado | UTF-8: empacotar p50 | UTF-16: empacotar p50 | UTF-16: p99 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| rust | 1 MiB | 374 | 1912 | 4504 bytes | 541 ns | 2.0 µs | 2.1 µs |
| typescript | 1 MiB | 414 | 1938 | 4984 bytes | 584 ns | 2.1 µs | 2.3 µs |
| markdown | 1 MiB | 225 | 1307 | 2716 bytes | 333 ns | 1.2 µs | 1.3 µs |
| swift | 1 MiB | 371 | 1797 | 4468 bytes | 541 ns | 2.0 µs | 2.0 µs |
| typescript | linha de 100 mil caracteres | 2772 | 8192 | 33280 bytes | 3.7 µs | 11.7 µs | 12.1 µs |

> Memória — início da seção ritmo: pressão 1 (normal); swap total = 3072.00M  used = 1813.12M  free = 1258.88M  (encrypted); RSS do processo 211 MiB; árvores Tree-sitter vivas 0 MiB

### Digitação contínua em ritmo fixo — políticas de cancelamento

| Linguagem | Documento | Cenário | p50 | p95 | p99 | máx | amostras |
| --- | --- | --- | --- | --- | --- | --- | --- |
| rust | 1 MiB (1 tecla a cada 2 ms) | cancelar sempre: tecla → estilos que a incluem (2 resultados, 992 cancelados) | 1003.93 ms | 1902.07 ms | 1982.08 ms | 2002.49 ms | 1000 |
| rust | 1 MiB (1 tecla a cada 2 ms) | cancelar sempre: thread principal por tecla (C4.1) | 1.4 µs | 3.4 µs | 4.7 µs | 105.8 µs | 1000 |
| rust | 1 MiB (1 tecla a cada 2 ms) | cancelar sempre: spans do quadro (deslocar + recortar) | 252.3 µs | 483.3 µs | 506.8 µs | 3.71 ms | 1981 |
| rust | 1 MiB (1 tecla a cada 2 ms) | anti-inanição (padrão): tecla → estilos que a incluem (532 resultados, 43 cancelados) | 6.00 ms | 47.99 ms | 102.00 ms | 121.99 ms | 1000 |
| rust | 1 MiB (1 tecla a cada 2 ms) | anti-inanição (padrão): thread principal por tecla (C4.1) | 1.3 µs | 2.2 µs | 4.5 µs | 12.5 µs | 1000 |
| rust | 1 MiB (1 tecla a cada 2 ms) | anti-inanição (padrão): spans do quadro (deslocar + recortar) | 2.6 µs | 8.8 µs | 16.0 µs | 33.9 µs | 1999 |
| rust | 1 MiB (1 tecla a cada 30 ms) | cancelar sempre: tecla → estilos que a incluem (176 resultados, 24 cancelados) | 10.45 ms | 129.90 ms | 189.99 ms | 190.44 ms | 200 |
| rust | 1 MiB (1 tecla a cada 30 ms) | cancelar sempre: thread principal por tecla (C4.1) | 10.0 µs | 22.7 µs | 33.9 µs | 4.69 ms | 200 |
| rust | 1 MiB (1 tecla a cada 30 ms) | cancelar sempre: spans do quadro (deslocar + recortar) | 1.8 µs | 7.4 µs | 12.0 µs | 8.75 ms | 793 |
| rust | 1 MiB (1 tecla a cada 30 ms) | anti-inanição (padrão): tecla → estilos que a incluem (177 resultados, 22 cancelados) | 10.45 ms | 119.64 ms | 150.16 ms | 181.20 ms | 200 |
| rust | 1 MiB (1 tecla a cada 30 ms) | anti-inanição (padrão): thread principal por tecla (C4.1) | 8.8 µs | 17.3 µs | 23.3 µs | 38.5 µs | 200 |
| rust | 1 MiB (1 tecla a cada 30 ms) | anti-inanição (padrão): spans do quadro (deslocar + recortar) | 1.6 µs | 5.7 µs | 7.7 µs | 18.6 µs | 796 |

> Memória — fim: pressão 1 (normal); swap total = 3072.00M  used = 1813.12M  free = 1258.88M  (encrypted); RSS do processo 203 MiB; árvores Tree-sitter vivas 0 MiB

## Fase 2 — Rust 10 MiB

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

## Fase 3 — Rust 100 MiB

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

## Testes de correção e concorrência (C4.5, C4.6, C4.7) — `cargo test --release`

```text
test result: ok. 8 passed; 0 failed; 0 ignored; 0 measured; 0 filtered out; finished in 0.20s
[C4.7] cancelamento: 1 reparses cancelados, revisões exibidas [2]
[C4.7] rust: 2000 edições sem pausa; 8 resultados produzidos, 1980 requisições coalescidas, 13 reparses cancelados, 0 resultados antigos rejeitados; envio mais lento na thread principal: 3.875µs; quadros sem estilo: 0
[C4.7] typescript: 2000 edições sem pausa; 5 resultados produzidos, 1990 requisições coalescidas, 6 reparses cancelados, 0 resultados antigos rejeitados; envio mais lento na thread principal: 5µs; quadros sem estilo: 0
[C4.7] markdown: 2000 edições sem pausa; 4 resultados produzidos, 1992 requisições coalescidas, 5 reparses cancelados, 0 resultados antigos rejeitados; envio mais lento na thread principal: 4.291µs; quadros sem estilo: 0
[C4.7] swift: 2000 edições sem pausa; 5 resultados produzidos, 1991 requisições coalescidas, 5 reparses cancelados, 0 resultados antigos rejeitados; envio mais lento na thread principal: 4.916µs; quadros sem estilo: 0
test result: ok. 3 passed; 0 failed; 0 ignored; 0 measured; 0 filtered out; finished in 4.79s
[C4.5] rust: semente 1: 1500 edições aleatórias, 150 comparações com parse do zero, 202 reparses cancelados no meio, 1110 reparses com ERROR na árvore, 0 comparações divergentes (todas com ERROR nas duas árvores)
[C4.5] rust: semente 2: 1500 edições aleatórias, 150 comparações com parse do zero, 161 reparses cancelados no meio, 1137 reparses com ERROR na árvore, 0 comparações divergentes (todas com ERROR nas duas árvores)
[C4.5] rust: semente 3: 1500 edições aleatórias, 150 comparações com parse do zero, 244 reparses cancelados no meio, 1142 reparses com ERROR na árvore, 0 comparações divergentes (todas com ERROR nas duas árvores)
[C4.5] markdown: semente 1: 1500 edições aleatórias, 150 comparações com parse do zero, 202 reparses cancelados no meio, 1104 reparses com ERROR na árvore, 26 comparações divergentes (todas com ERROR nas duas árvores)
[C4.5] swift: semente 1: 1500 edições aleatórias, 150 comparações com parse do zero, 202 reparses cancelados no meio, 1110 reparses com ERROR na árvore, 0 comparações divergentes (todas com ERROR nas duas árvores)
[C4.5] rust: digitação de 40 linhas, 1071 teclas comparadas com parse do zero, 829 com ERROR na árvore, 0 divergentes (todas com ERROR nas duas árvores), 37 linhas redigitadas com convergência verificada
[C4.5] typescript: semente 1: 1500 edições aleatórias, 150 comparações com parse do zero, 202 reparses cancelados no meio, 1108 reparses com ERROR na árvore, 0 comparações divergentes (todas com ERROR nas duas árvores)
[C4.5] swift: semente 2: 1500 edições aleatórias, 150 comparações com parse do zero, 221 reparses cancelados no meio, 1138 reparses com ERROR na árvore, 6 comparações divergentes (todas com ERROR nas duas árvores)
[C4.5] typescript: digitação de 40 linhas, 1448 teclas comparadas com parse do zero, 957 com ERROR na árvore, 1 divergentes (todas com ERROR nas duas árvores), 34 linhas redigitadas com convergência verificada
[C4.5] swift: semente 3: 1500 edições aleatórias, 150 comparações com parse do zero, 244 reparses cancelados no meio, 1142 reparses com ERROR na árvore, 1 comparações divergentes (todas com ERROR nas duas árvores)
[C4.5] typescript: semente 2: 1500 edições aleatórias, 150 comparações com parse do zero, 221 reparses cancelados no meio, 1135 reparses com ERROR na árvore, 0 comparações divergentes (todas com ERROR nas duas árvores)
[C4.5] markdown: semente 2: 1500 edições aleatórias, 150 comparações com parse do zero, 221 reparses cancelados no meio, 1138 reparses com ERROR na árvore, 1 comparações divergentes (todas com ERROR nas duas árvores)
[C4.5] markdown: digitação de 40 linhas, 689 teclas comparadas com parse do zero, 296 com ERROR na árvore, 0 divergentes (todas com ERROR nas duas árvores), 29 linhas redigitadas com convergência verificada
[C4.5] markdown: semente 3: 1500 edições aleatórias, 150 comparações com parse do zero, 244 reparses cancelados no meio, 1142 reparses com ERROR na árvore, 0 comparações divergentes (todas com ERROR nas duas árvores)
[C4.5] typescript: semente 3: 1500 edições aleatórias, 150 comparações com parse do zero, 244 reparses cancelados no meio, 1142 reparses com ERROR na árvore, 0 comparações divergentes (todas com ERROR nas duas árvores)
[C4.5] swift: digitação de 40 linhas, 1014 teclas comparadas com parse do zero, 518 com ERROR na árvore, 0 divergentes (todas com ERROR nas duas árvores), 35 linhas redigitadas com convergência verificada
test result: ok. 6 passed; 0 failed; 0 ignored; 0 measured; 0 filtered out; finished in 88.11s
[C4.6] rust: semente 1: 400 quadros, 0 sem estilos, até 12 edições pendentes, 157 resultados entregues (0 vazios por causa da gramática), 5.97% dos bytes do viewport corrigidos na entrega
[C4.6] rust: semente 2: 400 quadros, 0 sem estilos, até 16 edições pendentes, 170 resultados entregues (42 vazios por causa da gramática), 4.86% dos bytes do viewport corrigidos na entrega
[C4.6] rust: semente 3: 400 quadros, 0 sem estilos, até 9 edições pendentes, 188 resultados entregues (0 vazios por causa da gramática), 3.08% dos bytes do viewport corrigidos na entrega
[C4.6] typescript: semente 1: 400 quadros, 0 sem estilos, até 12 edições pendentes, 157 resultados entregues (0 vazios por causa da gramática), 3.04% dos bytes do viewport corrigidos na entrega
[C4.6] typescript: semente 2: 400 quadros, 0 sem estilos, até 16 edições pendentes, 170 resultados entregues (0 vazios por causa da gramática), 3.13% dos bytes do viewport corrigidos na entrega
[C4.6] typescript: semente 3: 400 quadros, 0 sem estilos, até 9 edições pendentes, 188 resultados entregues (0 vazios por causa da gramática), 3.58% dos bytes do viewport corrigidos na entrega
[C4.6] markdown: semente 1: 400 quadros, 0 sem estilos, até 12 edições pendentes, 157 resultados entregues (0 vazios por causa da gramática), 3.32% dos bytes do viewport corrigidos na entrega
[C4.6] markdown: semente 2: 400 quadros, 0 sem estilos, até 16 edições pendentes, 170 resultados entregues (0 vazios por causa da gramática), 2.91% dos bytes do viewport corrigidos na entrega
[C4.6] markdown: semente 3: 400 quadros, 0 sem estilos, até 9 edições pendentes, 188 resultados entregues (0 vazios por causa da gramática), 2.78% dos bytes do viewport corrigidos na entrega
[C4.6] swift: semente 1: 400 quadros, 0 sem estilos, até 12 edições pendentes, 157 resultados entregues (0 vazios por causa da gramática), 4.27% dos bytes do viewport corrigidos na entrega
[C4.6] swift: semente 2: 400 quadros, 0 sem estilos, até 16 edições pendentes, 170 resultados entregues (0 vazios por causa da gramática), 3.28% dos bytes do viewport corrigidos na entrega
[C4.6] swift: semente 3: 400 quadros, 0 sem estilos, até 9 edições pendentes, 188 resultados entregues (0 vazios por causa da gramática), 2.77% dos bytes do viewport corrigidos na entrega
test result: ok. 1 passed; 0 failed; 0 ignored; 0 measured; 0 filtered out; finished in 23.83s
test result: ok. 0 passed; 0 failed; 0 ignored; 0 measured; 0 filtered out; finished in 0.00s
```
