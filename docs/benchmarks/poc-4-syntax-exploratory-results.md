# PoC-4 — Resultados exploratórios (preservados para comparação)

Medições **exploratórias**, feitas durante o desenvolvimento, antes da liberação do benchmark final. Não usar como resultado final: a PoC-5 podia estar rodando ao mesmo tempo, o documento grande tinha 10 MiB (não 100) e o código mudou entre as rodadas. Os resultados finais estão em [poc-4-syntax-raw-results.md](poc-4-syntax-raw-results.md).

Mac mini M1, 8 GB, macOS 26.7.3, `cargo bench` (perfil release), 2026-11-21.

## Rodada 1 — antes das otimizações de injeção

Código: commit `2168ce8` + primeira versão do harness. Injeções do Markdown recalculadas no documento inteiro a cada edição; `Tree::edit` aplicado a todas as árvores injetadas; colagem de bloco desbalanceado (primeiras 10 linhas do modelo); sem cenário de pares automáticos; threads sem QoS definida.


Documento grande: 10 MiB (Rust). Orçamento de tempo por cenário: 6 s.

### Compilação das consultas de destaque (uma vez por processo)

| Linguagem | Tempo | Padrões | Capturas mapeadas / total |
| --- | --- | --- | --- |
| rust | 17.77 ms | 94 | 21 / 21 |
| typescript | 19.99 ms | 34 | 21 / 22 |
| markdown | 4.37 ms | 11 | 7 / 8 |
| markdown_inline | 2.28 ms | 10 | 7 / 7 |
| swift | 198.95 ms | 70 | 39 / 40 |

### C4.4 — Parse inicial (tempo e memória da árvore)

| Linguagem | Documento | p50 | máx | amostras | memória da árvore | × o texto | trechos injetados |
| --- | --- | --- | --- | --- | --- | --- | --- |
| rust | 1 MiB | 117.68 ms | 277.90 ms | 5 | 42.6 MiB | 42.6× | 0 |
| typescript | 1 MiB | 128.11 ms | 288.56 ms | 5 | 37.0 MiB | 36.9× | 0 |
| markdown | 1 MiB | 686.23 ms | 937.03 ms | 5 | 114.3 MiB | 114.3× | 15792 |
| swift | 1 MiB | 175.20 ms | 187.85 ms | 5 | 43.8 MiB | 43.7× | 0 |
| typescript | linha de 100 mil caracteres | 17.36 ms | 18.05 ms | 5 | 7.0 MiB | 73.0× | 0 |

### C4.1 / C4.2 / C4.3 — Edição sequencial: custo na thread principal e latência até os estilos

