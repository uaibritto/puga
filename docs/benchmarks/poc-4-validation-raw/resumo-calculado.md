# Resumo calculado das séries brutas

Percentil: posto mais próximo (índice = ⌈p·n⌉ − 1). p50 com n ≥ 5, p95 com n ≥ 20, p99 com n ≥ 100; abaixo disso, "máx de n".

### T1 — Edição em posições válidas (sintético, 4 linguagens)

**Edição → estilos, por tecla** (sem aquecimento; 3 execuções juntas):

| Linguagem | Documento | Modo | p50 | p95 | p99 | máx | n | Pior posição | Por execução | Critério C4.2 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| markdown | sintetico-1MiB | com_pares | 6.47 ms | 13.51 ms | 18.37 ms | 28.40 ms | 1275 | 25%: p95 18.33 ms | e1: p95 14.16 ms, p99 18.37 ms; e2: p95 13.19 ms, p99 18.30 ms; e3: p95 12.62 ms, p99 18.49 ms | REPROVADO |
| markdown | sintetico-1MiB | sem_pares | 5.51 ms | 10.29 ms | 15.90 ms | 18.68 ms | 1326 | 50%: p95 11.27 ms | e1: p95 10.67 ms, p99 15.83 ms; e2: p95 10.29 ms, p99 16.39 ms; e3: p95 10.19 ms, p99 15.90 ms | (insumo, sem critério) |
| rust | sintetico-1MiB | com_pares | 2.72 ms | 3.80 ms | 4.96 ms | 7.90 ms | 1965 | 99%: p95 4.33 ms | e1: p95 4.05 ms, p99 5.54 ms; e2: p95 3.36 ms, p99 4.62 ms; e3: p95 3.42 ms, p99 4.67 ms | APROVADO |
| rust | sintetico-1MiB | sem_pares | 2.75 ms | 11.90 ms | 74.29 ms | 193.57 ms | 2043 | 1%: p95 18.89 ms | e1: p95 13.27 ms, p99 76.45 ms; e2: p95 11.24 ms, p99 74.29 ms; e3: p95 11.43 ms, p99 74.52 ms | (insumo, sem critério) |
| swift | sintetico-1MiB | com_pares | 1.40 ms | 2.06 ms | 121.62 ms | 275.67 ms | 1740 | 75%: p95 113.66 ms | e1: p95 2.28 ms, p99 121.88 ms; e2: p95 1.99 ms, p99 121.62 ms; e3: p95 1.95 ms, p99 121.79 ms | PARCIAL (posição fora: 75%) |
| swift | sintetico-1MiB | sem_pares | 1.42 ms | 8.76 ms | 115.27 ms | 142.68 ms | 1818 | 75%: p95 115.02 ms | e1: p95 8.92 ms, p99 115.87 ms; e2: p95 8.70 ms, p99 114.55 ms; e3: p95 8.76 ms, p99 114.55 ms | (insumo, sem critério) |
| typescript | sintetico-1MiB | com_pares | 1.78 ms | 106.60 ms | 315.60 ms | 330.56 ms | 2043 | 25%: p95 315.43 ms | e1: p95 106.66 ms, p99 315.97 ms; e2: p95 106.45 ms, p99 315.43 ms; e3: p95 106.70 ms, p99 315.65 ms | REPROVADO |
| typescript | sintetico-1MiB | sem_pares | 1.80 ms | 314.28 ms | 316.78 ms | 331.37 ms | 2124 | 25%: p95 316.51 ms | e1: p95 314.28 ms, p99 316.51 ms; e2: p95 314.24 ms, p99 316.51 ms; e3: p95 314.65 ms, p99 316.84 ms | (insumo, sem critério) |

**Thread principal por tecla (C4.1, edição sequencial):**

| Linguagem | Documento | Modo | p50 | p95 | p99 | máx | n |
| --- | --- | --- | --- | --- | --- | --- | --- |
| markdown | sintetico-1MiB | com_pares | 1.7 µs | 5.1 µs | 6.0 µs | 9.0 µs | 1275 |
| markdown | sintetico-1MiB | sem_pares | 1.5 µs | 5.0 µs | 5.7 µs | 21.6 µs | 1326 |
| rust | sintetico-1MiB | com_pares | 1.4 µs | 4.1 µs | 6.0 µs | 13.2 µs | 1965 |
| rust | sintetico-1MiB | sem_pares | 1.4 µs | 4.2 µs | 5.7 µs | 31.3 µs | 2043 |
| swift | sintetico-1MiB | com_pares | 1.3 µs | 3.2 µs | 5.9 µs | 72.5 µs | 1740 |
| swift | sintetico-1MiB | sem_pares | 1.3 µs | 2.8 µs | 5.1 µs | 27.1 µs | 1818 |
| typescript | sintetico-1MiB | com_pares | 1.2 µs | 3.4 µs | 6.3 µs | 17.5 µs | 2043 |
| typescript | sintetico-1MiB | sem_pares | 1.2 µs | 3.6 µs | 6.0 µs | 7.7 µs | 2124 |

**Outras edições (insumo, sem critério):**

| Linguagem | Documento | Tipo | p50 | p95 | p99 | máx | n |
| --- | --- | --- | --- | --- | --- | --- | --- |
| markdown | sintetico-1MiB | apagar_delimitador | 21.68 ms | 29.18 ms | máx de 90: 117.85 ms | 117.85 ms | 90 |
| markdown | sintetico-1MiB | apagar_linha | 7.86 ms | 35.59 ms | máx de 90: 136.53 ms | 136.53 ms | 90 |
| markdown | sintetico-1MiB | desfazer_delimitador | 18.02 ms | 24.25 ms | máx de 90: 35.73 ms | 35.73 ms | 90 |
| rust | sintetico-1MiB | apagar_delimitador | 4.67 ms | 179.19 ms | máx de 90: 187.71 ms | 187.71 ms | 90 |
| rust | sintetico-1MiB | apagar_linha | 4.17 ms | 6.04 ms | máx de 90: 18.32 ms | 18.32 ms | 90 |
| rust | sintetico-1MiB | desfazer_delimitador | 3.00 ms | 138.76 ms | máx de 90: 144.14 ms | 144.14 ms | 90 |
| swift | sintetico-1MiB | apagar_delimitador | 3.80 ms | 276.12 ms | máx de 90: 378.08 ms | 378.08 ms | 90 |
| swift | sintetico-1MiB | apagar_linha | 2.18 ms | 2.47 ms | máx de 90: 5.08 ms | 5.08 ms | 90 |
| swift | sintetico-1MiB | desfazer_delimitador | 1.56 ms | 87.66 ms | máx de 90: 116.67 ms | 116.67 ms | 90 |
| typescript | sintetico-1MiB | apagar_delimitador | 1.92 ms | 236.27 ms | máx de 90: 469.02 ms | 469.02 ms | 90 |
| typescript | sintetico-1MiB | apagar_linha | 2.94 ms | 3.24 ms | máx de 90: 3.29 ms | 3.29 ms | 90 |
| typescript | sintetico-1MiB | desfazer_delimitador | 1.86 ms | 25.80 ms | máx de 90: 50.28 ms | 50.28 ms | 90 |

