# PoC-1 — Superfície de texto e renderização

- **Agente:** Engenheiro Principal de Renderização (3), com metodologia do Engenheiro de Desempenho (5)
- **Data:** 2026-11-21
- **Status:** CONCLUÍDA — D5 aprovada pelo fundador em 2026-11-21 ([ADR 0003](../decisions/0003-rendering.md)); os itens da seção 7.5 passaram a ser critérios de conclusão da implementação
- **Decisão que depende desta PoC:** D5 (renderização)
- **Código:** `poc/render/` (descartável). Montar e rodar: `poc/render/build.sh --run`
- **Resultados brutos:** [poc-1-rendering-raw-results.md](poc-1-rendering-raw-results.md)
- **Evidência de diagnóstico:** [poc-1-textkit2-sample.md](poc-1-textkit2-sample.md)

## Resumo

**Recomendação para D5: Core Text com viewport próprio**, lendo o texto do núcleo Rust (ADRs 0001 e 0002). Há quatro requisitos de projeto que esta PoC tornou obrigatórios (seção 5).

O TextKit 2, na configuração padrão (`NSTextView` + `NSTextContentStorage`), não atende ao Orka:

- cada tecla custa tempo proporcional ao texto que vem depois do cursor: 73 ms por tecla num arquivo de 1 MiB;
- abrir um arquivo de 100 MiB levou **90 segundos** e consumiu **cerca de 10 GB**, num Mac de 8 GB.

O Core Text fez o mesmo arquivo de 100 MiB abrir em 76 ms, com teclas de 5 ms e rolagem sem quadros perdidos.

Uma ressalva vale para as duas abordagens: **nenhuma lida bem com linhas de 100 mil caracteres** sem trabalho adicional (2 a 5 segundos por tecla). No Core Text a solução está sob nosso controle; no TextKit 2, não.

**Estado da validação de método de entrada e acessibilidade (seção 7):**

- O Core Text teve **o mesmo resultado que o `NSTextView` nativo** em acessibilidade, navegação, seleção, edição com teclas reais e no **método de entrada japonês real**: composição, janela de candidatos junto ao texto e confirmação.
- Os defeitos reais vêm de linhas muito longas (requisitos 1 e 2) e do acabamento da composição (requisito 4).
- **O que o VoiceOver fala** depende de validação humana: ele rodou sobre o editor sem erro, mas o texto falado não é observável pelo agente sem capturar a tela.

## 1. Pergunta

Uma superfície de texto própria (Core Text + viewport) cumpre os orçamentos de latência e rolagem, mantendo método de entrada e acessibilidade funcionando? O TextKit 2 seria suficiente?

## 2. O que foi feito

Um app AppKit (`poc/render/`) com dois editores. Os dois recebem o mesmo texto e o mesmo destaque sintético, sem quebra de linha e com altura de linha fixa de 18 pt.

| | A — TextKit 2 | B — Core Text com viewport próprio |
| --- | --- | --- |
| Armazenamento | `NSTextStorage` (cópia do documento fora do Rust) | Núcleo Rust (rope `crop`) via UniFFI, dados empacotados |
| Layout e desenho | `NSTextView` com `NSTextLayoutManager` | `CTLine` só para as linhas visíveis, com cache; uma view do tamanho da área visível, reposicionada a cada rolagem |
| Destaque | Atributos de renderização nas linhas visíveis | Spans vindos do núcleo |
| Método de entrada | Nativo do `NSTextView` | `NSTextInputClient` implementado (cerca de 60 linhas) |
| Acessibilidade | Nativa | Protocolo de texto do `NSAccessibility` implementado (cerca de 40 linhas) |
| Código do editor (sem comentários e linhas em branco) | ~115 linhas | ~415 linhas |

O harness roda dentro do app, cada combinação de editor e documento num processo separado. Ele:

- envia teclas sintéticas pela janela (`NSWindow.sendEvent`), que passam pelo método de entrada como uma tecla real;
- rola a tela a cada quadro do monitor, via `CADisplayLink`;
- termina cada medição com `CATransaction.flush()`, para incluir o desenho;
- verifica automaticamente: composição de texto marcado (simulando um método de entrada japonês), posição da janela de candidatos, papel de acessibilidade, número de caracteres, linha do cursor, texto da linha e leitura do valor completo.

Documentos: 1 MiB de código, 100 MiB de código e um arquivo curto com uma linha de 100 mil caracteres (com acentos, CJK e emojis).

## 3. Resultados

Mac mini M1, 8 GB, monitor 4K a 60 Hz. Orçamento por quadro: 8,3 ms (120 Hz, meta da avaliação de viabilidade). Valores em p99, exceto onde indicado.

### Arquivos de código

| Cenário | Core Text 1 MiB | TextKit 2 1 MiB | Core Text 100 MiB | TextKit 2 100 MiB |
| --- | --- | --- | --- | --- |
| Abrir e desenhar o primeiro quadro | **63 ms** | 708 ms | **76 ms** | ❌ 89.804 ms |
| Memória do editor¹ | **41 MiB** | 128 MiB | **245 MiB** | ❌ ~10.143 MiB |
| Tecla (evento → layout → desenho) | **5,8 ms** | ❌ 92,5 ms | **6,1 ms** | não medido² |
| Apagar (backspace) | **6,1 ms** | ❌ 438 ms | **6,2 ms** | não medido² |
| Rolagem contínua, trabalho por quadro | **6,0 ms**, 0 perdidos | ❌ 13,1 ms, 0 perdidos³ | **6,2 ms**, 0 perdidos | não medido² |
| Salto de rolagem (arrastar a barra) | **7,3 ms** | ❌ 845 ms | **6,9 ms** | não medido² |
| Ler o valor completo para acessibilidade | 0,8 ms | 8 µs | ⚠️ 96 ms | — |

¹ Aumento da memória do processo ao criar o editor. O texto de origem já estava carregado antes. No Core Text de 100 MiB, inclui a rope (cerca de 105 MiB) e a cópia temporária usada para atravessar a fronteira, que o alocador não devolve de imediato ao sistema.
² O processo foi encerrado depois de 9 minutos: com cerca de 10 GB num Mac de 8 GB, o sistema entrou em swap.
³ Nenhum quadro perdido porque o monitor é de 60 Hz (16,7 ms por quadro). A 120 Hz, 13 ms excederia o quadro.

### Linha de 100 mil caracteres

| Cenário | Core Text | TextKit 2 |
| --- | --- | --- |
| Abrir | 62 ms | 123 ms |
| Tecla (p50) | ❌ 4.872 ms | ❌ 2.118 ms |
| Rolagem contínua (p99) | ❌ 51 ms, 29 quadros perdidos | ❌ 212 ms, 154 quadros perdidos |

### Verificações automáticas

Todas passaram nos dois editores e nos três documentos, com uma exceção esperada: no Core Text com a linha longa, a janela de candidatos ficou fora da janela do app (x = 8.607 pt). O cursor estava 1.000 caracteres para dentro da linha, e a PoC não tem rolagem horizontal. Isso é uma limitação da PoC, não um defeito da abordagem, mas confirma que a rolagem horizontal precisa existir antes do método de entrada funcionar em linhas longas.

## 4. Análise

### TextKit 2: o custo está dentro do framework

A primeira hipótese era que o custo viesse do destaque implementado na PoC. Isso foi descartado: desligando o destaque (`ORKA_TK2_HIGHLIGHT=0`), a tecla continua custando cerca de 72 ms, com ou sem quebra de linha.

A segunda hipótese era que o TextKit 2 fizesse layout desde o início até o cursor. Também foi descartada: com o cursor no início o custo é **maior** (103 ms), e perto do fim é menor (33 ms).