| Linguagem | Documento | Cenário | p50 | p99 | máx | amostras |
| --- | --- | --- | --- | --- | --- | --- |
| rust | 1 MiB | digitar: thread principal (C4.1) | 1.8 µs | 9.3 µs | 21.5 µs | 400 |
| rust | 1 MiB | digitar: edição → estilos (C4.2/C4.3) | 2.72 ms | 54.43 ms | 94.80 ms | 400 |
| rust | 1 MiB | digitar: └ reparse incremental | 2.49 ms | 54.16 ms | 94.66 ms | 400 |
| rust | 1 MiB | digitar: └ consulta do viewport | 213.1 µs | 373.2 µs | 710.5 µs | 400 |
| rust | 1 MiB | apagar (backspace): thread principal (C4.1) | 2.4 µs | 5.8 µs | 16.9 µs | 400 |
| rust | 1 MiB | apagar (backspace): edição → estilos (C4.2/C4.3) | 3.45 ms | 72.25 ms | 138.73 ms | 400 |
| rust | 1 MiB | apagar (backspace): └ reparse incremental | 3.22 ms | 72.03 ms | 119.15 ms | 400 |
| rust | 1 MiB | apagar (backspace): └ consulta do viewport | 205.1 µs | 279.8 µs | 762.2 µs | 400 |
| rust | 1 MiB | colar 10 linhas / desfazer: thread principal (C4.1) | 3.9 µs | 11.9 µs | 6.57 ms | 400 |
| rust | 1 MiB | colar 10 linhas / desfazer: edição → estilos (C4.2/C4.3) | 2.55 ms | 7.08 ms | 28.40 ms | 400 |
| rust | 1 MiB | colar 10 linhas / desfazer: └ reparse incremental | 2.32 ms | 4.71 ms | 23.91 ms | 400 |
| rust | 1 MiB | colar 10 linhas / desfazer: └ consulta do viewport | 215.6 µs | 288.0 µs | 3.96 ms | 400 |
| typescript | 1 MiB | digitar: thread principal (C4.1) | 1.3 µs | 5.4 µs | 15.9 µs | 400 |
| typescript | 1 MiB | digitar: edição → estilos (C4.2/C4.3) | 2.09 ms | 3.48 ms | 7.20 ms | 400 |
| typescript | 1 MiB | digitar: └ reparse incremental | 1.81 ms | 3.16 ms | 6.75 ms | 400 |
| typescript | 1 MiB | digitar: └ consulta do viewport | 262.4 µs | 331.1 µs | 404.1 µs | 400 |
| typescript | 1 MiB | apagar (backspace): thread principal (C4.1) | 1.2 µs | 6.8 µs | 8.7 µs | 240 |
| typescript | 1 MiB | apagar (backspace): edição → estilos (C4.2/C4.3) | 1.85 ms | 217.68 ms | 297.11 ms | 240 |
| typescript | 1 MiB | apagar (backspace): └ reparse incremental | 1.63 ms | 217.23 ms | 296.65 ms | 240 |
| typescript | 1 MiB | apagar (backspace): └ consulta do viewport | 217.7 µs | 439.2 µs | 463.6 µs | 240 |
| typescript | 1 MiB | colar 10 linhas / desfazer: thread principal (C4.1) | 1.2 µs | 3.8 µs | 11.4 µs | 400 |
| typescript | 1 MiB | colar 10 linhas / desfazer: edição → estilos (C4.2/C4.3) | 1.93 ms | 2.30 ms | 2.56 ms | 400 |
| typescript | 1 MiB | colar 10 linhas / desfazer: └ reparse incremental | 1.68 ms | 2.04 ms | 2.29 ms | 400 |
| typescript | 1 MiB | colar 10 linhas / desfazer: └ consulta do viewport | 241.2 µs | 282.3 µs | 315.0 µs | 400 |
| markdown | 1 MiB | digitar: thread principal (C4.1) | 3.9 µs | 9.3 µs | 28.0 µs | 93 |
| markdown | 1 MiB | digitar: edição → estilos (C4.2/C4.3) | 62.13 ms | 75.73 ms | 201.77 ms | 93 |
| markdown | 1 MiB | digitar: └ reparse incremental | 5.57 ms | 18.52 ms | 144.70 ms | 93 |
| markdown | 1 MiB | digitar: └ injeções | 52.22 ms | 54.76 ms | 54.90 ms | 93 |
| markdown | 1 MiB | digitar: └ consulta do viewport | 195.4 µs | 253.4 µs | 253.6 µs | 93 |
| markdown | 1 MiB | apagar (backspace): thread principal (C4.1) | 4.5 µs | 7.5 µs | 7.9 µs | 90 |
| markdown | 1 MiB | apagar (backspace): edição → estilos (C4.2/C4.3) | 64.00 ms | 77.02 ms | 204.86 ms | 90 |
| markdown | 1 MiB | apagar (backspace): └ reparse incremental | 7.27 ms | 18.97 ms | 146.60 ms | 90 |
| markdown | 1 MiB | apagar (backspace): └ injeções | 52.26 ms | 53.89 ms | 54.05 ms | 90 |
| markdown | 1 MiB | apagar (backspace): └ consulta do viewport | 190.4 µs | 216.4 µs | 217.9 µs | 90 |
| markdown | 1 MiB | colar 10 linhas / desfazer: thread principal (C4.1) | 8.3 µs | 13.3 µs | 19.4 µs | 92 |
| markdown | 1 MiB | colar 10 linhas / desfazer: edição → estilos (C4.2/C4.3) | 63.04 ms | 78.18 ms | 190.37 ms | 92 |
| markdown | 1 MiB | colar 10 linhas / desfazer: └ reparse incremental | 5.81 ms | 19.46 ms | 133.67 ms | 92 |
| markdown | 1 MiB | colar 10 linhas / desfazer: └ injeções | 52.76 ms | 54.62 ms | 58.52 ms | 92 |
| markdown | 1 MiB | colar 10 linhas / desfazer: └ consulta do viewport | 246.1 µs | 289.2 µs | 296.8 µs | 92 |
| swift | 1 MiB | digitar: thread principal (C4.1) | 917 ns | 2.2 µs | 12.8 µs | 400 |
| swift | 1 MiB | digitar: edição → estilos (C4.2/C4.3) | 1.48 ms | 2.00 ms | 5.04 ms | 400 |
| swift | 1 MiB | digitar: └ reparse incremental | 1.28 ms | 1.76 ms | 4.78 ms | 400 |
| swift | 1 MiB | digitar: └ consulta do viewport | 201.2 µs | 234.2 µs | 250.4 µs | 400 |
| swift | 1 MiB | apagar (backspace): thread principal (C4.1) | 1.3 µs | 6.8 µs | 13.2 µs | 400 |
| swift | 1 MiB | apagar (backspace): edição → estilos (C4.2/C4.3) | 1.62 ms | 231.14 ms | 308.81 ms | 400 |
| swift | 1 MiB | apagar (backspace): └ reparse incremental | 1.45 ms | 218.85 ms | 308.44 ms | 400 |
| swift | 1 MiB | apagar (backspace): └ consulta do viewport | 169.3 µs | 12.29 ms | 12.43 ms | 400 |
| swift | 1 MiB | colar 10 linhas / desfazer: thread principal (C4.1) | 5.5 µs | 11.6 µs | 25.5 µs | 400 |
| swift | 1 MiB | colar 10 linhas / desfazer: edição → estilos (C4.2/C4.3) | 18.63 ms | 20.50 ms | 22.31 ms | 400 |
| swift | 1 MiB | colar 10 linhas / desfazer: └ reparse incremental | 18.37 ms | 20.16 ms | 22.00 ms | 400 |
| swift | 1 MiB | colar 10 linhas / desfazer: └ consulta do viewport | 237.0 µs | 289.8 µs | 315.9 µs | 400 |
| typescript | linha de 100 mil caracteres | digitar: thread principal (C4.1) | 1.0 µs | 4.5 µs | 9.2 µs | 400 |
| typescript | linha de 100 mil caracteres | digitar: edição → estilos (C4.2/C4.3) | 4.21 ms | 8.87 ms | 9.14 ms | 400 |
| typescript | linha de 100 mil caracteres | digitar: └ reparse incremental | 2.65 ms | 7.31 ms | 7.57 ms | 400 |
| typescript | linha de 100 mil caracteres | digitar: └ consulta do viewport | 1.54 ms | 1.64 ms | 1.79 ms | 400 |
| typescript | linha de 100 mil caracteres | apagar (backspace): thread principal (C4.1) | 1.1 µs | 6.5 µs | 8.5 µs | 400 |
| typescript | linha de 100 mil caracteres | apagar (backspace): edição → estilos (C4.2/C4.3) | 4.29 ms | 7.55 ms | 8.44 ms | 400 |
| typescript | linha de 100 mil caracteres | apagar (backspace): └ reparse incremental | 2.78 ms | 6.05 ms | 6.81 ms | 400 |
| typescript | linha de 100 mil caracteres | apagar (backspace): └ consulta do viewport | 1.50 ms | 1.62 ms | 1.83 ms | 400 |
| typescript | linha de 100 mil caracteres | colar 10 linhas / desfazer: thread principal (C4.1) | 1.3 µs | 5.2 µs | 8.4 µs | 400 |
| typescript | linha de 100 mil caracteres | colar 10 linhas / desfazer: edição → estilos (C4.2/C4.3) | 4.05 ms | 4.85 ms | 5.10 ms | 400 |
| typescript | linha de 100 mil caracteres | colar 10 linhas / desfazer: └ reparse incremental | 2.49 ms | 3.32 ms | 3.46 ms | 400 |
| typescript | linha de 100 mil caracteres | colar 10 linhas / desfazer: └ consulta do viewport | 1.54 ms | 1.65 ms | 1.66 ms | 400 |

### Pior caso — edições que mudam a interpretação do resto do documento