**Primeira edição depois de abrir (fora dos percentis):**

| Execução | Linguagem | Documento | Edição → estilos | Reparse |
| --- | --- | --- | --- | --- |
| 1 | rust | sintetico-1MiB | 6.06 ms | 5.52 ms |
| 1 | typescript | sintetico-1MiB | 2.49 ms | 2.05 ms |
| 1 | markdown | sintetico-1MiB | 134.58 ms | 121.63 ms |
| 1 | swift | sintetico-1MiB | 5.05 ms | 4.50 ms |
| 2 | rust | sintetico-1MiB | 4.21 ms | 3.73 ms |
| 2 | typescript | sintetico-1MiB | 2.56 ms | 2.09 ms |
| 2 | markdown | sintetico-1MiB | 136.53 ms | 123.49 ms |
| 2 | swift | sintetico-1MiB | 5.03 ms | 4.50 ms |
| 3 | rust | sintetico-1MiB | 5.06 ms | 4.57 ms |
| 3 | typescript | sintetico-1MiB | 2.47 ms | 2.02 ms |
| 3 | markdown | sintetico-1MiB | 135.49 ms | 122.59 ms |
| 3 | swift | sintetico-1MiB | 5.08 ms | 4.53 ms |

**Resultados destrutivos na digitação (zero spans ou queda > 50% dos bytes com estilo do viewport):**

| Linguagem | Documento | Modo | Teclas destrutivas | Teclas | Fração |
| --- | --- | --- | --- | --- | --- |
| markdown | sintetico-1MiB | com_pares | 0 | 1302 | 0.00% |
| markdown | sintetico-1MiB | sem_pares | 0 | 1326 | 0.00% |
| rust | sintetico-1MiB | com_pares | 0 | 1992 | 0.00% |
| rust | sintetico-1MiB | sem_pares | 0 | 2043 | 0.00% |
| swift | sintetico-1MiB | com_pares | 0 | 1767 | 0.00% |
| swift | sintetico-1MiB | sem_pares | 0 | 1818 | 0.00% |
| typescript | sintetico-1MiB | com_pares | 0 | 2070 | 0.00% |
| typescript | sintetico-1MiB | sem_pares | 0 | 2124 | 0.00% |

**Linhas redigitadas:**

| Linguagem | Documento | Linhas × modos | Documento com erro antes | Texto restaurado | Válido depois |
| --- | --- | --- | --- | --- | --- |
| markdown | sintetico-1MiB | 90 | 0 | 90 | 90 |
| rust | sintetico-1MiB | 90 | 0 | 90 | 90 |
| swift | sintetico-1MiB | 90 | 0 | 90 | 90 |
| typescript | sintetico-1MiB | 90 | 0 | 90 | 90 |

### T2 — Arquivos reais (Rust, Markdown, Swift)

**Edição → estilos, por tecla** (sem aquecimento; 3 execuções juntas):

| Linguagem | Documento | Modo | p50 | p95 | p99 | máx | n | Pior posição | Por execução | Critério C4.2 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| markdown | libc/CHANGELOG.md | com_pares | 567.0 µs | 625.9 µs | 876.0 µs | 5.16 ms | 1995 | 50%: p95 629.7 µs | e1: p95 628.5 µs, p99 876.0 µs; e2: p95 618.5 µs, p99 873.0 µs; e3: p95 627.2 µs, p99 876.2 µs | APROVADO |
| markdown | libc/CHANGELOG.md | sem_pares | 565.5 µs | 626.2 µs | 973.4 µs | 4.80 ms | 2067 | 50%: p95 632.0 µs | e1: p95 628.3 µs, p99 994.9 µs; e2: p95 624.5 µs, p99 983.2 µs; e3: p95 626.6 µs, p99 973.4 µs | (insumo, sem critério) |
| markdown | rust/releases.md | com_pares | 48.16 ms | 108.35 ms | 113.54 ms | 127.97 ms | 1491 | 75%: p95 112.01 ms | e1: p95 108.01 ms, p99 116.21 ms; e2: p95 108.44 ms, p99 111.29 ms; e3: p95 108.36 ms, p99 111.04 ms | REPROVADO |
| markdown | rust/releases.md | sem_pares | 48.17 ms | 107.96 ms | 108.87 ms | 109.97 ms | 1542 | 75%: p95 108.59 ms | e1: p95 107.68 ms, p99 108.48 ms; e2: p95 108.07 ms, p99 108.55 ms; e3: p95 108.01 ms, p99 108.94 ms | (insumo, sem critério) |
| rust | js-sys/lib.rs | com_pares | 545.8 µs | 652.9 µs | 781.8 µs | 803.8 µs | 1089 | 75%: p95 785.7 µs | e1: p95 659.7 µs, p99 781.2 µs; e2: p95 640.5 µs, p99 795.5 µs; e3: p95 642.4 µs, p99 781.8 µs | APROVADO |
| rust | js-sys/lib.rs | sem_pares | 1.15 ms | 1.37 ms | 28.17 ms | 37.13 ms | 1155 | 50%: p95 19.17 ms | e1: p95 1.38 ms, p99 28.30 ms; e2: p95 1.38 ms, p99 28.12 ms; e3: p95 1.34 ms, p99 27.88 ms | (insumo, sem critério) |
| rust | unicode-width/tables_test.rs | com_pares | 15.73 ms | 16.36 ms | 17.24 ms | 18.77 ms | 864 | 75%: p95 16.81 ms | e1: p95 16.08 ms, p99 17.05 ms; e2: p95 16.34 ms, p99 17.43 ms; e3: p95 16.41 ms, p99 17.45 ms | REPROVADO |
| rust | unicode-width/tables_test.rs | sem_pares | 15.55 ms | 40.41 ms | 41.36 ms | 42.90 ms | 915 | 25%: p95 41.17 ms | e1: p95 40.33 ms, p99 41.64 ms; e2: p95 40.42 ms, p99 41.13 ms; e3: p95 40.39 ms, p99 41.30 ms | (insumo, sem critério) |
| rust | windows-sys/Win32/Foundation/mod.rs | com_pares | 3.22 ms | 3.40 ms | 3.91 ms | 4.65 ms | 1929 | 50%: p95 3.51 ms | e1: p95 3.40 ms, p99 3.96 ms; e2: p95 3.39 ms, p99 3.91 ms; e3: p95 3.41 ms, p99 3.86 ms | APROVADO |
| rust | windows-sys/Win32/Foundation/mod.rs | sem_pares | 3.23 ms | 3.44 ms | 3.90 ms | 4.24 ms | 1956 | 50%: p95 3.46 ms | e1: p95 3.45 ms, p99 3.99 ms; e2: p95 3.44 ms, p99 3.90 ms; e3: p95 3.45 ms, p99 3.81 ms | (insumo, sem critério) |
| swift | SwiftUI.swiftinterface | com_pares | 326.30 ms | 330.12 ms | 342.58 ms | 448.82 ms | 1479 | 25%: p95 333.56 ms | e1: p95 327.16 ms, p99 328.55 ms; e2: p95 338.62 ms, p99 353.80 ms; e3: p95 329.57 ms, p99 330.79 ms | REPROVADO |
| swift | SwiftUI.swiftinterface | sem_pares | 327.23 ms | 344.01 ms | 351.80 ms | 719.44 ms | 1539 | 25%: p95 345.03 ms | e1: p95 342.25 ms, p99 343.73 ms; e2: p95 345.08 ms, p99 364.09 ms; e3: p95 344.57 ms, p99 346.15 ms | (insumo, sem critério) |
| swift | SwiftUICore.swiftinterface | com_pares | 527.68 ms | 532.51 ms | 542.85 ms | 656.96 ms | 1386 | 50%: p95 538.26 ms | e1: p95 530.92 ms, p99 536.91 ms; e2: p95 530.32 ms, p99 531.88 ms; e3: p95 536.53 ms, p99 563.65 ms | REPROVADO |
| swift | SwiftUICore.swiftinterface | sem_pares | 527.69 ms | 533.76 ms | 558.92 ms | 1105.27 ms | 1413 | 50%: p95 543.91 ms | e1: p95 532.90 ms, p99 586.64 ms; e2: p95 531.68 ms, p99 581.26 ms; e3: p95 537.50 ms, p99 548.38 ms | (insumo, sem critério) |