A amostragem de pilha ([evidência](poc-1-textkit2-sample.md)) mostrou a causa. A cada edição, o `NSTextContentStorage` percorre os parágrafos em cache **depois** do ponto editado e atualiza o intervalo de cada um (`updateRangesForTextElement:locationDelta:`). O custo de uma tecla é proporcional ao número de parágrafos depois do cursor. Isso é comportamento interno do framework; o Orka não tem como corrigir.

Outros problemas observados: o salto de rolagem chega a 845 ms, porque o TextKit 2 estima alturas e precisa fazer o layout do caminho até o destino. A abertura de 100 MiB levou 90 s e 10 GB.

**Alternativa não testada:** substituir o `NSTextContentStorage` por um `NSTextContentManager` próprio, apoiado no núcleo Rust, poderia evitar o custo por edição. Isso manteria o layout estimado do TextKit 2 (os saltos de rolagem) e exigiria implementar uma API pouco documentada. Com o Core Text já atendendo, não recomendo investir nessa linha.

### Core Text: dentro do orçamento, com margem estreita

Com o desenho incluído, tecla e quadro de rolagem ficam entre 4,5 e 6,2 ms (p99), qualquer que seja o tamanho do documento. É o resultado esperado de desenhar só o que está visível.

A margem até 8,3 ms é estreita porque a PoC **redesenha a área visível inteira** a cada tecla e a cada quadro, rasterizando o texto na CPU numa tela 4K. Antes de incluir o desenho, editar e preparar o layout custava cerca de 0,3 ms. Ou seja, quase todo o tempo é desenho. As otimizações conhecidas (seção 5, item 3) atacam exatamente isso.

### Linhas muito longas: problema das duas abordagens

No Core Text, a amostragem mostrou que `CTLineGetOffsetForStringIndex` (posição x do cursor) percorre a linha inteira. Em 100 mil caracteres, isso custa segundos. Criar a `CTLine` inteira também é caro. O TextKit 2 sofre do mesmo problema por dentro (2,1 s por tecla), e lá não temos acesso para corrigir.

## 5. Recomendação

**D5 — Aprovado (ADR 0003): Core Text com viewport próprio**, com o núcleo Rust como única fonte do texto. Quatro requisitos de projeto passam a ser obrigatórios:

1. **Layout segmentado de linhas longas.** Linhas acima de um limite (por exemplo, alguns milhares de caracteres) são divididas em segmentos para layout, e só os segmentos visíveis são compostos. Isso também prepara a quebra de linha visual.
2. **Rolagem horizontal** (ou quebra de linha visual), antes de considerar o método de entrada pronto: a janela de candidatos depende de o cursor estar visível.
3. **Invalidação parcial do desenho**, para alargar a margem do orçamento:
   - redesenhar só as linhas alteradas, com uma camada ou bloco por grupo de linhas;
   - na rolagem, reaproveitar o conteúdo já rasterizado e desenhar só as faixas novas.

   A meta é ficar abaixo de 2 ms por tecla.

4. **Composição de método de entrada com o mesmo acabamento do texto normal.** A linha em composição mantém o destaque de sintaxe, e o texto marcado respeita os segmentos e estilos de sublinhado informados pelo método de entrada (achados da seção 7.2).

Pontos de atenção que não impedem a decisão:

- **Leitura do valor completo para acessibilidade em documentos enormes** (96 ms em 100 MiB). Investigar se o VoiceOver pede o valor inteiro na prática (teste manual) e, se pedir, guardar uma cópia em cache ou limitar o valor em documentos gigantes.
- **Quebra de linha visual** não foi testada. Com alturas de linha variáveis, o cálculo "linha × 18 pt" deixa de valer, e o núcleo vai precisar de um índice de alturas. Isso fica para o design da renderização.
- **Metal** não se justifica: o gargalo medido é rasterizar texto, que o Core Text faz bem. A invalidação parcial deve resolver antes de qualquer mudança de tecnologia.

## 6. Limitações