| Linguagem | Documento | Cenário | p50 | p99 | máx | amostras |
| --- | --- | --- | --- | --- | --- | --- |
| rust | 1 MiB | abrir comentário de bloco `/*` no início: edição → estilos | 18.80 ms | 33.67 ms | 33.67 ms | 10 |
| rust | 1 MiB | abrir comentário de bloco `/*`: desfazer → estilos | 103.10 ms | 172.90 ms | 172.90 ms | 10 |
| rust | 1 MiB | abrir string `"` no início: edição → estilos | 2.51 ms | 3.66 ms | 3.66 ms | 10 |
| rust | 1 MiB | abrir string `"`: desfazer → estilos | 2.60 ms | 3.27 ms | 3.27 ms | 10 |
| typescript | 1 MiB | abrir comentário de bloco `/*` no início: edição → estilos | 1.48 ms | 1.88 ms | 1.88 ms | 10 |
| typescript | 1 MiB | abrir comentário de bloco `/*`: desfazer → estilos | 1.93 ms | 2.00 ms | 2.00 ms | 10 |
| typescript | 1 MiB | abrir string `"` no início: edição → estilos | 1.62 ms | 2.10 ms | 2.10 ms | 10 |
| typescript | 1 MiB | abrir string `"`: desfazer → estilos | 1.67 ms | 1.93 ms | 1.93 ms | 10 |
| markdown | 1 MiB | abrir bloco de código ``` no início: edição → estilos | 77.67 ms | 195.49 ms | 195.49 ms | 10 |
| markdown | 1 MiB | abrir bloco de código ```: desfazer → estilos | 69.05 ms | 77.73 ms | 77.73 ms | 10 |
| markdown | 1 MiB | abrir comentário HTML no início: edição → estilos | 359.61 ms | 365.30 ms | 365.30 ms | 10 |
| markdown | 1 MiB | abrir comentário HTML: desfazer → estilos | 565.89 ms | 570.98 ms | 570.98 ms | 10 |
| swift | 1 MiB | abrir comentário de bloco `/*` no início: edição → estilos | 11.79 ms | 15.27 ms | 15.27 ms | 10 |
| swift | 1 MiB | abrir comentário de bloco `/*`: desfazer → estilos | 1.32 ms | 1.86 ms | 1.86 ms | 10 |
| swift | 1 MiB | abrir string `"` no início: edição → estilos | 1.71 ms | 5.34 ms | 5.34 ms | 10 |
| swift | 1 MiB | abrir string `"`: desfazer → estilos | 1.73 ms | 2.44 ms | 2.44 ms | 10 |

### Rolagem — nova consulta de viewport, sem reparse

| Linguagem | Documento | Cenário | p50 | p99 | máx | amostras |
| --- | --- | --- | --- | --- | --- | --- |
| rust | 1 MiB | rolar → estilos do novo viewport | 194.2 µs | 235.5 µs | 258.6 µs | 200 |
| rust | 1 MiB | └ consulta do viewport | 191.0 µs | 228.0 µs | 254.0 µs | 200 |
| typescript | 1 MiB | rolar → estilos do novo viewport | 230.3 µs | 301.8 µs | 330.9 µs | 200 |
| typescript | 1 MiB | └ consulta do viewport | 226.3 µs | 297.8 µs | 314.4 µs | 200 |
| markdown | 1 MiB | rolar → estilos do novo viewport | 152.6 µs | 184.7 µs | 200.8 µs | 200 |
| markdown | 1 MiB | └ consulta do viewport | 148.6 µs | 176.2 µs | 194.8 µs | 200 |
| swift | 1 MiB | rolar → estilos do novo viewport | 172.3 µs | 246.1 µs | 282.5 µs | 200 |
| swift | 1 MiB | └ consulta do viewport | 168.9 µs | 238.2 µs | 264.8 µs | 200 |
| typescript | linha de 100 mil caracteres | rolar → estilos do novo viewport | 18.86 ms | 19.71 ms | 19.99 ms | 200 |
| typescript | linha de 100 mil caracteres | └ consulta do viewport | 18.85 ms | 19.69 ms | 19.98 ms | 200 |

### Formato dos spans para a fronteira (viewport de 60 linhas)

| Linguagem | Documento | spans | bytes do viewport | empacotado | UTF-8: empacotar p50 | UTF-16: empacotar p50 | UTF-16: p99 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| rust | 1 MiB | 374 | 1912 | 4504 bytes | 542 ns | 2.0 µs | 2.2 µs |
| typescript | 1 MiB | 414 | 1938 | 4984 bytes | 583 ns | 2.1 µs | 2.3 µs |
| markdown | 1 MiB | 225 | 1307 | 2716 bytes | 333 ns | 1.2 µs | 1.3 µs |
| swift | 1 MiB | 371 | 1797 | 4468 bytes | 541 ns | 2.0 µs | 2.2 µs |
| typescript | linha de 100 mil caracteres | 2772 | 8192 | 33280 bytes | 3.7 µs | 11.6 µs | 12.7 µs |

### Digitação contínua em ritmo fixo — políticas de cancelamento

| Linguagem | Documento | Cenário | p50 | p99 | máx | amostras |
| --- | --- | --- | --- | --- | --- | --- |
| rust | 1 MiB (1 tecla a cada 2 ms) | cancelar sempre: tecla → estilos que a incluem (2 resultados, 999 cancelados) | 1003.89 ms | 1982.04 ms | 2002.45 ms | 1000 |
| rust | 1 MiB (1 tecla a cada 2 ms) | cancelar sempre: thread principal por tecla (C4.1) | 1.5 µs | 4.2 µs | 16.6 µs | 1000 |
| rust | 1 MiB (1 tecla a cada 2 ms) | cancelar sempre: spans do quadro (deslocar + recortar) | 253.9 µs | 501.7 µs | 731.3 µs | 1999 |
| rust | 1 MiB (1 tecla a cada 2 ms) | anti-inanição (padrão): tecla → estilos que a incluem (486 resultados, 43 cancelados) | 6.00 ms | 101.99 ms | 122.00 ms | 1000 |
| rust | 1 MiB (1 tecla a cada 2 ms) | anti-inanição (padrão): thread principal por tecla (C4.1) | 1.4 µs | 5.4 µs | 12.0 µs | 1000 |
| rust | 1 MiB (1 tecla a cada 2 ms) | anti-inanição (padrão): spans do quadro (deslocar + recortar) | 2.8 µs | 15.7 µs | 36.6 µs | 1999 |
| rust | 1 MiB (1 tecla a cada 30 ms) | cancelar sempre: tecla → estilos que a incluem (177 resultados, 24 cancelados) | 10.46 ms | 190.36 ms | 190.43 ms | 200 |
| rust | 1 MiB (1 tecla a cada 30 ms) | cancelar sempre: thread principal por tecla (C4.1) | 13.9 µs | 45.4 µs | 61.1 µs | 200 |
| rust | 1 MiB (1 tecla a cada 30 ms) | cancelar sempre: spans do quadro (deslocar + recortar) | 2.5 µs | 9.3 µs | 11.6 µs | 800 |
| rust | 1 MiB (1 tecla a cada 30 ms) | anti-inanição (padrão): tecla → estilos que a incluem (177 resultados, 24 cancelados) | 10.46 ms | 120.24 ms | 121.72 ms | 200 |
| rust | 1 MiB (1 tecla a cada 30 ms) | anti-inanição (padrão): thread principal por tecla (C4.1) | 13.0 µs | 37.0 µs | 40.7 µs | 200 |
| rust | 1 MiB (1 tecla a cada 30 ms) | anti-inanição (padrão): spans do quadro (deslocar + recortar) | 2.2 µs | 9.8 µs | 37.7 µs | 807 |

### C4.4 — Parse inicial (tempo e memória da árvore)

| Linguagem | Documento | p50 | máx | amostras | memória da árvore | × o texto | trechos injetados |
| --- | --- | --- | --- | --- | --- | --- | --- |
| rust | 10 MiB | 1006.95 ms | 1104.21 ms | 5 | 423.2 MiB | 42.3× | 0 |

