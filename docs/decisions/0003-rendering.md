# ADR 0003 — Renderização: Core Text com viewport próprio

- **Status:** ACEITA, com requisitos obrigatórios e critérios de conclusão (seções 3 e 4)
- **Data:** 2026-11-21
- **Aprovação:** fundador (D5)
- **Proposta por:** Engenheiro Principal de Produto, com base na PoC-1 (Engenheiro de Renderização + Engenheiro de Desempenho)
- **Evidência:** [PoC-1 — relatório](../benchmarks/poc-1-rendering.md), [resultados brutos](../benchmarks/poc-1-rendering-raw-results.md), [validação de método de entrada e acessibilidade](../benchmarks/poc-1-validation.md), [amostragem do TextKit 2](../benchmarks/poc-1-textkit2-sample.md)
- **Relacionadas:** [ADR 0001](0001-text-storage.md) (armazenamento), [ADR 0002](0002-rust-swift-boundary.md) (fronteira Rust/Swift)

## 1. Contexto

A superfície de texto precisa cumprir o orçamento de 8,3 ms por quadro, inclusive com arquivos grandes, sem abrir mão do método de entrada (IME) nem da acessibilidade (VoiceOver). A PoC-1 comparou o TextKit 2 (`NSTextView` com `NSTextContentStorage`) com uma superfície própria em Core Text, que lê o texto do núcleo Rust.

Resultados principais (Mac mini M1, 8 GB):

| | Core Text | TextKit 2 |
| --- | --- | --- |
| Abrir 100 MiB | 76 ms, ~245 MiB | 90 s, ~10 GB |
| Tecla, 1 MiB (p99) | 5,8 ms | 92,5 ms |
| Salto de rolagem, 1 MiB (p99) | 7,3 ms | 845 ms |
| Japonês real, acessibilidade, navegação, seleção | Mesmo resultado do `NSTextView` nativo | — |

O custo do TextKit 2 por tecla está dentro do framework: a cada edição, o `NSTextContentStorage` percorre os parágrafos que vêm depois do cursor. Esse custo não está sob controle do Orka.

## 2. Decisão

1. A superfície de texto do editor é **uma `NSView` própria que desenha com Core Text**, compondo e desenhando **somente as linhas visíveis**.
2. O **núcleo Rust é a única fonte do texto** (ADR 0001). A renderização lê o viewport pela fronteira UniFFI com dados empacotados (ADR 0002) e mantém apenas caches descartáveis (por exemplo, `CTLine` por linha).
3. O editor implementa diretamente o **`NSTextInputClient`** (método de entrada) e o **protocolo de texto do `NSAccessibility`** (VoiceOver).
4. **Metal não é adotado.** O gargalo medido é rasterizar texto, que o Core Text resolve; a renderização incremental (requisito R3) vem antes de qualquer mudança de tecnologia. Reavaliar só com medições que mostrem o Core Text insuficiente depois de R3.

## 3. Requisitos obrigatórios

A aprovação da tecnologia **não dispensa** estes requisitos. Cada um tem um critério de aceitação verificável. A implementação da superfície de texto só é considerada concluída quando todos forem atendidos.