**Thread principal por tecla (C4.1, edição sequencial):**

| Linguagem | Documento | Modo | p50 | p95 | p99 | máx | n |
| --- | --- | --- | --- | --- | --- | --- | --- |
| markdown | libc/CHANGELOG.md | com_pares | 1.0 µs | 1.5 µs | 2.4 µs | 26.9 µs | 1995 |
| markdown | libc/CHANGELOG.md | sem_pares | 1.0 µs | 1.4 µs | 2.5 µs | 8.4 µs | 2067 |
| markdown | rust/releases.md | com_pares | 3.1 µs | 6.5 µs | 7.2 µs | 11.3 µs | 1491 |
| markdown | rust/releases.md | sem_pares | 3.0 µs | 6.3 µs | 7.0 µs | 11.9 µs | 1542 |
| rust | js-sys/lib.rs | com_pares | 1.2 µs | 1.7 µs | 2.6 µs | 5.0 µs | 1089 |
| rust | js-sys/lib.rs | sem_pares | 1.2 µs | 2.1 µs | 4.9 µs | 26.2 µs | 1155 |
| rust | unicode-width/tables_test.rs | com_pares | 2.5 µs | 6.3 µs | 6.8 µs | 13.5 µs | 864 |
| rust | unicode-width/tables_test.rs | sem_pares | 2.5 µs | 6.1 µs | 6.6 µs | 9.6 µs | 915 |
| rust | windows-sys/Win32/Foundation/mod.rs | com_pares | 1.2 µs | 1.8 µs | 3.6 µs | 6.5 µs | 1929 |
| rust | windows-sys/Win32/Foundation/mod.rs | sem_pares | 1.2 µs | 1.9 µs | 4.1 µs | 13.2 µs | 1956 |
| swift | SwiftUI.swiftinterface | com_pares | 4.6 µs | 7.7 µs | 8.8 µs | 39.8 µs | 1479 |
| swift | SwiftUI.swiftinterface | sem_pares | 4.6 µs | 7.5 µs | 9.0 µs | 20.5 µs | 1539 |
| swift | SwiftUICore.swiftinterface | com_pares | 4.5 µs | 7.2 µs | 8.9 µs | 18.4 µs | 1386 |
| swift | SwiftUICore.swiftinterface | sem_pares | 4.6 µs | 7.2 µs | 8.7 µs | 16.5 µs | 1413 |

**Outras edições (insumo, sem critério):**

| Linguagem | Documento | Tipo | p50 | p95 | p99 | máx | n |
| --- | --- | --- | --- | --- | --- | --- | --- |
| markdown | libc/CHANGELOG.md | apagar_linha | 9.98 ms | 15.97 ms | máx de 54: 16.37 ms | 16.37 ms | 54 |
| markdown | rust/releases.md | apagar_linha | 50.30 ms | 123.65 ms | máx de 51: 123.96 ms | 123.96 ms | 51 |
| rust | js-sys/lib.rs | apagar_linha | 785.5 µs | 993.8 µs | máx de 51: 1.02 ms | 1.02 ms | 51 |
| rust | unicode-width/tables_test.rs | apagar_linha | 16.08 ms | 16.60 ms | máx de 54: 17.65 ms | 17.65 ms | 54 |
| rust | windows-sys/Win32/Foundation/mod.rs | apagar_linha | 3.70 ms | 3.85 ms | máx de 54: 3.93 ms | 3.93 ms | 54 |
| swift | SwiftUI.swiftinterface | apagar_linha | 327.25 ms | 339.65 ms | máx de 54: 340.49 ms | 340.49 ms | 54 |
| swift | SwiftUICore.swiftinterface | apagar_linha | 527.36 ms | 543.74 ms | máx de 54: 590.55 ms | 590.55 ms | 54 |

**Primeira edição depois de abrir (fora dos percentis):**