### C4.1 / C4.2 / C4.3 — Edição sequencial: custo na thread principal e latência até os estilos

| Linguagem | Documento | Cenário | p50 | p99 | máx | amostras |
| --- | --- | --- | --- | --- | --- | --- |
| rust | 10 MiB | digitar: thread principal (C4.1) | 4.4 µs | 11.6 µs | 12.0 µs | 126 |
| rust | 10 MiB | digitar: edição → estilos (C4.2/C4.3) | 45.24 ms | 137.37 ms | 143.03 ms | 126 |
| rust | 10 MiB | digitar: └ reparse incremental | 44.91 ms | 137.05 ms | 142.71 ms | 126 |
| rust | 10 MiB | digitar: └ consulta do viewport | 270.5 µs | 349.1 µs | 393.9 µs | 126 |
| rust | 10 MiB | apagar (backspace): thread principal (C4.1) | 4.9 µs | 9.2 µs | 10.1 µs | 63 |
| rust | 10 MiB | apagar (backspace): edição → estilos (C4.2/C4.3) | 45.99 ms | 795.59 ms | 1108.13 ms | 63 |
| rust | 10 MiB | apagar (backspace): └ reparse incremental | 45.67 ms | 795.26 ms | 1107.71 ms | 63 |
| rust | 10 MiB | apagar (backspace): └ consulta do viewport | 270.7 µs | 496.2 µs | 550.0 µs | 63 |
| rust | 10 MiB | colar 10 linhas / desfazer: thread principal (C4.1) | 5.1 µs | 18.5 µs | 20.1 µs | 147 |
| rust | 10 MiB | colar 10 linhas / desfazer: edição → estilos (C4.2/C4.3) | 41.92 ms | 53.67 ms | 56.63 ms | 147 |
| rust | 10 MiB | colar 10 linhas / desfazer: └ reparse incremental | 41.64 ms | 53.36 ms | 56.32 ms | 147 |
| rust | 10 MiB | colar 10 linhas / desfazer: └ consulta do viewport | 276.5 µs | 346.0 µs | 444.1 µs | 147 |

### Pior caso — edições que mudam a interpretação do resto do documento

| Linguagem | Documento | Cenário | p50 | p99 | máx | amostras |
| --- | --- | --- | --- | --- | --- | --- |
| rust | 10 MiB | abrir comentário de bloco `/*` no início: edição → estilos | 183.72 ms | 203.83 ms | 203.83 ms | 10 |
| rust | 10 MiB | abrir comentário de bloco `/*`: desfazer → estilos | 1026.46 ms | 1143.80 ms | 1143.80 ms | 10 |
| rust | 10 MiB | abrir string `"` no início: edição → estilos | 37.66 ms | 42.95 ms | 42.95 ms | 10 |
| rust | 10 MiB | abrir string `"`: desfazer → estilos | 43.29 ms | 44.08 ms | 44.08 ms | 10 |

### Rolagem — nova consulta de viewport, sem reparse

| Linguagem | Documento | Cenário | p50 | p99 | máx | amostras |
| --- | --- | --- | --- | --- | --- | --- |
| rust | 10 MiB | rolar → estilos do novo viewport | 200.3 µs | 265.7 µs | 1.08 ms | 200 |
| rust | 10 MiB | └ consulta do viewport | 197.2 µs | 259.3 µs | 949.7 µs | 200 |

### Digitação contínua em ritmo fixo — documento grande

| Linguagem | Documento | Cenário | p50 | p99 | máx | amostras |
| --- | --- | --- | --- | --- | --- | --- |
| rust | 10 MiB (1 tecla a cada 30 ms) | cancelar sempre: tecla → estilos que a incluem (2 resultados, 149 cancelados) | 2296.85 ms | 4486.84 ms | 4518.25 ms | 150 |
| rust | 10 MiB (1 tecla a cada 30 ms) | cancelar sempre: thread principal por tecla (C4.1) | 5.7 µs | 20.8 µs | 22.5 µs | 150 |
| rust | 10 MiB (1 tecla a cada 30 ms) | cancelar sempre: spans do quadro (deslocar + recortar) | 42.1 µs | 85.8 µs | 113.9 µs | 598 |
| rust | 10 MiB (1 tecla a cada 30 ms) | anti-inanição (padrão): tecla → estilos que a incluem (43 resultados, 83 cancelados) | 110.50 ms | 382.87 ms | 412.60 ms | 150 |
| rust | 10 MiB (1 tecla a cada 30 ms) | anti-inanição (padrão): thread principal por tecla (C4.1) | 5.9 µs | 1.73 ms | 1.93 ms | 150 |
| rust | 10 MiB (1 tecla a cada 30 ms) | anti-inanição (padrão): spans do quadro (deslocar + recortar) | 5.2 µs | 31.2 µs | 906.0 µs | 607 |

## Rodada 2 — injeções limitadas às regiões alteradas

Código: injeções recalculadas só nas regiões alteradas; colagem de bloco balanceado; cenário de pares automáticos; QoS definida. **Ainda sem** o `Tree::edit` preguiçoso das árvores injetadas (por isso o Markdown ainda gasta ~5 ms por edição fora do reparse). Esta rodada não mediu a seção do documento grande nem a compilação de consultas com a mesma ordem.


Documento grande: 10 MiB (Rust). Orçamento de tempo por cenário: 6 s.

### Compilação das consultas de destaque (uma vez por processo)

| Linguagem | Tempo | Padrões | Capturas mapeadas / total |
| --- | --- | --- | --- |
| rust | 31.13 ms | 94 | 21 / 21 |
| typescript | 25.14 ms | 34 | 21 / 22 |
| markdown | 4.49 ms | 11 | 7 / 8 |
| markdown_inline | 2.22 ms | 10 | 7 / 7 |
| swift | 229.39 ms | 70 | 39 / 40 |

### C4.4 — Parse inicial (tempo e memória da árvore)

| Linguagem | Documento | p50 | máx | amostras | memória da árvore | × o texto | trechos injetados |
| --- | --- | --- | --- | --- | --- | --- | --- |
| rust | 1 MiB | 103.14 ms | 105.61 ms | 5 | 42.6 MiB | 42.6× | 0 |
| typescript | 1 MiB | 98.42 ms | 101.41 ms | 5 | 37.0 MiB | 36.9× | 0 |
| markdown | 1 MiB | 550.35 ms | 557.71 ms | 5 | 114.3 MiB | 114.3× | 15792 |
| swift | 1 MiB | 176.09 ms | 177.16 ms | 5 | 43.8 MiB | 43.7× | 0 |
| typescript | linha de 100 mil caracteres | 15.78 ms | 17.79 ms | 5 | 7.0 MiB | 73.0× | 0 |

