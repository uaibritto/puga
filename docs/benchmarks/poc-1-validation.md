# PoC-1 — Validação de método de entrada e acessibilidade

- **Data:** 2026-11-21
- **Ferramentas:** `poc/render/validation/Validator.swift` (teclas reais, árvore de acessibilidade, janelas do método de entrada) e `poc/render/validation/VoiceOverDriver.swift` (roteiro com o VoiceOver ligado)
- **Ambiente:** Mac mini M1, macOS 26.7.3, teclado Brasileiro – Pro, Japonês – Romaji habilitado pelo fundador; processo com permissão de Acessibilidade
- **Relatório e interpretação:** [poc-1-rendering.md](poc-1-rendering.md), seção 7

Saída bruta da execução final. Documento de 1 MiB (testes AX, KB, NAV, SEL, IME, JA) e documento com uma linha de 100 mil caracteres (testes LL). O TextKit 2 (`NSTextView` nativo) é o controle.

Classificação: APROVADO, REPROVADO, NÃO EXECUTADO, VALIDAÇÃO HUMANA. Um REPROVADO que aparece igual no controle indica limitação do método de teste, não do editor (ver seção 7 do relatório).

## Validador

| Editor | ID | Teste | Resultado | Evidência |
| --- | --- | --- | --- | --- |
| Core Text | AX-01 | editor é o elemento focado e tem papel de área de texto | APROVADO | AXRole = AXTextArea, AXRoleDescription = text entry area |
| Core Text | AX-02 | editor tem rótulo para o VoiceOver anunciar | APROVADO | AXDescription/AXTitle = Editor |
| Core Text | AX-03 | número de caracteres exposto | APROVADO | AXNumberOfCharacters = 991701 |
| Core Text | AX-04 | posicionar o cursor por acessibilidade (AXSelectedTextRange) | APROVADO | cursor 433, linha 10, esperado 433 / linha 10 |
| Core Text | KB-01 | digitar com teclas reais insere o texto | APROVADO | linha 10 = abc    let limit = 4096 + 128 … |
| Core Text | AX-05 | notificação AXValueChanged ao digitar | APROVADO | notificações: ["AXValueChanged"] |
| Core Text | NAV-01 | seta para baixo move o cursor para a próxima linha | APROVADO | linha 11 |
| Core Text | AX-06 | notificação AXSelectedTextChanged ao mover o cursor | APROVADO | notificações: ["AXSelectedTextChanged"] |
| Core Text | AX-07 | texto da linha do cursor disponível (o que o VoiceOver lê ao navegar por linha) | APROVADO | AXStringForRange(AXRangeForLine(11)) =     let message = "Olá, mundo! 你好 🚀👩‍💻"; |
| Core Text | NAV-02 | seta para cima volta para a linha anterior | APROVADO | linha 10 |
| Core Text | NAV-03 | seta para a esquerda move um caractere | APROVADO | cursor 435, esperado 435 |
| Core Text | NAV-04 | seta para a esquerda atravessa o emoji inteiro (grafema) | APROVADO | cursor 438 → 433, esperado 433 |
| Core Text | KB-02 | backspace apaga o emoji inteiro | APROVADO | linha 10 = abc    let limit = 4… |
| Core Text | SEL-01 | Shift+seta seleciona 3 caracteres | APROVADO | AXSelectedTextRange = {433, 3} |
| Core Text | SEL-02 | texto selecionado exposto à acessibilidade | APROVADO | AXSelectedText = abc |
| Core Text | SEL-03 | seleção desenhada (evidência visual) | VALIDAÇÃO HUMANA | captura coretext-1mib-selecao.png; conferida pelo agente, ver relatório |
| Core Text | SEL-04 | digitar substitui a seleção | APROVADO | linha 10 = X    let limit = 409… |
| Core Text | IME-01-processo | pressione e segure (processo): menu de acentos aparece | REPROVADO | nenhuma janela nova (durante nem depois) |
| Core Text | IME-03-processo | pressione e segure (processo): "2" substitui "e" pelo acento | REPROVADO | início da linha 12 = "e2 " |
| Core Text | IME-01-HID | pressione e segure (HID): menu de acentos aparece | REPROVADO | nenhuma janela nova (durante nem depois) |
| Core Text | IME-03-HID | pressione e segure (HID): "2" substitui "e" pelo acento | REPROVADO | início da linha 16 = "eee" |
| Core Text | JA-01 | japonês: "nihon" vira texto marcado em hiragana | APROVADO | markedText = にほn, markedRange = {617, 3} |
| Core Text | JA-02 | japonês: espaço converte para kanji (ainda marcado) | REPROVADO | markedText = にほん |
| Core Text | JA-03 | japonês: retângulo do texto marcado (firstRect) dentro da janela do editor | APROVADO | firstRect (x 192, y 452, 1×18), janela (x 120, y 168, 1100×792) |
| Core Text | JA-04 | japonês: janela de candidatos aparece | APROVADO | Orka PoC-1 (x 303, y 473, 416×146); Orka PoC-1 (x 184, y 476, 119×140) |
| Core Text | JA-05 | japonês: janela de candidatos junto ao texto marcado | APROVADO | candidatos (x 303, y 473, 416×146), texto marcado (x 192, y 452, 1×18) |
| Core Text | JA-06 | japonês: Enter confirma e insere no documento o texto composto | APROVADO | esperado = にほん, inserido = にほん, hasMarkedText = false, Enter pressionado 2× |
| Core Text | JA-07 | japonês: cursor depois do texto confirmado | APROVADO | cursor 617 → 620, esperado 620 |
| Core Text | LL-01 | linha longa: AXRangeForLine cobre a linha inteira | APROVADO | tamanho 103130 UTF-16 |
| Core Text | LL-03 | linha longa: retângulo do cursor via acessibilidade responde em menos de 100 ms | REPROVADO | AXBoundsForRange levou 4.14 s (com resposta) |
| Core Text | LL-02 | linha longa: cursor na coluna 1.000 fica visível (rolagem horizontal) | REPROVADO | cursor (x 8554, y 942, 1×18), janela (x 120, y 168, 1100×792) |
| Core Text | LL-JA-01 | japonês: "nihon" vira texto marcado em hiragana | APROVADO | markedText = にほn, markedRange = {4807, 3} |
| Core Text | LL-JA-02 | japonês: espaço converte para kanji (ainda marcado) | REPROVADO | markedText = にほん |
| Core Text | LL-JA-03 | japonês: retângulo do texto marcado (firstRect) dentro da janela do editor | REPROVADO | firstRect (x 8554, y 942, 1×18), janela (x 120, y 168, 1100×792) |
| Core Text | LL-JA-04 | japonês: janela de candidatos aparece | APROVADO | Orka PoC-1 (x 1379, y 793, 416×146); Orka PoC-1 (x 1795, y 796, 119×140) |
| Core Text | LL-JA-05 | japonês: janela de candidatos junto ao texto marcado | REPROVADO | candidatos (x 1795, y 796, 119×140), texto marcado (x 8554, y 942, 1×18) |
| Core Text | LL-JA-06 | japonês: Enter confirma e insere no documento o texto composto | APROVADO | esperado = にほん, inserido = にほん, hasMarkedText = false, Enter pressionado 2× |
| Core Text | LL-JA-07 | japonês: cursor depois do texto confirmado | APROVADO | cursor 4807 → 4810, esperado 4810 |
| Core Text | VO-01 | VoiceOver real: fala, foco e navegação | VALIDAÇÃO HUMANA | VoiceOver desligado; ligá-lo é um ajuste de acessibilidade do sistema (ver relatório) |
| TextKit 2 | AX-01 | editor é o elemento focado e tem papel de área de texto | APROVADO | AXRole = AXTextArea, AXRoleDescription = text entry area |
| TextKit 2 | AX-02 | editor tem rótulo para o VoiceOver anunciar | REPROVADO | AXDescription/AXTitle = nil |
| TextKit 2 | AX-03 | número de caracteres exposto | APROVADO | AXNumberOfCharacters = 991701 |
| TextKit 2 | AX-04 | posicionar o cursor por acessibilidade (AXSelectedTextRange) | APROVADO | cursor 433, linha 10, esperado 433 / linha 10 |
| TextKit 2 | KB-01 | digitar com teclas reais insere o texto | APROVADO | linha 10 = abc    let limit = 4096 + 128 … |
| TextKit 2 | AX-05 | notificação AXValueChanged ao digitar | APROVADO | notificações: ["AXSelectedTextChanged", "AXValueChanged"] |
| TextKit 2 | NAV-01 | seta para baixo move o cursor para a próxima linha | APROVADO | linha 11 |
| TextKit 2 | AX-06 | notificação AXSelectedTextChanged ao mover o cursor | APROVADO | notificações: ["AXSelectedTextChanged"] |
| TextKit 2 | AX-07 | texto da linha do cursor disponível (o que o VoiceOver lê ao navegar por linha) | APROVADO | AXStringForRange(AXRangeForLine(11)) =     let message = "Olá, mundo! 你好 🚀👩‍💻"; |
| TextKit 2 | NAV-02 | seta para cima volta para a linha anterior | APROVADO | linha 10 |
| TextKit 2 | NAV-03 | seta para a esquerda move um caractere | APROVADO | cursor 435, esperado 435 |
| TextKit 2 | NAV-04 | seta para a esquerda atravessa o emoji inteiro (grafema) | APROVADO | cursor 438 → 433, esperado 433 |
| TextKit 2 | KB-02 | backspace apaga o emoji inteiro | APROVADO | linha 10 = abc    let limit = 4… |
| TextKit 2 | SEL-01 | Shift+seta seleciona 3 caracteres | APROVADO | AXSelectedTextRange = {433, 3} |
| TextKit 2 | SEL-02 | texto selecionado exposto à acessibilidade | APROVADO | AXSelectedText = abc |
| TextKit 2 | SEL-03 | seleção desenhada (evidência visual) | VALIDAÇÃO HUMANA | captura textkit2-1mib-selecao.png; conferida pelo agente, ver relatório |
| TextKit 2 | SEL-04 | digitar substitui a seleção | APROVADO | linha 10 = X    let limit = 409… |
| TextKit 2 | IME-01-processo | pressione e segure (processo): menu de acentos aparece | REPROVADO | nenhuma janela nova (durante nem depois) |
| TextKit 2 | IME-03-processo | pressione e segure (processo): "2" substitui "e" pelo acento | REPROVADO | início da linha 12 = "e2 " |
| TextKit 2 | IME-01-HID | pressione e segure (HID): menu de acentos aparece | REPROVADO | nenhuma janela nova (durante nem depois) |
| TextKit 2 | IME-03-HID | pressione e segure (HID): "2" substitui "e" pelo acento | REPROVADO | início da linha 16 = "eee" |
| TextKit 2 | JA-01 | japonês: "nihon" vira texto marcado em hiragana | APROVADO | markedText = にほn, markedRange = {617, 3} |
| TextKit 2 | JA-02 | japonês: espaço converte para kanji (ainda marcado) | REPROVADO | markedText = にほん |
| TextKit 2 | JA-03 | japonês: retângulo do texto marcado (firstRect) dentro da janela do editor | APROVADO | firstRect (x 133, y 452, 0×18), janela (x 120, y 168, 1100×792) |
| TextKit 2 | JA-04 | japonês: janela de candidatos aparece | APROVADO | Orka PoC-1 (x 244, y 473, 416×146); Orka PoC-1 (x 125, y 476, 119×140) |
| TextKit 2 | JA-05 | japonês: janela de candidatos junto ao texto marcado | APROVADO | candidatos (x 244, y 473, 416×146), texto marcado (x 133, y 452, 0×18) |
| TextKit 2 | JA-06 | japonês: Enter confirma e insere no documento o texto composto | APROVADO | esperado = にほん, inserido = にほん, hasMarkedText = false, Enter pressionado 2× |
| TextKit 2 | JA-07 | japonês: cursor depois do texto confirmado | APROVADO | cursor 617 → 620, esperado 620 |
| TextKit 2 | LL-01 | linha longa: AXRangeForLine cobre a linha inteira | APROVADO | tamanho 103130 UTF-16 |
| TextKit 2 | LL-03 | linha longa: retângulo do cursor via acessibilidade responde em menos de 100 ms | APROVADO | AXBoundsForRange levou 0.00 s (com resposta) |
| TextKit 2 | LL-02 | linha longa: cursor na coluna 1.000 fica visível (rolagem horizontal) | APROVADO | cursor (x 656, y 541, 0×18), janela (x 120, y 168, 1100×792) |
| TextKit 2 | LL-JA-01 | japonês: "nihon" vira texto marcado em hiragana | REPROVADO | markedText = , markedRange = {?, ?} |
| TextKit 2 | LL-JA-02 | japonês: espaço converte para kanji (ainda marcado) | REPROVADO | markedText = にほん |
| TextKit 2 | LL-JA-03 | japonês: retângulo do texto marcado (firstRect) dentro da janela do editor | APROVADO | firstRect (x 657, y 559, 0×18), janela (x 120, y 168, 1100×792) |
| TextKit 2 | LL-JA-04 | japonês: janela de candidatos aparece | APROVADO | Orka PoC-1 (x 767, y 580, 416×146); Orka PoC-1 (x 648, y 583, 119×140) |
| TextKit 2 | LL-JA-05 | japonês: janela de candidatos junto ao texto marcado | APROVADO | candidatos (x 767, y 580, 416×146), texto marcado (x 657, y 559, 0×18) |
| TextKit 2 | LL-JA-06 | japonês: Enter confirma e insere no documento o texto composto | APROVADO | esperado = にほん, inserido = にほん, hasMarkedText = false, Enter pressionado 2× |
| TextKit 2 | LL-JA-07 | japonês: cursor depois do texto confirmado | APROVADO | cursor 4807 → 4810, esperado 4810 |
| TextKit 2 | VO-01 | VoiceOver real: fala, foco e navegação | VALIDAÇÃO HUMANA | VoiceOver desligado; ligá-lo é um ajuste de acessibilidade do sistema (ver relatório) |