| Execução | Linguagem | Documento | Edição → estilos | Reparse |
| --- | --- | --- | --- | --- |
| 1 | rust | unicode-width/tables_test.rs | 12.48 ms | 11.30 ms |
| 1 | rust | windows-sys/Win32/Foundation/mod.rs | 3.80 ms | 3.34 ms |
| 1 | rust | js-sys/lib.rs | 1.00 ms | 767.6 µs |
| 1 | markdown | libc/CHANGELOG.md | 15.47 ms | 13.84 ms |
| 1 | swift | SwiftUI.swiftinterface | 339.65 ms | 331.26 ms |
| 1 | swift | SwiftUICore.swiftinterface | 544.69 ms | 533.60 ms |
| 2 | rust | unicode-width/tables_test.rs | 12.45 ms | 11.28 ms |
| 2 | rust | windows-sys/Win32/Foundation/mod.rs | 3.77 ms | 3.32 ms |
| 2 | rust | js-sys/lib.rs | 993.8 µs | 760.6 µs |
| 2 | markdown | libc/CHANGELOG.md | 15.84 ms | 14.17 ms |
| 2 | swift | SwiftUI.swiftinterface | 340.49 ms | 332.13 ms |
| 2 | swift | SwiftUICore.swiftinterface | 543.74 ms | 532.53 ms |
| 3 | rust | unicode-width/tables_test.rs | 12.62 ms | 11.44 ms |
| 3 | rust | windows-sys/Win32/Foundation/mod.rs | 3.76 ms | 3.31 ms |
| 3 | rust | js-sys/lib.rs | 1.02 ms | 779.6 µs |
| 3 | markdown | libc/CHANGELOG.md | 15.73 ms | 14.08 ms |
| 3 | swift | SwiftUI.swiftinterface | 340.03 ms | 331.70 ms |
| 3 | swift | SwiftUICore.swiftinterface | 542.12 ms | 531.04 ms |

**Resultados destrutivos na digitação (zero spans ou queda > 50% dos bytes com estilo do viewport):**

| Linguagem | Documento | Modo | Teclas destrutivas | Teclas | Fração |
| --- | --- | --- | --- | --- | --- |
| markdown | libc/CHANGELOG.md | com_pares | 0 | 2022 | 0.00% |
| markdown | libc/CHANGELOG.md | sem_pares | 0 | 2067 | 0.00% |
| markdown | rust/releases.md | com_pares | 0 | 1512 | 0.00% |
| markdown | rust/releases.md | sem_pares | 0 | 1542 | 0.00% |
| rust | js-sys/lib.rs | com_pares | 0 | 1116 | 0.00% |
| rust | js-sys/lib.rs | sem_pares | 6 | 1161 | 0.52% |
| rust | unicode-width/tables_test.rs | com_pares | 0 | 888 | 0.00% |
| rust | unicode-width/tables_test.rs | sem_pares | 0 | 915 | 0.00% |
| rust | windows-sys/Win32/Foundation/mod.rs | com_pares | 0 | 1956 | 0.00% |
| rust | windows-sys/Win32/Foundation/mod.rs | sem_pares | 0 | 1956 | 0.00% |
| swift | SwiftUI.swiftinterface | com_pares | 0 | 1506 | 0.00% |
| swift | SwiftUI.swiftinterface | sem_pares | 0 | 1539 | 0.00% |
| swift | SwiftUICore.swiftinterface | com_pares | 0 | 1413 | 0.00% |
| swift | SwiftUICore.swiftinterface | sem_pares | 9 | 1422 | 0.63% |

**Linhas redigitadas:**

| Linguagem | Documento | Linhas × modos | Documento com erro antes | Texto restaurado | Válido depois |
| --- | --- | --- | --- | --- | --- |
| markdown | libc/CHANGELOG.md | 54 | 0 | 54 | 54 |
| markdown | rust/releases.md | 54 | 0 | 54 | 54 |
| rust | js-sys/lib.rs | 54 | 54 | 54 | 0 |
| rust | unicode-width/tables_test.rs | 54 | 0 | 54 | 54 |
| rust | windows-sys/Win32/Foundation/mod.rs | 54 | 0 | 54 | 54 |
| swift | SwiftUI.swiftinterface | 54 | 54 | 54 | 0 |
| swift | SwiftUICore.swiftinterface | 54 | 54 | 54 | 0 |

**Arquivos (C4.4):**

| Linguagem | Arquivo | Bytes | Status | Parse inicial (mediana) | Árvore | Fator | Itens no nível superior | Bytes em ERROR |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| markdown | libc/CHANGELOG.md | 95528 | ok | 43.55 ms | 9.9 MiB | 108.5 | 1 | 0.00% |
| markdown | rust/releases.md | 931138 | ok | 479.01 ms | 80.4 MiB | 90.5 | 5 | 0.00% |
| rust | js-sys/lib.rs | 700982 | ok | 31.16 ms | 12.5 MiB | 18.8 | 739 | 0.40% |
| rust | unicode-width/tables_test.rs | 1371923 | ok | 144.37 ms | 80.8 MiB | 61.8 | 16 | 0.00% |
| rust | windows-sys/Win32/Foundation/mod.rs | 767348 | ok | 37.26 ms | 12.6 MiB | 17.2 | 10276 | 0.00% |
| swift | SwiftUI.swiftinterface | 1989564 | ok | 533.27 ms | 72.2 MiB | 38.1 | 9866 | 100.00% |
| swift | SwiftUICore.swiftinterface | 1486722 | ok | 712.03 ms | 58.6 MiB | 41.3 | 6610 | 100.00% |

**Rolagem (rolar → estilos):**

| Linguagem | Arquivo | p50 | p95 | p99 | máx | n |
| --- | --- | --- | --- | --- | --- | --- |
| markdown | libc/CHANGELOG.md | 396.2 µs | 623.7 µs | máx de 60: 662.2 µs | 662.2 µs | 60 |
| markdown | rust/releases.md | 220.2 µs | 428.4 µs | máx de 60: 461.9 µs | 461.9 µs | 60 |
| rust | js-sys/lib.rs | 134.0 µs | 162.0 µs | máx de 60: 183.8 µs | 183.8 µs | 60 |
| rust | unicode-width/tables_test.rs | 238.7 µs | 251.4 µs | máx de 60: 259.7 µs | 259.7 µs | 60 |
| rust | windows-sys/Win32/Foundation/mod.rs | 188.1 µs | 314.3 µs | máx de 60: 461.9 µs | 461.9 µs | 60 |
| swift | SwiftUI.swiftinterface | 1.18 ms | 1.28 ms | máx de 60: 1.44 ms | 1.44 ms | 60 |
| swift | SwiftUICore.swiftinterface | 801.6 µs | 870.2 µs | máx de 60: 909.3 µs | 909.3 µs | 60 |