### C4.1 / C4.2 / C4.3 — Edição sequencial: custo na thread principal e latência até os estilos

| Linguagem | Documento | Cenário | p50 | p99 | máx | amostras |
| --- | --- | --- | --- | --- | --- | --- |
| rust | 1 MiB | digitar com pares automáticos: thread principal (C4.1) | 1.4 µs | 5.5 µs | 27.4 µs | 400 |
| rust | 1 MiB | digitar com pares automáticos: edição → estilos (C4.2/C4.3) | 2.53 ms | 4.06 ms | 5.26 ms | 400 |
| rust | 1 MiB | digitar com pares automáticos: └ reparse incremental | 2.18 ms | 3.66 ms | 4.67 ms | 400 |
| rust | 1 MiB | digitar com pares automáticos: └ consulta do viewport | 207.6 µs | 252.7 µs | 269.0 µs | 400 |
| rust | 1 MiB | digitar sem pares automáticos: thread principal (C4.1) | 1.7 µs | 6.1 µs | 12.8 µs | 400 |
| rust | 1 MiB | digitar sem pares automáticos: edição → estilos (C4.2/C4.3) | 2.74 ms | 54.90 ms | 56.58 ms | 400 |
| rust | 1 MiB | digitar sem pares automáticos: └ reparse incremental | 2.35 ms | 53.28 ms | 55.16 ms | 400 |
| rust | 1 MiB | digitar sem pares automáticos: └ consulta do viewport | 215.5 µs | 299.6 µs | 372.3 µs | 400 |
| rust | 1 MiB | apagar (backspace): thread principal (C4.1) | 1.4 µs | 5.5 µs | 6.8 µs | 400 |
| rust | 1 MiB | apagar (backspace): edição → estilos (C4.2/C4.3) | 2.63 ms | 72.56 ms | 97.29 ms | 400 |
| rust | 1 MiB | apagar (backspace): └ reparse incremental | 2.31 ms | 59.34 ms | 90.43 ms | 400 |
| rust | 1 MiB | apagar (backspace): └ consulta do viewport | 188.0 µs | 267.6 µs | 296.0 µs | 400 |
| rust | 1 MiB | colar 10 linhas / desfazer: thread principal (C4.1) | 3.0 µs | 10.4 µs | 15.8 µs | 400 |
| rust | 1 MiB | colar 10 linhas / desfazer: edição → estilos (C4.2/C4.3) | 2.37 ms | 3.64 ms | 5.05 ms | 400 |
| rust | 1 MiB | colar 10 linhas / desfazer: └ reparse incremental | 2.04 ms | 3.20 ms | 4.63 ms | 400 |
| rust | 1 MiB | colar 10 linhas / desfazer: └ consulta do viewport | 197.9 µs | 246.4 µs | 271.5 µs | 400 |
| typescript | 1 MiB | digitar com pares automáticos: thread principal (C4.1) | 1.0 µs | 4.8 µs | 12.3 µs | 400 |
| typescript | 1 MiB | digitar com pares automáticos: edição → estilos (C4.2/C4.3) | 2.08 ms | 2.89 ms | 3.94 ms | 400 |
| typescript | 1 MiB | digitar com pares automáticos: └ reparse incremental | 1.67 ms | 2.40 ms | 3.32 ms | 400 |
| typescript | 1 MiB | digitar com pares automáticos: └ consulta do viewport | 255.0 µs | 298.4 µs | 329.9 µs | 400 |
| typescript | 1 MiB | digitar sem pares automáticos: thread principal (C4.1) | 958 ns | 6.2 µs | 21.1 µs | 400 |
| typescript | 1 MiB | digitar sem pares automáticos: edição → estilos (C4.2/C4.3) | 2.09 ms | 3.23 ms | 3.98 ms | 400 |
| typescript | 1 MiB | digitar sem pares automáticos: └ reparse incremental | 1.67 ms | 2.67 ms | 3.34 ms | 400 |
| typescript | 1 MiB | digitar sem pares automáticos: └ consulta do viewport | 263.4 µs | 305.1 µs | 339.5 µs | 400 |
| typescript | 1 MiB | apagar (backspace): thread principal (C4.1) | 959 ns | 6.1 µs | 7.4 µs | 241 |
| typescript | 1 MiB | apagar (backspace): edição → estilos (C4.2/C4.3) | 1.81 ms | 215.28 ms | 220.38 ms | 241 |
| typescript | 1 MiB | apagar (backspace): └ reparse incremental | 1.47 ms | 211.98 ms | 216.82 ms | 241 |
| typescript | 1 MiB | apagar (backspace): └ consulta do viewport | 212.2 µs | 443.9 µs | 530.5 µs | 241 |
| typescript | 1 MiB | colar 10 linhas / desfazer: thread principal (C4.1) | 1.8 µs | 5.2 µs | 11.6 µs | 400 |
| typescript | 1 MiB | colar 10 linhas / desfazer: edição → estilos (C4.2/C4.3) | 1.69 ms | 2.14 ms | 2.96 ms | 400 |
| typescript | 1 MiB | colar 10 linhas / desfazer: └ reparse incremental | 1.35 ms | 1.68 ms | 2.40 ms | 400 |
| typescript | 1 MiB | colar 10 linhas / desfazer: └ consulta do viewport | 221.2 µs | 278.0 µs | 294.4 µs | 400 |
| markdown | 1 MiB | digitar com pares automáticos: thread principal (C4.1) | 2.5 µs | 7.5 µs | 26.9 µs | 400 |
| markdown | 1 MiB | digitar com pares automáticos: edição → estilos (C4.2/C4.3) | 9.27 ms | 23.98 ms | 148.28 ms | 400 |
| markdown | 1 MiB | digitar com pares automáticos: └ reparse incremental | 3.30 ms | 16.59 ms | 129.00 ms | 400 |
| markdown | 1 MiB | digitar com pares automáticos: └ injeções | 435.4 µs | 566.7 µs | 627.0 µs | 400 |
| markdown | 1 MiB | digitar com pares automáticos: └ consulta do viewport | 200.9 µs | 255.3 µs | 660.7 µs | 400 |
| markdown | 1 MiB | digitar sem pares automáticos: thread principal (C4.1) | 2.2 µs | 6.2 µs | 11.1 µs | 400 |
| markdown | 1 MiB | digitar sem pares automáticos: edição → estilos (C4.2/C4.3) | 8.89 ms | 23.32 ms | 142.36 ms | 400 |
| markdown | 1 MiB | digitar sem pares automáticos: └ reparse incremental | 3.17 ms | 16.28 ms | 124.04 ms | 400 |
| markdown | 1 MiB | digitar sem pares automáticos: └ injeções | 422.6 µs | 510.5 µs | 578.8 µs | 400 |
| markdown | 1 MiB | digitar sem pares automáticos: └ consulta do viewport | 191.1 µs | 234.2 µs | 247.4 µs | 400 |
| markdown | 1 MiB | apagar (backspace): thread principal (C4.1) | 2.7 µs | 7.6 µs | 7.9 µs | 400 |
| markdown | 1 MiB | apagar (backspace): edição → estilos (C4.2/C4.3) | 12.48 ms | 24.08 ms | 138.89 ms | 400 |
| markdown | 1 MiB | apagar (backspace): └ reparse incremental | 6.44 ms | 16.97 ms | 120.99 ms | 400 |
| markdown | 1 MiB | apagar (backspace): └ injeções | 385.2 µs | 676.5 µs | 797.6 µs | 400 |
| markdown | 1 MiB | apagar (backspace): └ consulta do viewport | 159.8 µs | 209.9 µs | 238.4 µs | 400 |
| markdown | 1 MiB | colar 10 linhas / desfazer: thread principal (C4.1) | 5.4 µs | 11.2 µs | 20.1 µs | 400 |
| markdown | 1 MiB | colar 10 linhas / desfazer: edição → estilos (C4.2/C4.3) | 8.87 ms | 23.54 ms | 140.44 ms | 400 |
| markdown | 1 MiB | colar 10 linhas / desfazer: └ reparse incremental | 3.35 ms | 16.50 ms | 122.44 ms | 400 |
| markdown | 1 MiB | colar 10 linhas / desfazer: └ injeções | 274.1 µs | 305.7 µs | 332.9 µs | 400 |
| markdown | 1 MiB | colar 10 linhas / desfazer: └ consulta do viewport | 174.2 µs | 227.0 µs | 247.7 µs | 400 |
| swift | 1 MiB | digitar com pares automáticos: thread principal (C4.1) | 916 ns | 5.4 µs | 10.2 µs | 400 |
| swift | 1 MiB | digitar com pares automáticos: edição → estilos (C4.2/C4.3) | 1.49 ms | 2.19 ms | 5.01 ms | 400 |
| swift | 1 MiB | digitar com pares automáticos: └ reparse incremental | 1.17 ms | 1.80 ms | 4.46 ms | 400 |
| swift | 1 MiB | digitar com pares automáticos: └ consulta do viewport | 202.6 µs | 276.1 µs | 290.3 µs | 400 |
| swift | 1 MiB | digitar sem pares automáticos: thread principal (C4.1) | 875 ns | 2.7 µs | 8.0 µs | 400 |
| swift | 1 MiB | digitar sem pares automáticos: edição → estilos (C4.2/C4.3) | 1.49 ms | 2.04 ms | 5.30 ms | 400 |
| swift | 1 MiB | digitar sem pares automáticos: └ reparse incremental | 1.19 ms | 1.70 ms | 4.74 ms | 400 |
| swift | 1 MiB | digitar sem pares automáticos: └ consulta do viewport | 198.8 µs | 246.3 µs | 277.8 µs | 400 |
| swift | 1 MiB | apagar (backspace): thread principal (C4.1) | 1.2 µs | 5.6 µs | 24.0 µs | 400 |
| swift | 1 MiB | apagar (backspace): edição → estilos (C4.2/C4.3) | 1.64 ms | 236.29 ms | 310.57 ms | 400 |
| swift | 1 MiB | apagar (backspace): └ reparse incremental | 1.35 ms | 221.45 ms | 304.69 ms | 400 |
| swift | 1 MiB | apagar (backspace): └ consulta do viewport | 167.4 µs | 11.69 ms | 12.35 ms | 400 |
| swift | 1 MiB | colar 10 linhas / desfazer: thread principal (C4.1) | 1.1 µs | 5.1 µs | 12.0 µs | 400 |
| swift | 1 MiB | colar 10 linhas / desfazer: edição → estilos (C4.2/C4.3) | 1.33 ms | 1.69 ms | 4.79 ms | 400 |
| swift | 1 MiB | colar 10 linhas / desfazer: └ reparse incremental | 1.05 ms | 1.35 ms | 4.27 ms | 400 |
| swift | 1 MiB | colar 10 linhas / desfazer: └ consulta do viewport | 180.0 µs | 257.2 µs | 268.2 µs | 400 |
| typescript | linha de 100 mil caracteres | digitar com pares automáticos: thread principal (C4.1) | 834 ns | 3.5 µs | 6.9 µs | 400 |
| typescript | linha de 100 mil caracteres | digitar com pares automáticos: edição → estilos (C4.2/C4.3) | 3.95 ms | 5.27 ms | 8.95 ms | 400 |
| typescript | linha de 100 mil caracteres | digitar com pares automáticos: └ reparse incremental | 2.22 ms | 3.41 ms | 6.73 ms | 400 |
| typescript | linha de 100 mil caracteres | digitar com pares automáticos: └ consulta do viewport | 1.54 ms | 1.69 ms | 2.50 ms | 400 |
| typescript | linha de 100 mil caracteres | digitar sem pares automáticos: thread principal (C4.1) | 875 ns | 4.9 µs | 8.8 µs | 400 |
| typescript | linha de 100 mil caracteres | digitar sem pares automáticos: edição → estilos (C4.2/C4.3) | 4.20 ms | 8.64 ms | 9.92 ms | 400 |
| typescript | linha de 100 mil caracteres | digitar sem pares automáticos: └ reparse incremental | 2.43 ms | 6.47 ms | 7.36 ms | 400 |
| typescript | linha de 100 mil caracteres | digitar sem pares automáticos: └ consulta do viewport | 1.53 ms | 1.72 ms | 2.44 ms | 400 |
| typescript | linha de 100 mil caracteres | apagar (backspace): thread principal (C4.1) | 1.2 µs | 8.9 µs | 14.0 µs | 400 |
| typescript | linha de 100 mil caracteres | apagar (backspace): edição → estilos (C4.2/C4.3) | 4.37 ms | 8.71 ms | 10.52 ms | 400 |
| typescript | linha de 100 mil caracteres | apagar (backspace): └ reparse incremental | 2.63 ms | 6.36 ms | 7.47 ms | 400 |
| typescript | linha de 100 mil caracteres | apagar (backspace): └ consulta do viewport | 1.51 ms | 1.80 ms | 3.04 ms | 400 |
| typescript | linha de 100 mil caracteres | colar 10 linhas / desfazer: thread principal (C4.1) | 1.0 µs | 3.9 µs | 12.5 µs | 400 |
| typescript | linha de 100 mil caracteres | colar 10 linhas / desfazer: edição → estilos (C4.2/C4.3) | 1.57 ms | 1.71 ms | 1.87 ms | 400 |
| typescript | linha de 100 mil caracteres | colar 10 linhas / desfazer: └ reparse incremental | 23.1 µs | 36.1 µs | 50.6 µs | 400 |
| typescript | linha de 100 mil caracteres | colar 10 linhas / desfazer: └ consulta do viewport | 1.54 ms | 1.67 ms | 1.82 ms | 400 |