## Roteiro com o VoiceOver ligado

Teclas enviadas pelo caminho de hardware com o VoiceOver ligado. Depois de cada passo, o roteiro procura o texto falado na árvore de acessibilidade do próprio VoiceOver, sem capturar a tela.

| Editor | Passo | Texto obtido do VoiceOver |
| --- | --- | --- |
| coretext | 01-foco-inicial | (nenhum texto exposto pelo VoiceOver) |
| coretext | 02-seta-baixo | (nenhum texto exposto pelo VoiceOver) |
| coretext | 03-seta-baixo | (nenhum texto exposto pelo VoiceOver) |
| coretext | 04-seta-direita | (nenhum texto exposto pelo VoiceOver) |
| coretext | 05-digitar-x | (nenhum texto exposto pelo VoiceOver) |
| coretext | 06-shift-direita | (nenhum texto exposto pelo VoiceOver) |
| coretext | 07-vo-ler-linha | (nenhum texto exposto pelo VoiceOver) |
| coretext | 08-vo-descrever | (nenhum texto exposto pelo VoiceOver) |
| textkit2 | 01-foco-inicial | (nenhum texto exposto pelo VoiceOver) |
| textkit2 | 02-seta-baixo | (nenhum texto exposto pelo VoiceOver) |
| textkit2 | 03-seta-baixo | interrompido: o app perdeu o primeiro plano; nenhuma tecla enviada |