### T4 — Memória

| Doc | Cenário | Texto | Base | Pico do kernel − base | Máx amostrado 1 ms − base | Regime / árvore (× texto) | Parse | Retido ao fechar | Obtido − em uso (malloc, ver ressalva) | Alocações vivas do Tree-sitter − base | Retido após a chamada | Retido após +2 s | Devolvido pela chamada | Reparse total |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| md1 | A | 1.0 MiB | 11.7 MiB | 115.6 MiB (115.6×) | 115.7 MiB | 115.6× / árvore 114.3× | 571.15 ms | — | — | — | — | — | — | — |
| md1 | B | 1.0 MiB | 11.7 MiB | 160.5 MiB (160.4×) | 160.5 MiB | 115.6× / árvore 114.3× | 576.09 ms | — | — | — | — | — | — | — |
| md1 | C | 1.0 MiB | 11.7 MiB | 178.4 MiB (178.3×) | 178.9 MiB | 115.6× / árvore 114.3× | 591.48 ms | — | — | — | — | — | — | abrir 396.81 ms, desfazer 596.59 ms |
| md1 | D | 1.0 MiB | 11.7 MiB | 160.5 MiB (160.4×) | 160.5 MiB | 115.5× / árvore 114.3× | 566.39 ms | 39.0 MiB | 178.8 MiB | 0.0 MiB | 39.0 MiB (24.3% do pico) | 39.0 MiB | 0.0 MiB | — |
| md1 | E | 1.0 MiB | 11.7 MiB | 160.5 MiB (160.4×) | 160.5 MiB | — | — | — | — | — | — | — | — | — |
| rust1 | A | 1.0 MiB | 5.0 MiB | 43.0 MiB (42.9×) | 43.1 MiB | 42.9× / árvore 42.6× | 112.33 ms | — | — | — | — | — | — | — |
| rust1 | B | 1.0 MiB | 5.0 MiB | 44.9 MiB (44.8×) | 45.0 MiB | 42.9× / árvore 42.6× | 113.24 ms | — | — | — | — | — | — | — |
| rust1 | C | 1.0 MiB | 5.0 MiB | 43.0 MiB (43.0×) | 43.1 MiB | 43.0× / árvore 42.6× | 113.12 ms | — | — | — | — | — | — | abrir 18.91 ms, desfazer 103.74 ms |
| rust1 | D | 1.0 MiB | 5.0 MiB | 44.8 MiB (44.8×) | 44.9 MiB | 43.0× / árvore 42.6× | 113.31 ms | 26.1 MiB | 58.9 MiB | 0.0 MiB | 26.1 MiB (58.2% do pico) | 26.1 MiB | 0.0 MiB | — |
| rust1 | E | 1.0 MiB | 5.0 MiB | 44.9 MiB (44.8×) | 44.9 MiB | — | — | — | — | — | — | — | — | — |
| rust10 | A | 10.0 MiB | 24.5 MiB | 426.5 MiB (42.6×) | 426.5 MiB | 42.6× / árvore 42.3× | 1076.69 ms | — | — | — | — | — | — | — |
| rust10 | B | 10.0 MiB | 24.4 MiB | 452.8 MiB (45.3×) | 458.6 MiB | 42.6× / árvore 42.3× | 1069.18 ms | — | — | — | — | — | — | — |
| rust10 | C | 10.0 MiB | 24.5 MiB | 426.6 MiB (42.6×) | 426.6 MiB | 42.6× / árvore 42.3× | 1102.44 ms | — | — | — | — | — | — | abrir 191.51 ms, desfazer 1053.97 ms |
| rust10 | D | 10.0 MiB | 24.5 MiB | 452.8 MiB (45.3×) | 458.5 MiB | 42.6× / árvore 42.3× | 1157.50 ms | 187.1 MiB | 453.4 MiB | 0.0 MiB | 187.1 MiB (41.3% do pico) | 187.1 MiB | 0.0 MiB | — |
| rust10 | E | 10.0 MiB | 24.6 MiB | 468.4 MiB (46.8×) | 483.1 MiB | — | — | — | — | — | — | — | — | — |
| rust4 | A | 4.0 MiB | 12.1 MiB | 171.1 MiB (42.8×) | 171.1 MiB | 42.8× / árvore 42.4× | 436.21 ms | — | — | — | — | — | — | — |
| rust4 | B | 4.0 MiB | 12.2 MiB | 176.9 MiB (44.2×) | 176.9 MiB | 42.8× / árvore 42.4× | 429.81 ms | — | — | — | — | — | — | — |
| rust4 | C | 4.0 MiB | 12.1 MiB | 171.1 MiB (42.8×) | 171.1 MiB | 42.8× / árvore 42.4× | 429.41 ms | — | — | — | — | — | — | abrir 77.96 ms, desfazer 413.15 ms |
| rust4 | D | 4.0 MiB | 12.2 MiB | 176.8 MiB (44.2×) | 176.9 MiB | 42.8× / árvore 42.4× | 430.82 ms | 56.1 MiB | 191.7 MiB | 0.0 MiB | 56.1 MiB (31.7% do pico) | 56.1 MiB | 0.0 MiB | — |
| rust4 | E | 4.0 MiB | 12.3 MiB | 177.2 MiB (44.3×) | 177.2 MiB | — | — | — | — | — | — | — | — | — |

**Critérios:**