### Pior caso — edições que mudam a interpretação do resto do documento

| Linguagem | Documento | Cenário | p50 | p99 | máx | amostras |
| --- | --- | --- | --- | --- | --- | --- |
| rust | 1 MiB | abrir comentário de bloco `/*` no início: edição → estilos | 18.27 ms | 18.54 ms | 18.54 ms | 10 |
| rust | 1 MiB | abrir comentário de bloco `/*`: desfazer → estilos | 102.15 ms | 103.77 ms | 103.77 ms | 10 |
| rust | 1 MiB | abrir string `"` no início: edição → estilos | 2.38 ms | 3.61 ms | 3.61 ms | 10 |
| rust | 1 MiB | abrir string `"`: desfazer → estilos | 2.51 ms | 2.61 ms | 2.61 ms | 10 |
| typescript | 1 MiB | abrir comentário de bloco `/*` no início: edição → estilos | 1.52 ms | 1.93 ms | 1.93 ms | 10 |
| typescript | 1 MiB | abrir comentário de bloco `/*`: desfazer → estilos | 1.97 ms | 2.00 ms | 2.00 ms | 10 |
| typescript | 1 MiB | abrir string `"` no início: edição → estilos | 1.64 ms | 2.14 ms | 2.14 ms | 10 |
| typescript | 1 MiB | abrir string `"`: desfazer → estilos | 1.69 ms | 1.94 ms | 1.94 ms | 10 |
| markdown | 1 MiB | abrir bloco de código ``` no início: edição → estilos | 26.39 ms | 152.58 ms | 152.58 ms | 10 |
| markdown | 1 MiB | abrir bloco de código ```: desfazer → estilos | 18.50 ms | 27.28 ms | 27.28 ms | 10 |
| markdown | 1 MiB | abrir comentário HTML no início: edição → estilos | 361.88 ms | 368.36 ms | 368.36 ms | 10 |
| markdown | 1 MiB | abrir comentário HTML: desfazer → estilos | 569.20 ms | 578.17 ms | 578.17 ms | 10 |
| swift | 1 MiB | abrir comentário de bloco `/*` no início: edição → estilos | 12.40 ms | 15.70 ms | 15.70 ms | 10 |
| swift | 1 MiB | abrir comentário de bloco `/*`: desfazer → estilos | 1.43 ms | 2.53 ms | 2.53 ms | 10 |
| swift | 1 MiB | abrir string `"` no início: edição → estilos | 1.65 ms | 5.09 ms | 5.09 ms | 10 |
| swift | 1 MiB | abrir string `"`: desfazer → estilos | 1.61 ms | 1.71 ms | 1.71 ms | 10 |