## Capturas

Geradas pelo próprio app (renderização das views); não incluem janelas de outros processos.

| Captura | O que mostra |
| --- | --- |
| [coretext-1mib-selecao.png](poc-1-evidence/coretext-1mib-selecao.png) | Core Text: "abc" selecionado com Shift+seta |
| [textkit2-1mib-selecao.png](poc-1-evidence/textkit2-1mib-selecao.png) | TextKit 2: mesma seleção |
| [coretext-1mib-japones-conversao.png](poc-1-evidence/coretext-1mib-japones-conversao.png) | Core Text: "にほん" em composição, sublinhado, na linha 15. A linha perde o destaque de sintaxe durante a composição |
| [textkit2-1mib-japones-conversao.png](poc-1-evidence/textkit2-1mib-japones-conversao.png) | TextKit 2: mesma composição |
| [coretext-longline-LL-japones-conversao.png](poc-1-evidence/coretext-longline-LL-japones-conversao.png) | Core Text: composição na linha longa, fora da área visível |
| [coretext-longline-linha-longa.png](poc-1-evidence/coretext-longline-linha-longa.png) | Core Text: cursor na coluna 1.000 fora da área visível |
| [textkit2-longline-linha-longa.png](poc-1-evidence/textkit2-longline-linha-longa.png) | TextKit 2: rola horizontalmente até o cursor |