- md1: retido depois da chamada de liberação e de 2 s = 24.3% do pico → LIMITAÇÃO (> 10%); alocações vivas do Tree-sitter depois de fechar = 0.0 MiB acima da base.
- md1 ciclos (E): alocações vivas do Tree-sitter acima da base depois de cada ciclo = 0.0 MiB, 0.0 MiB, 0.0 MiB, 0.0 MiB, 0.0 MiB; footprint acima da base 2 s depois de cada ciclo = 39.0 MiB, -1.2 MiB, -1.0 MiB, -0.9 MiB, -0.9 MiB; crescimento das alocações vivas do 1º ao 5º ciclo = 0.0 MiB → APROVADO (sem vazamento)
- rust1: retido depois da chamada de liberação e de 2 s = 58.2% do pico → LIMITAÇÃO (> 10%); alocações vivas do Tree-sitter depois de fechar = 0.0 MiB acima da base.
- rust1 ciclos (E): alocações vivas do Tree-sitter acima da base depois de cada ciclo = 0.0 MiB, 0.0 MiB, 0.0 MiB, 0.0 MiB, 0.0 MiB; footprint acima da base 2 s depois de cada ciclo = 26.1 MiB, 1.0 MiB, 1.0 MiB, 12.4 MiB, 12.7 MiB; crescimento das alocações vivas do 1º ao 5º ciclo = 0.0 MiB → APROVADO (sem vazamento)
- rust10: retido depois da chamada de liberação e de 2 s = 41.3% do pico → LIMITAÇÃO (> 10%); alocações vivas do Tree-sitter depois de fechar = 0.0 MiB acima da base.
- rust10 ciclos (E): alocações vivas do Tree-sitter acima da base depois de cada ciclo = 0.0 MiB, 0.0 MiB, 0.0 MiB, 0.0 MiB, 0.0 MiB; footprint acima da base 2 s depois de cada ciclo = 181.2 MiB, 121.7 MiB, 426.5 MiB, 448.5 MiB, 468.4 MiB; crescimento das alocações vivas do 1º ao 5º ciclo = 0.0 MiB → APROVADO (sem vazamento)
- rust4: retido depois da chamada de liberação e de 2 s = 31.7% do pico → LIMITAÇÃO (> 10%); alocações vivas do Tree-sitter depois de fechar = 0.0 MiB acima da base.
- rust4 ciclos (E): alocações vivas do Tree-sitter acima da base depois de cada ciclo = 0.0 MiB, 0.0 MiB, 0.0 MiB, 0.0 MiB, 0.0 MiB; footprint acima da base 2 s depois de cada ciclo = 55.9 MiB, -2.5 MiB, 133.6 MiB, 167.8 MiB, 168.3 MiB; crescimento das alocações vivas do 1º ao 5º ciclo = 0.0 MiB → APROVADO (sem vazamento)

### T5 — Ritmo humano

**Tecla → estilos visíveis (no quadro) e thread principal:**

| Linguagem | Documento | Cadência (ms) | p50 | p95 | p99 | máx | n | Critério (p95 ≤ 16,7; p99 ≤ 25 ms) | Thread principal p99 | C4.1 revisto (≤ 50 µs) |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| markdown | sintetico-1MiB | 100 | 18.24 ms | 66.66 ms | 349.94 ms | 358.06 ms | 240 | REPROVADO | 56.1 µs | REPROVADO |
| markdown | sintetico-1MiB | 30 | 14.48 ms | 65.76 ms | 181.74 ms | 211.01 ms | 450 | REPROVADO | 46.6 µs | APROVADO |
| rust | sintetico-10MiB | 100 | 58.24 ms | 83.32 ms | 184.64 ms | 299.46 ms | 240 | (medido) | 47.6 µs | APROVADO |
| rust | sintetico-10MiB | 30 | 83.84 ms | 129.08 ms | 166.75 ms | 239.38 ms | 450 | (medido) | 29.2 µs | APROVADO |
| rust | sintetico-1MiB | 100 | 16.65 ms | 17.60 ms | 18.16 ms | 18.35 ms | 240 | REPROVADO | 47.7 µs | APROVADO |
| rust | sintetico-1MiB | 30 | 11.88 ms | 16.74 ms | 18.94 ms | 27.83 ms | 450 | REPROVADO | 66.3 µs | REPROVADO |
| swift | sintetico-10MiB | 100 | 33.84 ms | 50.00 ms | 91.68 ms | 126.17 ms | 240 | (medido) | 52.3 µs | REPROVADO |
| swift | sintetico-10MiB | 30 | 32.98 ms | 114.18 ms | 285.19 ms | 366.64 ms | 450 | (medido) | 89.7 µs | REPROVADO |
| swift | sintetico-1MiB | 100 | 16.49 ms | 17.19 ms | 18.42 ms | 25.94 ms | 240 | REPROVADO | 48.0 µs | APROVADO |
| swift | sintetico-1MiB | 30 | 10.67 ms | 16.82 ms | 34.64 ms | 87.72 ms | 450 | REPROVADO | 64.4 µs | REPROVADO |
| typescript | sintetico-10MiB | 100 | 41.65 ms | 51.86 ms | 127.85 ms | 268.19 ms | 240 | (medido) | 58.8 µs | REPROVADO |
| typescript | sintetico-10MiB | 30 | 65.93 ms | 112.55 ms | 123.55 ms | 145.30 ms | 450 | (medido) | 51.5 µs | REPROVADO |
| typescript | sintetico-1MiB | 100 | 16.64 ms | 17.88 ms | 18.47 ms | 100.64 ms | 240 | REPROVADO | 98.4 µs | REPROVADO |
| typescript | sintetico-1MiB | 30 | 10.82 ms | 16.87 ms | 29.84 ms | 91.42 ms | 450 | REPROVADO | 105.8 µs | REPROVADO |

**Desatualização por quadro (1 em cada 5 quadros, contra o destaque correto da revisão):**

| Linguagem | Documento | Cadência | Quadros avaliados | Média desatualizada | p95 | máx | Quadros com bytes sem estilo indevido | Custo do quadro p99 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| markdown | sintetico-1MiB | 100 | 580 | 0.01% | 0.10% | 0.21% | 5.5% | 10.7 µs |
| markdown | sintetico-1MiB | 30 | 327 | 0.03% | 0.21% | 0.53% | 8.6% | 8.0 µs |
| rust | sintetico-10MiB | 100 | 584 | 0.06% | 0.55% | 1.05% | 7.9% | 16.1 µs |
| rust | sintetico-10MiB | 30 | 330 | 0.17% | 1.09% | 1.24% | 30.3% | 17.5 µs |
| rust | sintetico-1MiB | 100 | 579 | 0.00% | 0.43% | 0.43% | 0.5% | 17.6 µs |
| rust | sintetico-1MiB | 30 | 327 | 0.01% | 0.07% | 0.22% | 0.9% | 13.8 µs |
| swift | sintetico-10MiB | 100 | 581 | 0.04% | 0.08% | 1.25% | 4.8% | 13.2 µs |
| swift | sintetico-10MiB | 30 | 330 | 1.03% | 3.21% | 36.45% | 16.4% | 22.9 µs |
| swift | sintetico-1MiB | 100 | 579 | 0.01% | 1.26% | 1.26% | 0.7% | 12.2 µs |
| swift | sintetico-1MiB | 30 | 327 | 0.61% | 0.08% | 35.74% | 3.1% | 11.2 µs |
| typescript | sintetico-10MiB | 100 | 582 | 0.01% | 0.06% | 1.30% | 4.5% | 18.3 µs |
| typescript | sintetico-10MiB | 30 | 330 | 0.10% | 0.56% | 1.36% | 17.6% | 21.8 µs |
| typescript | sintetico-1MiB | 100 | 579 | 0.00% | 0.06% | 0.06% | 1.6% | 22.5 µs |
| typescript | sintetico-1MiB | 30 | 327 | 0.01% | 1.18% | 1.18% | 2.4% | 22.6 µs |

