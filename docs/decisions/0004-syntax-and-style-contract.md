# ADR 0004 — Sintaxe: Tree-sitter incremental e contrato de estilos

- **Status:** ACEITA, com limitações conhecidas (seção 6) e pendências (seção 8)
- **Data:** 2026-11-22
- **Aprovação:** fundador (D7, conclusão da PoC-4)
- **Proposta por:** Engenheiro Principal de Produto, com base na PoC-4 (Engenheiro de Linguagem, revisão do Engenheiro de Desempenho)
- **Evidência:** [relatório da PoC-4](../benchmarks/poc-4-syntax.md), [parecer de desempenho](../benchmarks/poc-4-syntax-performance-review.md), [validação final](../benchmarks/poc-4-validation.md), [implementação pós-validação](../benchmarks/poc-4-implementation.md), resultados brutos em `docs/benchmarks/poc-4-*`
- **Código de referência:** `poc/syntax/`, integrado em `main` no merge `8f49d70` (implementação em `135b7c1`). Continua sendo código de PoC: serve de referência, não de código de produção.
- **Relacionadas:** [ADR 0001](0001-text-storage.md) (snapshots da rope), [ADR 0002](0002-rust-swift-boundary.md) (fronteira e dados empacotados), [ADR 0003](0003-rendering.md) (R3 e R4)

## 1. Contexto

O destaque de sintaxe precisa ser correto e incremental sem custar tempo na tecla e sem "piscar" (ADR 0003, R4). A D7 aprovou o Tree-sitter com gramáticas embutidas e curadas; a D9 rejeitou gramáticas carregadas dinamicamente. A PoC-4 respondeu se o parsing incremental em segundo plano, a partir de snapshots da rope, cumpre isso.

Resultados que sustentam a decisão (Mac mini M1, 8 GB):

| Aspecto | Resultado |
| --- | --- |
| Custo na thread principal por edição | microssegundos (p99 de 3 a 23 µs em 1 MiB; abaixo de 1,3% de um quadro no pior caso) |
| Correção do incremental | 0 divergência fora de região com erro em 6.022 comparações com o parse do zero |
| Estilos existentes durante a edição | nunca somem por causa do mecanismo |
| Memória da árvore | 43× o texto em código, 160× em Markdown; sem vazamento |
| Arquivos grandes sem limite | 100 MiB de Rust: 4,2 GB e segundos por tecla |

## 2. Decisões arquiteturais

Estas decisões só mudam por novo ADR.

1. **Tree-sitter é o mecanismo de parsing incremental** do editor, com gramáticas compiladas no binário (D7, D9). O conjunto inicial é Rust, TypeScript, Markdown (bloco e inline) e Swift, todos sob licença MIT. O destaque consulta a árvore incremental diretamente; o `tree-sitter-highlight` não é usado, porque exige o texto contíguo e refaz o parse do zero.
2. **Três etapas separadas:**
   - **edição**, na thread principal: altera a rope, registra a edição e publica um snapshot (clone O(1), ADR 0001) com uma revisão;
   - **parsing**, numa thread de trabalho: aplica as edições à árvore, faz o reparse lendo o snapshot em pedaços, sem copiar o documento, e consulta os estilos;
   - **apresentação**, na thread principal: aceita o resultado mais novo e monta os estilos do quadro.

   A tecla nunca espera pelo parser: sem lock no caminho da edição, e a thread principal só faz `try_recv`.
3. **Bytes UTF-8 são a representação canônica no núcleo.** Árvore, edições, spans e deslocamentos ficam em bytes em todo o núcleo e no worker.
4. **Conversão para UTF-16 na thread principal, por linha visível,** no momento de montar o quadro, depois do deslocamento pelas edições pendentes. A saída por linha é empacotada como quádruplas `[linha, início16, comprimento16, estilo]` num vetor de bytes (dados empacotados, ADR 0002). UTF-16 é a unidade do Core Text e do `NSAttributedString`.
5. **Orçamento de memória com três modos de destaque**, escolhidos por documento e reavaliados a cada pedido:
   - **completo:** árvore incremental do arquivo inteiro;
   - **janela:** parse só de um trecho em volta do viewport; a memória fica proporcional à janela;
   - **desligado.**

   Sair do modo completo descarta a árvore e devolve a memória.