### Rolagem — nova consulta de viewport, sem reparse

| Linguagem | Documento | Cenário | p50 | p99 | máx | amostras |
| --- | --- | --- | --- | --- | --- | --- |
| rust | 1 MiB | rolar → estilos do novo viewport | 198.8 µs | 261.0 µs | 277.7 µs | 200 |
| rust | 1 MiB | └ consulta do viewport | 195.1 µs | 251.2 µs | 258.8 µs | 200 |
| typescript | 1 MiB | rolar → estilos do novo viewport | 227.5 µs | 286.2 µs | 317.6 µs | 200 |
| typescript | 1 MiB | └ consulta do viewport | 224.3 µs | 278.6 µs | 311.9 µs | 200 |
| markdown | 1 MiB | rolar → estilos do novo viewport | 148.9 µs | 174.2 µs | 220.5 µs | 200 |
| markdown | 1 MiB | └ consulta do viewport | 146.2 µs | 171.0 µs | 213.5 µs | 200 |
| swift | 1 MiB | rolar → estilos do novo viewport | 173.8 µs | 239.1 µs | 270.4 µs | 200 |
| swift | 1 MiB | └ consulta do viewport | 170.5 µs | 230.2 µs | 264.3 µs | 200 |
| typescript | linha de 100 mil caracteres | rolar na horizontal → estilos da nova janela | 1.53 ms | 1.79 ms | 2.48 ms | 200 |
| typescript | linha de 100 mil caracteres | └ consulta do viewport | 1.52 ms | 1.78 ms | 2.48 ms | 200 |

### Formato dos spans para a fronteira (viewport de 60 linhas)

| Linguagem | Documento | spans | bytes do viewport | empacotado | UTF-8: empacotar p50 | UTF-16: empacotar p50 | UTF-16: p99 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| rust | 1 MiB | 374 | 1912 | 4504 bytes | 542 ns | 2.0 µs | 2.1 µs |
| typescript | 1 MiB | 414 | 1938 | 4984 bytes | 583 ns | 2.0 µs | 2.9 µs |
| markdown | 1 MiB | 225 | 1307 | 2716 bytes | 333 ns | 1.2 µs | 1.2 µs |
| swift | 1 MiB | 371 | 1797 | 4468 bytes | 541 ns | 2.0 µs | 2.2 µs |
| typescript | linha de 100 mil caracteres | 2772 | 8192 | 33280 bytes | 3.7 µs | 11.8 µs | 12.6 µs |

### Digitação contínua em ritmo fixo — políticas de cancelamento

| Linguagem | Documento | Cenário | p50 | p99 | máx | amostras |
| --- | --- | --- | --- | --- | --- | --- |
| rust | 1 MiB (1 tecla a cada 2 ms) | cancelar sempre: tecla → estilos que a incluem (2 resultados, 999 cancelados) | 1004.09 ms | 1982.24 ms | 2002.65 ms | 1000 |
| rust | 1 MiB (1 tecla a cada 2 ms) | cancelar sempre: thread principal por tecla (C4.1) | 1.2 µs | 5.7 µs | 14.3 µs | 1000 |
| rust | 1 MiB (1 tecla a cada 2 ms) | cancelar sempre: spans do quadro (deslocar + recortar) | 252.7 µs | 500.8 µs | 510.3 µs | 1999 |
| rust | 1 MiB (1 tecla a cada 2 ms) | anti-inanição (padrão): tecla → estilos que a incluem (539 resultados, 44 cancelados) | 6.00 ms | 103.99 ms | 123.99 ms | 1000 |
| rust | 1 MiB (1 tecla a cada 2 ms) | anti-inanição (padrão): thread principal por tecla (C4.1) | 1.2 µs | 3.5 µs | 12.2 µs | 1000 |
| rust | 1 MiB (1 tecla a cada 2 ms) | anti-inanição (padrão): spans do quadro (deslocar + recortar) | 2.6 µs | 15.5 µs | 26.2 µs | 1999 |
| rust | 1 MiB (1 tecla a cada 30 ms) | cancelar sempre: tecla → estilos que a incluem (177 resultados, 24 cancelados) | 10.45 ms | 189.96 ms | 190.45 ms | 200 |
| rust | 1 MiB (1 tecla a cada 30 ms) | cancelar sempre: thread principal por tecla (C4.1) | 12.4 µs | 29.2 µs | 37.0 µs | 200 |
| rust | 1 MiB (1 tecla a cada 30 ms) | cancelar sempre: spans do quadro (deslocar + recortar) | 2.5 µs | 10.5 µs | 41.6 µs | 800 |
| rust | 1 MiB (1 tecla a cada 30 ms) | anti-inanição (padrão): tecla → estilos que a incluem (173 resultados, 26 cancelados) | 10.45 ms | 130.10 ms | 159.78 ms | 200 |
| rust | 1 MiB (1 tecla a cada 30 ms) | anti-inanição (padrão): thread principal por tecla (C4.1) | 10.9 µs | 38.4 µs | 366.5 µs | 200 |
| rust | 1 MiB (1 tecla a cada 30 ms) | anti-inanição (padrão): spans do quadro (deslocar + recortar) | 2.1 µs | 10.5 µs | 1.29 ms | 802 |