**UTF-16: montagem completa do quadro** (saídas idênticas entre (a) e (b): True; iguais à referência lenta: True):

| Linguagem | Edições pendentes | Alternativa | p50 | p95 | p99 | máx | n |
| --- | --- | --- | --- | --- | --- | --- | --- |
| markdown | 0 | a | 31.8 µs | 37.0 µs | 44.9 µs | 58.2 µs | 300 |
| markdown | 0 | b | 29.6 µs | 38.5 µs | 43.8 µs | 46.3 µs | 300 |
| markdown | 1 | a | 32.6 µs | 37.8 µs | 41.1 µs | 53.0 µs | 300 |
| markdown | 1 | b | 29.9 µs | 39.8 µs | 47.9 µs | 70.9 µs | 300 |
| markdown | 5 | a | 35.3 µs | 40.5 µs | 52.9 µs | 118.8 µs | 300 |
| markdown | 5 | b | 34.6 µs | 43.0 µs | 46.6 µs | 130.0 µs | 300 |
| markdown | 20 | a | 42.3 µs | 50.9 µs | 105.7 µs | 221.1 µs | 300 |
| markdown | 20 | b | 41.7 µs | 52.5 µs | 119.8 µs | 189.3 µs | 300 |
| rust | 0 | a | 29.0 µs | 35.6 µs | 38.4 µs | 44.3 µs | 300 |
| rust | 0 | b | 27.2 µs | 40.0 µs | 46.1 µs | 46.8 µs | 300 |
| rust | 1 | a | 29.9 µs | 37.0 µs | 45.2 µs | 89.3 µs | 300 |
| rust | 1 | b | 28.3 µs | 39.9 µs | 42.8 µs | 96.9 µs | 300 |
| rust | 5 | a | 34.0 µs | 38.8 µs | 45.2 µs | 50.8 µs | 300 |
| rust | 5 | b | 33.0 µs | 41.2 µs | 43.5 µs | 79.9 µs | 300 |
| rust | 20 | a | 45.2 µs | 49.9 µs | 53.1 µs | 54.2 µs | 300 |
| rust | 20 | b | 45.1 µs | 53.2 µs | 57.2 µs | 77.7 µs | 300 |
| swift | 0 | a | 31.4 µs | 37.7 µs | 42.4 µs | 44.0 µs | 300 |
| swift | 0 | b | 27.3 µs | 37.8 µs | 44.0 µs | 79.4 µs | 300 |
| swift | 1 | a | 31.9 µs | 40.0 µs | 56.2 µs | 145.8 µs | 300 |
| swift | 1 | b | 28.0 µs | 43.2 µs | 63.3 µs | 158.5 µs | 300 |
| swift | 5 | a | 34.7 µs | 40.0 µs | 47.7 µs | 70.1 µs | 300 |
| swift | 5 | b | 31.2 µs | 43.2 µs | 50.9 µs | 156.2 µs | 300 |
| swift | 20 | a | 47.0 µs | 52.6 µs | 65.3 µs | 107.7 µs | 300 |
| swift | 20 | b | 43.8 µs | 52.5 µs | 65.2 µs | 108.2 µs | 300 |
| typescript | 0 | a | 30.9 µs | 34.2 µs | 37.5 µs | 40.1 µs | 300 |
| typescript | 0 | b | 28.4 µs | 33.3 µs | 38.0 µs | 41.0 µs | 300 |
| typescript | 1 | a | 31.4 µs | 35.8 µs | 39.2 µs | 50.6 µs | 300 |
| typescript | 1 | b | 29.2 µs | 36.5 µs | 48.4 µs | 85.3 µs | 300 |
| typescript | 5 | a | 34.8 µs | 40.8 µs | 47.1 µs | 52.3 µs | 300 |
| typescript | 5 | b | 33.5 µs | 44.4 µs | 52.0 µs | 179.1 µs | 300 |
| typescript | 20 | a | 46.1 µs | 51.3 µs | 59.5 µs | 151.7 µs | 300 |
| typescript | 20 | b | 45.0 µs | 54.4 µs | 59.2 µs | 115.0 µs | 300 |

**Custo extra da alternativa (a): por tecla (converter a edição) e no worker (converter o resultado):**

| Linguagem | Tecla p50 | p95 | p99 | máx | n | Worker (mediana) |
| --- | --- | --- | --- | --- | --- | --- |
| markdown | 0.1 µs | 0.3 µs | 0.5 µs | 1.0 µs | 1200 | 6.8 µs |
| rust | 0.1 µs | 0.2 µs | 0.3 µs | 26.5 µs | 1200 | 7.3 µs |
| swift | 0.1 µs | 0.2 µs | 0.3 µs | 1.5 µs | 1200 | 5.9 µs |
| typescript | 0.1 µs | 0.2 µs | 0.3 µs | 0.5 µs | 1200 | 6.3 µs |

- markdown: (b) quadro completo, p99 com até 5 edições pendentes = 47.9 µs → cumpre ≤ 50 µs
- rust: (b) quadro completo, p99 com até 5 edições pendentes = 46.1 µs → cumpre ≤ 50 µs
- swift: (b) quadro completo, p99 com até 5 edições pendentes = 63.3 µs → não cumpre ≤ 50 µs
- typescript: (b) quadro completo, p99 com até 5 edições pendentes = 52.0 µs → não cumpre ≤ 50 µs

### T6 — Atualização do viewport (modelo de 60 linhas no harness, não o AppKit)

**Quadros com bytes sem estilo indevido (o destaque correto da revisão tem estilo e o exibido não):**

