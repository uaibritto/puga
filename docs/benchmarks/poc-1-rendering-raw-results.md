# PoC-1 — Resultados brutos

Mac mini M1, 8 GB, macOS 26.7.3, monitor externo 3840×2160 (60 Hz), janela de 1100×760 pontos. Swift 6.4.2 (`-swift-version 6`, alvo macOS 15), Rust 1.99.1. Gerado por `poc/render/build.sh --run` em 2026-11-21. Relatório: [poc-1-rendering.md](poc-1-rendering.md).

## Execução válida (medição corrigida)

Cada medição de tecla e de quadro termina com `CATransaction.flush()`, que força o desenho das views com camada.

| Editor | Documento | Cenário | p50 | p99 | máx | amostras | observação |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Core Text | 1 MiB | carregar e desenhar o primeiro quadro | 63.43 ms | 63.43 ms | 63.43 ms | 1 |  |
| Core Text | 1 MiB | memória do editor (além do texto de origem) | 41 MiB | | | | texto de origem: 1 MiB |
| Core Text | 1 MiB | verificação: método de entrada: texto marcado durante a composição | OK | | | | markedRange = {495816, 2} |
| Core Text | 1 MiB | verificação: método de entrada: confirmação insere o texto | OK | | | | texto = 日本 |
| Core Text | 1 MiB | verificação: método de entrada: retângulo do candidato dentro da janela | OK | | | | (224.14453125, 120.0, 1.0, 18.0) |
| Core Text | 1 MiB | verificação: acessibilidade: papel de área de texto | OK | | | | AXTextArea |
| Core Text | 1 MiB | verificação: acessibilidade: número de caracteres | OK | | | |  |
| Core Text | 1 MiB | verificação: acessibilidade: linha do cursor contém o cursor | OK | | | | linha 10838, intervalo {495812, 61}, cursor 495816 |
| Core Text | 1 MiB | verificação: acessibilidade: texto da linha do cursor | OK | | | |     for (line_index, line) in document.l… |
| Core Text | 1 MiB | acessibilidade: ler o valor completo (accessibilityValue) | 806.0 µs | 806.0 µs | 806.0 µs | 1 | 991701 unidades UTF-16 |
| Core Text | 1 MiB | tecla (evento → layout e desenho) | 4.17 ms | 5.80 ms | 6.50 ms | 300 |  |
| Core Text | 1 MiB | verificação: 300 teclas inseridas no documento | OK | | | | tamanho 991701 → 992001 |
| Core Text | 1 MiB | apagar (backspace) | 4.95 ms | 6.07 ms | 6.17 ms | 100 |  |
| Core Text | 1 MiB | verificação: 100 caracteres apagados | OK | | | | tamanho 992001 → 991901 |
| Core Text | 1 MiB | rolagem contínua (trabalho por quadro) | 4.48 ms | 5.98 ms | 6.34 ms | 300 | quadros perdidos: 0 |
| Core Text | 1 MiB | salto de rolagem para posição aleatória | 5.38 ms | 7.34 ms | 7.80 ms | 100 |  |
| TextKit 2 | 1 MiB | carregar e desenhar o primeiro quadro | 707.95 ms | 707.95 ms | 707.95 ms | 1 |  |
| TextKit 2 | 1 MiB | memória do editor (além do texto de origem) | 128 MiB | | | | texto de origem: 1 MiB |
| TextKit 2 | 1 MiB | verificação: método de entrada: texto marcado durante a composição | OK | | | | markedRange = {495816, 2} |
| TextKit 2 | 1 MiB | verificação: método de entrada: confirmação insere o texto | OK | | | | texto = 日本 |
| TextKit 2 | 1 MiB | verificação: método de entrada: retângulo do candidato dentro da janela | OK | | | | (165.14453125, 502.5, 12.337769619091326, 18.0) |
| TextKit 2 | 1 MiB | verificação: acessibilidade: papel de área de texto | OK | | | | AXTextArea |
| TextKit 2 | 1 MiB | verificação: acessibilidade: número de caracteres | OK | | | |  |
| TextKit 2 | 1 MiB | verificação: acessibilidade: linha do cursor contém o cursor | OK | | | | linha 10838, intervalo {495812, 61}, cursor 495816 |
| TextKit 2 | 1 MiB | verificação: acessibilidade: texto da linha do cursor | OK | | | |     for (line_index, line) in document.l… |
| TextKit 2 | 1 MiB | acessibilidade: ler o valor completo (accessibilityValue) | 8.5 µs | 8.5 µs | 8.5 µs | 1 | 991701 unidades UTF-16 |
| TextKit 2 | 1 MiB | tecla (evento → layout e desenho) | 72.69 ms | 92.53 ms | 653.80 ms | 213 |  |
| TextKit 2 | 1 MiB | verificação: 213 teclas inseridas no documento | OK | | | | tamanho 991701 → 991914 |
| TextKit 2 | 1 MiB | apagar (backspace) | 351.15 ms | 437.87 ms | 633.95 ms | 66 |  |
| TextKit 2 | 1 MiB | verificação: 66 caracteres apagados | OK | | | | tamanho 991914 → 991848 |
| TextKit 2 | 1 MiB | rolagem contínua (trabalho por quadro) | 10.39 ms | 13.08 ms | 21.75 ms | 300 | quadros perdidos: 0 |
| TextKit 2 | 1 MiB | salto de rolagem para posição aleatória | 43.05 ms | 844.77 ms | 853.77 ms | 60 |  |
| Core Text | linha de 100 mil caracteres | carregar e desenhar o primeiro quadro | 61.95 ms | 61.95 ms | 61.95 ms | 1 |  |
| Core Text | linha de 100 mil caracteres | memória do editor (além do texto de origem) | 40 MiB | | | | texto de origem: 0 MiB |
| Core Text | linha de 100 mil caracteres | verificação: método de entrada: texto marcado durante a composição | OK | | | | markedRange = {4807, 2} |
| Core Text | linha de 100 mil caracteres | verificação: método de entrada: confirmação insere o texto | OK | | | | texto = 日本 |
| Core Text | linha de 100 mil caracteres | verificação: método de entrada: retângulo do candidato dentro da janela | FALHOU | | | | (8607.726836089489, 120.0, 1.0, 18.0) |
| Core Text | linha de 100 mil caracteres | verificação: acessibilidade: papel de área de texto | OK | | | | AXTextArea |
| Core Text | linha de 100 mil caracteres | verificação: acessibilidade: número de caracteres | OK | | | |  |
| Core Text | linha de 100 mil caracteres | verificação: acessibilidade: linha do cursor contém o cursor | OK | | | | linha 84, intervalo {3807, 103130}, cursor 4807 |
| Core Text | linha de 100 mil caracteres | verificação: acessibilidade: texto da linha do cursor | OK | | | |     let value_🚀 = "çãõ 你好" + 12345; let … |
| Core Text | linha de 100 mil caracteres | acessibilidade: ler o valor completo (accessibilityValue) | 117.5 µs | 117.5 µs | 117.5 µs | 1 | 110744 unidades UTF-16 |
| Core Text | linha de 100 mil caracteres | tecla (evento → layout e desenho) | 4872.20 ms | 4968.89 ms | 4968.89 ms | 5 |  |
| Core Text | linha de 100 mil caracteres | verificação: 5 teclas inseridas no documento | OK | | | | tamanho 110744 → 110749 |
| Core Text | linha de 100 mil caracteres | apagar (backspace) | 4858.04 ms | 5084.00 ms | 5084.00 ms | 5 |  |
| Core Text | linha de 100 mil caracteres | verificação: 5 caracteres apagados | OK | | | | tamanho 110749 → 110744 |
| Core Text | linha de 100 mil caracteres | rolagem contínua (trabalho por quadro) | 1.04 ms | 51.24 ms | 88.89 ms | 300 | quadros perdidos: 29 |
| Core Text | linha de 100 mil caracteres | salto de rolagem para posição aleatória | 3.49 ms | 87.54 ms | 4891.18 ms | 100 |  |
| TextKit 2 | linha de 100 mil caracteres | carregar e desenhar o primeiro quadro | 122.62 ms | 122.62 ms | 122.62 ms | 1 |  |
| TextKit 2 | linha de 100 mil caracteres | memória do editor (além do texto de origem) | 38 MiB | | | | texto de origem: 0 MiB |
| TextKit 2 | linha de 100 mil caracteres | verificação: método de entrada: texto marcado durante a composição | OK | | | | markedRange = {4807, 2} |
| TextKit 2 | linha de 100 mil caracteres | verificação: método de entrada: confirmação insere o texto | OK | | | | texto = 日本 |
| TextKit 2 | linha de 100 mil caracteres | verificação: método de entrada: retângulo do candidato dentro da janela | OK | | | | (656.2268360894886, 502.5, 12.337769619090977, 18.0) |
| TextKit 2 | linha de 100 mil caracteres | verificação: acessibilidade: papel de área de texto | OK | | | | AXTextArea |
| TextKit 2 | linha de 100 mil caracteres | verificação: acessibilidade: número de caracteres | OK | | | |  |
| TextKit 2 | linha de 100 mil caracteres | verificação: acessibilidade: linha do cursor contém o cursor | OK | | | | linha 84, intervalo {3807, 103130}, cursor 4807 |
| TextKit 2 | linha de 100 mil caracteres | verificação: acessibilidade: texto da linha do cursor | OK | | | |     let value_🚀 = "çãõ 你好" + 12345; let … |
| TextKit 2 | linha de 100 mil caracteres | acessibilidade: ler o valor completo (accessibilityValue) | 7.7 µs | 7.7 µs | 7.7 µs | 1 | 110744 unidades UTF-16 |
| TextKit 2 | linha de 100 mil caracteres | tecla (evento → layout e desenho) | 2117.61 ms | 2167.14 ms | 2167.14 ms | 10 |  |
| TextKit 2 | linha de 100 mil caracteres | verificação: 10 teclas inseridas no documento | OK | | | | tamanho 110744 → 110754 |
| TextKit 2 | linha de 100 mil caracteres | apagar (backspace) | 2055.59 ms | 2106.94 ms | 2106.94 ms | 10 |  |
| TextKit 2 | linha de 100 mil caracteres | verificação: 10 caracteres apagados | OK | | | | tamanho 110754 → 110744 |
| TextKit 2 | linha de 100 mil caracteres | rolagem contínua (trabalho por quadro) | 3.48 ms | 212.20 ms | 478.22 ms | 300 | quadros perdidos: 154 |
| TextKit 2 | linha de 100 mil caracteres | salto de rolagem para posição aleatória | 11.30 ms | 503.30 ms | 505.24 ms | 100 |  |
| Core Text | 100 MiB | carregar e desenhar o primeiro quadro | 76.07 ms | 76.07 ms | 76.07 ms | 1 |  |
| Core Text | 100 MiB | memória do editor (além do texto de origem) | 245 MiB | | | | texto de origem: 100 MiB |
| Core Text | 100 MiB | verificação: método de entrada: texto marcado durante a composição | OK | | | | markedRange = {49583854, 2} |
| Core Text | 100 MiB | verificação: método de entrada: confirmação insere o texto | OK | | | | texto = 日本 |
| Core Text | 100 MiB | verificação: método de entrada: retângulo do candidato dentro da janela | OK | | | | (224.14453125, 120.0, 1.0, 18.0) |
| Core Text | 100 MiB | verificação: acessibilidade: papel de área de texto | OK | | | | AXTextArea |
| Core Text | 100 MiB | verificação: acessibilidade: número de caracteres | OK | | | |  |
| Core Text | 100 MiB | verificação: acessibilidade: linha do cursor contém o cursor | OK | | | | linha 1083800, intervalo {49583850, 65}, cursor 49583854 |
| Core Text | 100 MiB | verificação: acessibilidade: texto da linha do cursor | OK | | | | fn calculate_document_line_count(documen… |
| Core Text | 100 MiB | acessibilidade: ler o valor completo (accessibilityValue) | 95.81 ms | 95.81 ms | 95.81 ms | 1 | 99167700 unidades UTF-16 |
| Core Text | 100 MiB | tecla (evento → layout e desenho) | 4.93 ms | 6.11 ms | 6.34 ms | 300 |  |
| Core Text | 100 MiB | verificação: 300 teclas inseridas no documento | OK | | | | tamanho 99167700 → 99168000 |
| Core Text | 100 MiB | apagar (backspace) | 5.07 ms | 6.16 ms | 6.22 ms | 100 |  |
| Core Text | 100 MiB | verificação: 100 caracteres apagados | OK | | | | tamanho 99168000 → 99167900 |
| Core Text | 100 MiB | rolagem contínua (trabalho por quadro) | 4.52 ms | 6.21 ms | 6.73 ms | 300 | quadros perdidos: 0 |
| Core Text | 100 MiB | salto de rolagem para posição aleatória | 4.98 ms | 6.86 ms | 7.03 ms | 100 |  |

## TextKit 2 com 100 MiB (da primeira execução)

Só carga e memória são válidas aqui: elas não dependem do defeito de medição corrigido depois. O processo foi encerrado manualmente após 9 minutos com o sistema em swap.

| Editor | Documento | Cenário | p50 | p99 | máx | amostras | observação |
| --- | --- | --- | --- | --- | --- | --- | --- |
| TextKit 2 | 100 MiB | carregar e desenhar o primeiro quadro | 89803.89 ms | 89803.89 ms | 89803.89 ms | 1 |  |
| TextKit 2 | 100 MiB | memória do editor (além do texto de origem) | 10143 MiB | | | | texto de origem: 100 MiB |

## Primeira execução (descartada)

Na primeira execução, os cenários de tecla e de rolagem terminavam em `displayIfNeeded()`. Em views com camada, isso só marca a camada; o desenho acontece no commit do Core Animation, fora do trecho medido. Os valores subestimavam o custo e foram descartados. A amostragem de pilha que revelou o problema também revelou o custo de `CTLineGetOffsetForStringIndex` em linhas muito longas (ver relatório, seção 4).