- **Monitor de 60 Hz.** Medimos o trabalho por quadro contra 8,3 ms, mas só contamos quadros perdidos a 60 Hz. A latência "tecla até a tela" completa (composição pelo WindowServer e espera do quadro) não foi medida; ela acrescenta até um quadro.
- **macOS 26.7.** A versão mínima é o macOS 15 (D15). Os resultados do TextKit 2 em especial podem variar entre versões. Repetir no macOS 15 (máquina virtual) antes de fechar o ADR.
- **Teclas sintéticas.** Passam pelo método de entrada, mas não substituem um teclado real com um método de entrada japonês. Ver seção 7.
- **Editor mínimo.** O Core Text da PoC não tem seleção, múltiplos cursores, quebra de linha nem rolagem horizontal. A complexidade real será bem maior que as ~415 linhas da PoC.
- **Uma execução válida** por combinação. Os números do Core Text foram estáveis entre os documentos. Os do TextKit 2 variam com a posição do cursor, como explicado na seção 4.

## 7. Validação de método de entrada e acessibilidade

Executada pelo agente em 2026-11-21, sem passos técnicos delegados ao fundador além de dois ajustes do sistema que o agente não altera: habilitar o Japonês – Romaji e ligar o VoiceOver.

**Método.** Um validador externo (`poc/render/validation/Validator.swift`):

- abre o app e envia **teclas reais**;
- lê a árvore de acessibilidade pela **mesma API que o VoiceOver usa** (`AXUIElement`);
- escuta as notificações de acessibilidade;
- localiza a janela de candidatos do método de entrada.

O TextKit 2 (`NSTextView` nativo) roda a mesma bateria como **controle**: quando os dois se comportam igual, o resultado diz algo sobre o método de teste ou sobre o sistema, não sobre o editor.

Para esta validação, o editor Core Text ganhou **seleção mínima**: Shift+setas, digitação e composição substituindo a seleção, seleção exposta à acessibilidade.

**Registro completo, com a evidência de cada teste:** [poc-1-validation.md](poc-1-validation.md).

### 7.1. Aprovados no Core Text

| Área | Resultado |
| --- | --- |
| Identificação para o VoiceOver | Elemento focado é uma área de texto (`AXTextArea`), com rótulo e número de caracteres |
| Cursor e navegação | Cursor posicionável pela acessibilidade; setas mudam de linha e de caractere; um emoji com ZWJ (5 unidades UTF-16) é atravessado como um único grafema |
| Leitura de linha | O texto da linha do cursor (`AXRangeForLine` + `AXStringForRange`), que o VoiceOver lê ao navegar por linha, está correto |
| Notificações | `AXValueChanged` ao digitar e `AXSelectedTextChanged` ao mover o cursor |
| Edição com teclas reais | Digitação; backspace apaga o emoji inteiro |
| Seleção | Shift+seta seleciona; `AXSelectedText` correto; digitar substitui a seleção; realce desenhado ([captura](poc-1-evidence/coretext-1mib-selecao.png)) |
| **Japonês real (Kotoeri Romaji)** | "nihon" vira texto marcado "にほn" e é desenhado no lugar do cursor ([captura](poc-1-evidence/coretext-1mib-japones-conversao.png)); `firstRect` dentro da janela; **janela de candidatos aparece junto ao texto marcado** (candidatos em x 303, y 473; texto marcado em x 192, y 452); Enter confirma "にほん" no documento; cursor fica depois do texto confirmado |
| Japonês na linha longa | Composição, confirmação e cursor corretos |

Em todos esses itens, o Core Text teve **o mesmo resultado que o `NSTextView` nativo**.

### 7.2. Reprovados no Core Text — defeitos reais