| Linguagem | Documento | Evento | Quadros | Quadros afetados | Repetições | Maior intervalo (quadros) | p95 do intervalo | Critério (1 MiB, a e c: ≤ 1 quadro) |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| markdown | sintetico-1MiB | a_apagar_quebra | 309 | 0 | 60 | 0 | 0 | APROVADO |
| markdown | sintetico-1MiB | a_desfazer | 297 | 0 | 60 | 0 | 0 | APROVADO |
| markdown | sintetico-1MiB | c_digitar_fim_do_viewport | 3078 | 95 | 15 | 3 | — | REPROVADO |
| rust | sintetico-10MiB | a_apagar_quebra | 474 | 294 | 60 | 11 | 6 | (medido) |
| rust | sintetico-10MiB | a_desfazer | 512 | 0 | 60 | 0 | 0 | (medido) |
| rust | sintetico-10MiB | b_desfazer_e_rolar | 1606 | 1561 | 15 | 121 | — | (medido) |
| rust | sintetico-10MiB | b_preparar | 305 | 290 | 15 | 22 | — | (medido) |
| rust | sintetico-10MiB | b_voltar | 45 | 45 | 15 | 3 | — | (medido) |
| rust | sintetico-10MiB | c_digitar_fim_do_viewport | 167 | 73 | 15 | 7 | — | (medido) |
| rust | sintetico-10MiB | d_abrir_comentario | 228 | 183 | 15 | 13 | — | (medido) |
| rust | sintetico-10MiB | d_abrir_comentario_desfazer | 856 | 811 | 15 | 62 | — | (medido) |
| rust | sintetico-10MiB | d_abrir_string | 125 | 80 | 15 | 10 | — | (medido) |
| rust | sintetico-10MiB | d_abrir_string_desfazer | 131 | 86 | 15 | 10 | — | (medido) |
| rust | sintetico-1MiB | a_apagar_quebra | 246 | 66 | 60 | 2 | 2 | REPROVADO |
| rust | sintetico-1MiB | a_desfazer | 246 | 0 | 60 | 0 | 0 | APROVADO |
| rust | sintetico-1MiB | b_desfazer_e_rolar | 216 | 171 | 15 | 15 | — | (medido) |
| rust | sintetico-1MiB | b_preparar | 64 | 49 | 15 | 4 | — | (medido) |
| rust | sintetico-1MiB | b_voltar | 45 | 45 | 15 | 3 | — | (medido) |
| rust | sintetico-1MiB | c_digitar_fim_do_viewport | 2052 | 91 | 15 | 2 | — | REPROVADO |
| rust | sintetico-1MiB | d_abrir_comentario | 75 | 30 | 15 | 2 | — | (medido) |
| rust | sintetico-1MiB | d_abrir_comentario_desfazer | 139 | 0 | 15 | 0 | — | (medido) |
| rust | sintetico-1MiB | d_abrir_string | 61 | 0 | 15 | 0 | — | (medido) |
| rust | sintetico-1MiB | d_abrir_string_desfazer | 60 | 0 | 15 | 0 | — | (medido) |
| swift | sintetico-1MiB | a_apagar_quebra | 242 | 62 | 60 | 2 | 1 | REPROVADO |
| swift | sintetico-1MiB | a_desfazer | 242 | 0 | 60 | 0 | 0 | APROVADO |
| swift | sintetico-1MiB | b_desfazer_e_rolar | 60 | 15 | 15 | 1 | — | (medido) |
| swift | sintetico-1MiB | b_preparar | 45 | 0 | 15 | 0 | — | (medido) |
| swift | sintetico-1MiB | b_voltar | 45 | 45 | 15 | 3 | — | (medido) |
| swift | sintetico-1MiB | c_digitar_fim_do_viewport | 164 | 63 | 15 | 5 | — | REPROVADO |
| swift | sintetico-1MiB | d_abrir_comentario | 60 | 15 | 15 | 1 | — | (medido) |
| swift | sintetico-1MiB | d_abrir_comentario_desfazer | 60 | 15 | 15 | 1 | — | (medido) |
| swift | sintetico-1MiB | d_abrir_string | 119 | 74 | 15 | 6 | — | (medido) |
| swift | sintetico-1MiB | d_abrir_string_desfazer | 106 | 61 | 15 | 5 | — | (medido) |
| typescript | sintetico-1MiB | a_apagar_quebra | 243 | 63 | 60 | 2 | 1 | REPROVADO |
| typescript | sintetico-1MiB | a_desfazer | 242 | 0 | 60 | 0 | 0 | APROVADO |
| typescript | sintetico-1MiB | b_desfazer_e_rolar | 61 | 16 | 15 | 2 | — | (medido) |
| typescript | sintetico-1MiB | b_preparar | 31 | 0 | 15 | 0 | — | (medido) |
| typescript | sintetico-1MiB | b_voltar | 45 | 45 | 15 | 3 | — | (medido) |
| typescript | sintetico-1MiB | c_digitar_fim_do_viewport | 62 | 16 | 15 | 2 | — | REPROVADO |
| typescript | sintetico-1MiB | d_abrir_comentario | 61 | 16 | 15 | 2 | — | (medido) |
| typescript | sintetico-1MiB | d_abrir_comentario_desfazer | 61 | 0 | 15 | 0 | — | (medido) |
| typescript | sintetico-1MiB | d_abrir_string | 61 | 0 | 15 | 0 | — | (medido) |
| typescript | sintetico-1MiB | d_abrir_string_desfazer | 60 | 0 | 15 | 0 | — | (medido) |

**Resultados destrutivos nos gatilhos do cenário (d):**

| Linguagem | Documento | Evento | Resultados destrutivos | Resultados |
| --- | --- | --- | --- | --- |
| rust | sintetico-10MiB | d_abrir_comentario | 0 | 15 |
| rust | sintetico-10MiB | d_abrir_comentario_desfazer | 0 | 15 |
| rust | sintetico-10MiB | d_abrir_string | 0 | 15 |
| rust | sintetico-10MiB | d_abrir_string_desfazer | 0 | 15 |
| rust | sintetico-1MiB | d_abrir_comentario | 0 | 15 |
| rust | sintetico-1MiB | d_abrir_comentario_desfazer | 0 | 15 |
| rust | sintetico-1MiB | d_abrir_string | 0 | 15 |
| rust | sintetico-1MiB | d_abrir_string_desfazer | 0 | 15 |
| swift | sintetico-1MiB | d_abrir_comentario | 0 | 15 |
| swift | sintetico-1MiB | d_abrir_comentario_desfazer | 0 | 15 |
| swift | sintetico-1MiB | d_abrir_string | 0 | 15 |
| swift | sintetico-1MiB | d_abrir_string_desfazer | 0 | 15 |
| typescript | sintetico-1MiB | d_abrir_comentario | 0 | 15 |
| typescript | sintetico-1MiB | d_abrir_comentario_desfazer | 0 | 15 |
| typescript | sintetico-1MiB | d_abrir_string | 0 | 15 |
| typescript | sintetico-1MiB | d_abrir_string_desfazer | 0 | 15 |