### C4.4 — Parse inicial (tempo e memória da árvore)

| Linguagem | Documento | p50 | máx | amostras | memória da árvore | × o texto | trechos injetados |
| --- | --- | --- | --- | --- | --- | --- | --- |
| rust | 10 MiB | 1051.38 ms | 1381.51 ms | 5 | 423.2 MiB | 42.3× | 0 |

### C4.1 / C4.2 / C4.3 — Edição sequencial: custo na thread principal e latência até os estilos

| Linguagem | Documento | Cenário | p50 | p99 | máx | amostras |
| --- | --- | --- | --- | --- | --- | --- |
| rust | 10 MiB | digitar com pares automáticos: thread principal (C4.1) | 4.5 µs | 17.1 µs | 177.0 µs | 130 |
| rust | 10 MiB | digitar com pares automáticos: edição → estilos (C4.2/C4.3) | 45.37 ms | 62.11 ms | 172.45 ms | 130 |
| rust | 10 MiB | digitar com pares automáticos: └ reparse incremental | 42.13 ms | 58.36 ms | 168.37 ms | 130 |
| rust | 10 MiB | digitar com pares automáticos: └ consulta do viewport | 285.3 µs | 388.1 µs | 408.9 µs | 130 |
| rust | 10 MiB | digitar sem pares automáticos: thread principal (C4.1) | 4.4 µs | 9.9 µs | 17.2 µs | 119 |
| rust | 10 MiB | digitar sem pares automáticos: edição → estilos (C4.2/C4.3) | 47.67 ms | 139.20 ms | 141.68 ms | 119 |
| rust | 10 MiB | digitar sem pares automáticos: └ reparse incremental | 44.09 ms | 120.22 ms | 126.12 ms | 119 |
| rust | 10 MiB | digitar sem pares automáticos: └ consulta do viewport | 285.8 µs | 365.8 µs | 401.9 µs | 119 |
| rust | 10 MiB | apagar (backspace): thread principal (C4.1) | 4.5 µs | 15.6 µs | 76.5 µs | 63 |
| rust | 10 MiB | apagar (backspace): edição → estilos (C4.2/C4.3) | 53.20 ms | 955.60 ms | 1129.69 ms | 63 |
| rust | 10 MiB | apagar (backspace): └ reparse incremental | 48.27 ms | 774.21 ms | 1048.76 ms | 63 |
| rust | 10 MiB | apagar (backspace): └ consulta do viewport | 280.3 µs | 433.6 µs | 463.9 µs | 63 |
| rust | 10 MiB | colar 10 linhas / desfazer: thread principal (C4.1) | 10.0 µs | 19.0 µs | 21.9 µs | 139 |
| rust | 10 MiB | colar 10 linhas / desfazer: edição → estilos (C4.2/C4.3) | 42.03 ms | 69.70 ms | 124.58 ms | 139 |
| rust | 10 MiB | colar 10 linhas / desfazer: └ reparse incremental | 39.74 ms | 63.04 ms | 121.12 ms | 139 |
| rust | 10 MiB | colar 10 linhas / desfazer: └ consulta do viewport | 267.0 µs | 334.4 µs | 450.4 µs | 139 |

### Pior caso — edições que mudam a interpretação do resto do documento

| Linguagem | Documento | Cenário | p50 | p99 | máx | amostras |
| --- | --- | --- | --- | --- | --- | --- |
| rust | 10 MiB | abrir comentário de bloco `/*` no início: edição → estilos | 185.37 ms | 190.93 ms | 190.93 ms | 10 |
| rust | 10 MiB | abrir comentário de bloco `/*`: desfazer → estilos | 1031.36 ms | 1136.78 ms | 1136.78 ms | 10 |
| rust | 10 MiB | abrir string `"` no início: edição → estilos | 36.39 ms | 46.31 ms | 46.31 ms | 10 |
| rust | 10 MiB | abrir string `"`: desfazer → estilos | 41.72 ms | 54.55 ms | 54.55 ms | 10 |

### Rolagem — nova consulta de viewport, sem reparse

| Linguagem | Documento | Cenário | p50 | p99 | máx | amostras |
| --- | --- | --- | --- | --- | --- | --- |
| rust | 10 MiB | rolar → estilos do novo viewport | 199.2 µs | 243.9 µs | 255.0 µs | 200 |
| rust | 10 MiB | └ consulta do viewport | 195.8 µs | 239.6 µs | 248.6 µs | 200 |

### Digitação contínua em ritmo fixo — documento grande

| Linguagem | Documento | Cenário | p50 | p99 | máx | amostras |
| --- | --- | --- | --- | --- | --- | --- |
| rust | 10 MiB (1 tecla a cada 30 ms) | cancelar sempre: tecla → estilos que a incluem (2 resultados, 149 cancelados) | 2295.51 ms | 4485.99 ms | 4517.36 ms | 150 |
| rust | 10 MiB (1 tecla a cada 30 ms) | cancelar sempre: thread principal por tecla (C4.1) | 5.7 µs | 17.9 µs | 18.4 µs | 150 |
| rust | 10 MiB (1 tecla a cada 30 ms) | cancelar sempre: spans do quadro (deslocar + recortar) | 41.2 µs | 210.1 µs | 4.58 ms | 597 |
| rust | 10 MiB (1 tecla a cada 30 ms) | anti-inanição (padrão): tecla → estilos que a incluem (45 resultados, 86 cancelados) | 110.28 ms | 290.94 ms | 299.96 ms | 150 |
| rust | 10 MiB (1 tecla a cada 30 ms) | anti-inanição (padrão): thread principal por tecla (C4.1) | 5.5 µs | 16.9 µs | 17.4 µs | 150 |
| rust | 10 MiB (1 tecla a cada 30 ms) | anti-inanição (padrão): spans do quadro (deslocar + recortar) | 4.9 µs | 11.8 µs | 30.5 µs | 599 |