| Teste | Evidência | Causa e correção |
| --- | --- | --- |
| Cursor na coluna 1.000 da linha longa visível | Cursor em x = 8.554 pt, fora da janela | Sem rolagem horizontal na PoC (requisito 2, seção 5). O TextKit 2 passou |
| Posição do cursor via acessibilidade em menos de 100 ms, na linha longa | `AXBoundsForRange` levou 3,9–4,1 s | `CTLineGetOffsetForStringIndex` percorre a linha inteira (requisito 1, seção 5). O TextKit 2 respondeu em menos de 1 ms |
| Japonês na linha longa: retângulo do texto marcado e janela de candidatos junto ao texto | Texto marcado em x = 8.554; a janela de candidatos foi parar na borda da tela | Mesma causa: o cursor fora da área visível |
| *Achado visual*: a linha em composição perde o destaque de sintaxe | [Captura](poc-1-evidence/coretext-1mib-japones-conversao.png), linha 15 | A PoC desenha a linha em composição sem os spans. Corrigir mesclando texto marcado e spans (novo requisito 4) |
| *Achado visual*: composição com sublinhado único | Mesma captura | O método de entrada informa segmentos (cláusulas) com estilos de sublinhado; a PoC ignora. Respeitar os atributos do texto marcado (requisito 4) |

### 7.3. Reprovados iguais no controle — limitação do método de teste

| Teste | O que aconteceu nos dois editores | Leitura |
| --- | --- | --- |
| "Pressione e segure" (menu de acentos) | Teclas sintéticas não abrem o menu: "e2" ou "eee" | O gesto parece exigir uma tecla física pressionada |
| Japonês: espaço converte para kanji | O texto continua "にほん" e a lista de candidatos abre | Com teclas sintéticas o espaço abre a lista sem trocar o texto marcado. O primeiro Enter fecha a lista; o segundo confirma |

**Problema do método corrigido durante a validação.** Eventos entregues direto ao processo, com o texto Unicode já preenchido, não passam pelo método de entrada japonês. Os testes de japonês usam o caminho de hardware (HID), só com o código da tecla física, e só enviam se o app estiver em primeiro plano.

### 7.4. VoiceOver real

| Tentativa | Resultado |
| --- | --- |
| 1ª, com captura de tela para ler as legendas | Interrompida. A captura abriu um pedido de permissão de privacidade do macOS, que o agente não tocou, e pegou conteúdo pessoal fora do teste, apagado na hora. Sem evidência válida |
| 2ª, lendo as legendas pela API de acessibilidade, sem captura | O VoiceOver ligado acompanhou os 8 passos no Core Text: setas, digitação, seleção, VO+L (ler linha) e VO+F3 (descrever). O app não travou nem gerou erro. **O VoiceOver não expõe o texto falado pela acessibilidade**, então não há registro do que ele disse. No TextKit 2, o app perdeu o primeiro plano no passo 3 e o roteiro parou |

**Conclusão: VALIDAÇÃO HUMANA.** O agente confirmou tudo o que o VoiceOver *consome* (seção 7.1), mas não consegue confirmar o que ele *fala* sem capturar a tela ou ouvir.

### 7.5. O que depende de uma pessoa

| Item | Por que o agente não consegue | Alternativa mais simples |
| --- | --- | --- |
| O que o VoiceOver fala | O texto falado não é exposto pela acessibilidade; capturar a tela foi descartado por privacidade | Cerca de 1 minuto: VoiceOver ligado, app interativo, setas para cima e para baixo, ouvir se ele lê a linha |
| "Pressione e segure" | Exige uma tecla física pressionada | Cerca de 30 segundos: segurar "e" e escolher "2" |
| Conversão para kanji com espaço | Com teclas sintéticas o espaço não troca o texto marcado, nem no `NSTextView` | Digitar "nihon" + espaço com o teclado real e ver 日本 |

```bash
poc/render/build/OrkaRenderPoC.app/Contents/MacOS/OrkaRenderPoC --interactive coretext 1mib
```

## 8. Próximos passos

1. Validação humana opcional da seção 7.5 (cerca de 2 minutos).
2. O fundador decide D5.
3. Se aprovada: ADR 0003 (renderização), incluindo os quatro requisitos da seção 5, e `RENDERING.md` com o desenho detalhado.
4. Repetir as medições no macOS 15.
5. PoC-4 (Tree-sitter) e PoC-5 (LSP), que podem rodar em paralelo.