6. **Proteções**, que agem sem trocar de arquitetura:
   - **gramática que não reconhece o arquivo:** se a fração de bytes não reconhecidos no primeiro parse passar de um limiar, o destaque fica desligado até o arquivo ser reaberto. Erros de digitação não contam;
   - **latência elevada:** reparses lentos seguidos levam ao modo janela; o modo completo é tentado de novo depois de um tempo ocioso, com intervalo crescente;
   - **atualização destrutiva:** se um resultado vindo de árvore com erro apagaria a maior parte das cores visíveis, os estilos anteriores ficam (deslocados até a revisão do resultado) e a revisão avança. Depois de algumas proteções seguidas, o resultado seguinte é aceito como vier, para não esconder o estado real por tempo indefinido.
7. **Concorrência e atualização:**
   - cada resultado leva a revisão do snapshot que o gerou; a thread principal aceita só revisões maiores que a exibida e descarta as antigas;
   - pedidos pendentes são agrupados; um reparse superado por uma revisão nova pode ser cancelado, mas só depois de um tempo mínimo de trabalho e com um teto de cancelamentos seguidos, para o parser não ficar sem terminar nunca;
   - até o resultado novo chegar, o último resultado aceito é exibido **deslocado pelas edições feitas depois dele**: o texto antes da edição não muda, o texto depois é deslocado, e o texto digitado dentro de uma palavra herda o estilo dela. É isso que garante o R4 do ADR 0003;
   - injeções (por exemplo, código dentro do Markdown) têm uma árvore por trecho, reparseada só quando o trecho é tocado.

## 3. Contrato de estilos entre núcleo e renderização

Insumo do R4 (ADR 0003). O formato exato da chamada UniFFI fica para a implementação, sob estas regras:

- **Unidade:** UTF-16 na saída para a renderização; bytes UTF-8 em todo o resto.
- **Granularidade:** só as linhas visíveis, por quadro.
- **Formato:** vetor de bytes com quádruplas `u32` `[linha, início16, comprimento16, estilo]`, buffers reaproveitados entre quadros.
- **Estilo:** categoria `u8` estável. A tabela de categoria para cor pertence ao tema, do lado Swift.
- **Versionamento:** todo resultado carrega a revisão; resultado de revisão antiga nunca é aplicado.
- **Modo:** a renderização sabe o modo de destaque do documento, para poder avisar o usuário quando o destaque estiver degradado.

## 4. Parâmetros operacionais ajustáveis

Estes valores **não são decisões arquiteturais**. São os valores atuais de `HighlightBudget`, `CancelPolicy` e das constantes `GUARD_*` em `poc/syntax/src/`, escolhidos para o Mac de referência de 8 GB. Podem mudar com medição, sem novo ADR, registrando o motivo.

| Parâmetro | Valor atual | Base |
| --- | --- | --- |
| Pico de memória estimado por documento, no modo completo | 192 MiB | Fator de pico do T4: 47× em código, 160× em Markdown → modo completo até ~4,1 MiB em código e ~1,2 MiB em Markdown |
| Limite do modo completo no Markdown, por latência | 256 KiB | T2: 93 KiB passa, 909 KiB reprova |
| Limite do modo janela (acima dele, desligado) | 128 MiB | Memória proporcional à janela |
| Margem da janela | viewport ± 32 KiB, alinhada a início de linha | Concordância ≥ 98% com o modo completo |
| Histerese na troca de modo | 10% | Evita alternar ao colar e desfazer perto do limite |
| Gramática que não reconhece o arquivo | > 50% dos bytes não reconhecidos no primeiro parse | `.swiftinterface` reais: 9–18% |
| Latência elevada | 5 reparses seguidos ≥ 100 ms → janela | — |
| Nova tentativa do modo completo | 2 s ocioso, dobrando até 60 s | — |
| Atualização destrutiva | perda de mais da metade dos bytes com estilo no viewport (mínimo 64 bytes); desiste após 3 proteções seguidas | 0,5–0,6% das teclas em arquivos com erro |
| Cancelamento de reparse | só depois de 8 ms de trabalho; no máximo 2 seguidos | Cancelar sempre deixava o parser sem terminar |