| ID | Requisito | Origem na PoC-1 | Critério de aceitação |
| --- | --- | --- | --- |
| **R1** | **Segmentação de linhas muito longas.** Linhas acima de um limite são divididas em segmentos para layout; só os segmentos visíveis são compostos | Linha de 100 mil caracteres: 4,9 s por tecla; `CTLineGetOffsetForStringIndex` percorre a linha inteira | Linha de 100 mil caracteres: tecla, posição do cursor e `AXBoundsForRange` dentro do orçamento de R3 |
| **R2** | **Rolagem horizontal ou quebra visual de linha** | Cursor na coluna 1.000 fora da janela; janela de candidatos do japonês na borda da tela | Cursor sempre visível depois de editar ou mover; `firstRect` e a janela de candidatos junto ao cursor também em linhas longas. A escolha entre rolagem e quebra (ou ambas) é do design de renderização e vai ao fundador |
| **R3** | **Renderização incremental**: redesenhar só o que mudou; na rolagem, reaproveitar o que já foi rasterizado | A PoC redesenha a área visível inteira: 4,5–6,2 ms por tecla e por quadro | **Tecla, do evento ao desenho, abaixo de 2 ms (p99)** no Mac de referência; rolagem sem quadros perdidos a 120 Hz de trabalho (≤ 8,3 ms) |
| **R4** | **Destaque de sintaxe preservado durante a composição** do método de entrada | A linha em composição perdeu as cores na PoC | Linha em composição desenhada com os mesmos spans de estilo das demais, sem "piscar" ao iniciar ou terminar a composição |
| **R5** | **Segmentos e estilos de sublinhado do método de entrada respeitados** | A PoC usa um sublinhado único | Cláusulas e cláusula ativa desenhadas conforme os atributos recebidos em `setMarkedText` (`NSMarkedClauseSegment`, espessura e estilo de sublinhado) |
| **R6** | **Acessibilidade preservada e validada** | Todos os testes de acessibilidade da PoC passaram, exceto os de linha longa | A bateria do validador da PoC (testes AX, NAV, SEL e LL), ou sucessora, passa no Core Text e roda a cada mudança da superfície de texto. A leitura do valor completo em documentos enormes (96 ms em 100 MiB) é investigada e mitigada |

## 4. Critérios de conclusão da implementação

Além de R1–R6, a implementação da superfície de texto **não é considerada concluída** sem:

1. **Verificação no macOS 15** (versão mínima, D15): repetir as medições de desempenho da PoC-1 e a bateria de método de entrada e acessibilidade numa instalação de macOS 15 (máquina virtual ou física). Diferenças relevantes viram eventos de coordenação antes da conclusão.
2. **Validação manual do VoiceOver** por uma pessoa: navegação por linha e por caractere, digitação, seleção e leitura da linha (VO+L). Sem captura de tela de conteúdo alheio ao teste. Na PoC, o agente validou o que o VoiceOver consome (a árvore de acessibilidade), mas não o que ele fala.
3. **Validação humana do "pressione e segure"** (menu de acentos), que teclas sintéticas não acionam.
4. **Conversão japonesa completa com teclado real** ("nihon" → espaço → 日本 → Enter), que teclas sintéticas não reproduzem, nem no `NSTextView`.

## 5. Consequências

**Positivas**
- O custo de cada tecla independe do tamanho do documento.
- Uma única fonte de verdade para o texto (o núcleo Rust): sem sincronizar duas cópias.
- Controle total para corrigir os casos-limite (linhas longas, composição), o que o TextKit 2 não permite.

**Negativas e riscos**
- O Orka passa a ser responsável por funções que o AppKit dá prontas: seleção, método de entrada, acessibilidade, texto bidirecional, comportamento do cursor. A PoC tem cerca de 415 linhas; o editor real será bem maior.
- A acessibilidade deixa de vir "de graça": regressões precisam ser pegas por teste automático (R6).
- **Texto bidirecional** (árabe, hebraico) e **quebra visual de linha** não foram testados na PoC. A quebra de linha exige um índice de alturas de linha no núcleo, que entra no design de renderização.

## 6. Alternativas rejeitadas

| Alternativa | Motivo |
| --- | --- |
| TextKit 2 com `NSTextContentStorage` | Custo por tecla proporcional ao texto depois do cursor (73 ms em 1 MiB); 90 s e ~10 GB para abrir 100 MiB; saltos de rolagem de até 845 ms; documento duplicado fora do núcleo |
| TextKit 2 com um `NSTextContentManager` próprio | Não testado. Manteria o layout por altura estimada (saltos de rolagem) e exigiria implementar uma API pouco documentada |
| Metal | Sem necessidade medida; complexidade alta (atlas de glifos, shaping ainda pelo Core Text). Reavaliar só depois de R3, com medições |

## 7. Dependências e sequência

Esta decisão **não autoriza** começar a implementação de produção. A sequência continua a do relatório de viabilidade (seção 6) e o protocolo de `AGENT_COORDINATION.md`:

- a fundação (Passo 4) e o plano das fases precisam ser aprovados antes;
- a PoC-4 (Tree-sitter sobre snapshots) define o contrato de estilos que R4 usa;
- o design de renderização (`RENDERING.md`) detalha R1–R5 e a escolha de R2, e vai ao fundador antes do código de produção.