## 5. Consequências

**Positivas**
- A tecla não depende do tamanho do arquivo nem do parser.
- O destaque nunca some de uma vez: degrada de forma controlada e visível.
- A memória por documento tem teto.
- Nenhum ADR anterior precisa mudar: os ADRs 0001, 0002 e 0003 se sustentam.

**Negativas e riscos**
- Gramáticas em C são código nativo no processo do editor: entram na revisão de segurança, com prioridade para fuzzing dos scanners.
- O modo janela perde contexto fora da janela: um comentário de bloco ou uma string aberta antes dela não é visto.
- Cada gramática nova traz um custo de binário (as quatro somam 9,2 MiB) e precisa de validação própria.

## 6. Limitações conhecidas

| Limitação | Situação |
| --- | --- |
| Markdown acima do orçamento de um quadro (p99 ~19–24 ms em 1 MiB) | Mitigada pelo modo janela acima de 256 KiB e pelos estilos deslocados; custo do modo janela no Markdown não medido |
| Cauda alta em TypeScript e Swift em algumas posições (C4.2) | Coberta pelos estilos deslocados; causa não investigada |
| Texto novo fica 2 a 5 quadros sem cor (T5, T6) | Aceita; depende também do R3 do ADR 0003 |
| Edições que quebram a estrutura custam 50 ms a 1 s | Proteção por latência e estilos deslocados |
| Memória retida pelo alocador depois de fechar (24–58% do pico) | Sem vazamento; retenção do alocador |
| Orçamento de memória por documento, não global | Vários arquivos grandes abertos somam sem limite |
| TypeScript sem validação em código real | Só corpus sintético |
| Medido numa máquina só (M1, 8 GB, macOS 26) | A verificação no macOS 15 segue o critério do ADR 0003 |

## 7. Possibilidades de evolução

- Orçamento global de memória entre documentos, ou pela memória livre do sistema.
- Reaproveitar a árvore da janela entre pedidos no mesmo trecho.
- Destaque léxico simples como alternativa ao modo desligado em arquivos enormes.
- Compilar as consultas de destaque fora da thread principal, na primeira abertura de cada linguagem (a do Swift custa ~160–200 ms).
- Reparse completo em segundo plano quando o usuário para de digitar, para convergir mais cedo em código com erro.

## 8. Pendências

Não bloqueiam este ADR. Ficam para quando a parte correspondente do editor for implementada:

1. **Fechamento automático de pares** ligado por padrão: recomendado pela PoC, porque tira do caminho comum o pior caso do Rust (abrir `"`). É comportamento de edição, não deste mecanismo; decisão do fundador.
2. **Metas de latência que a PoC não cumpre** (Markdown, um quadro para texto novo, C4.1 no ritmo humano): aceitar como estão ou exigir no produto. Ligadas à ratificação dos orçamentos (D16).
3. **Revisão de segurança das gramáticas:** fuzzing dos scanners em C, textos de licença que faltam nos pacotes do TypeScript e do Markdown, gramática TSX compilada sem uso.
4. **Consolidação com a PoC-5:** revisões e posições compartilhadas com o cliente LSP. A PoC-5 está pausada.

## 9. Dependências e sequência

Como no ADR 0003, este ADR **não autoriza** começar código de produção. O código de `poc/syntax/` é referência. A implementação do destaque no editor segue a fundação (Passo 4), o design de renderização e o protocolo de `AGENT_COORDINATION.md`.
