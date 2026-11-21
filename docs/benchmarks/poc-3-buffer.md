# PoC-3 — Estrutura de armazenamento de texto

- **Agente:** Engenheiro Principal de Sistemas em Rust (2), com metodologia do Engenheiro de Desempenho (5)
- **Data:** 2026-11-21
- **Status:** CONCLUÍDA — recomendação aprovada pelo fundador em 2026-11-21 ([ADR 0001](../decisions/0001-text-storage.md))
- **Decisão que depende desta PoC:** D4 (`docs/engineering/feasibility-review.md`)
- **Código:** `poc/buffer/` (descartável)
- **Resultados brutos:** [poc-3-buffer-raw-results.md](poc-3-buffer-raw-results.md)

## Resumo

**Recomendação: rope, usando o crate `crop` (MIT) como implementação inicial, atrás de um tipo `Document` do próprio Orka.**

As duas ropes testadas (`crop` e `ropey`) fazem todas as operações em menos de 10 µs mesmo num documento de 100 MiB. Isso é cerca de 1.000 vezes abaixo do orçamento de um quadro (8,3 ms). As duas linhas de base falham em cenários que importam para o Orka:

- O **gap buffer** leva cerca de 40 ms para criar um snapshot de 100 MiB. Isso é quase cinco quadros perdidos a cada tecla, se o parser precisar de um snapshot.
- O **piece table** (com peças em lista) gasta até 10 ms numa tecla com 1.000 cursores, acima do orçamento.

## 1. Pergunta

Qual estrutura de texto atende ao núcleo do Orka, considerando:

1. latência de edição (digitação, edições espalhadas, múltiplos cursores);
2. **custo de snapshot**, para que parser, LSP e busca leiam em outra thread sem travar a digitação;
3. conversões de coordenadas: byte (Rust, Tree-sitter), linha e UTF-16 (LSP, `NSString`);
4. memória (o Mac de referência tem 8 GB);
5. comportamento em documentos de 100 MiB.

## 2. O que foi feito

Quatro implementações atrás da mesma interface (`TextBuffer`, em `poc/buffer/src/lib.rs`):

| Implementação | Origem | Observação |
| --- | --- | --- |
| `ropey` 1.6.1 | crate, MIT | Rope indexada por caractere; converte byte ↔ caractere a cada operação |
| `crop` 0.4.3 | crate, MIT | Rope indexada por byte (a mesma unidade do Tree-sitter), com métrica UTF-16 |
| Piece table | escrita para a PoC | Índices de linha e UTF-16 por buffer de origem, como no VS Code. Peças em `Vec`, não em árvore |
| Gap buffer | escrita para a PoC | Índice de linhas em coordenadas físicas. Sem índice UTF-16 |

As duas linhas de base foram escritas para a PoC e **não são de nível de produção**. Elas mostram o custo estrutural de cada abordagem, não o melhor que cada uma poderia alcançar (ver seção 6).

### Validação de correção

`poc/buffer/tests/differential.rs` aplica as mesmas edições aleatórias a cada implementação e a uma `String` de referência. Depois compara texto, contagem de linhas, início de cada linha e conversões byte ↔ linha ↔ UTF-16 em **todas** as fronteiras de caractere, além da leitura de viewport.

O texto mistura ASCII, acentos (2 bytes), CJK (3 bytes) e emojis com ZWJ (4 bytes, que viram pares substitutos em UTF-16). Também testa casos de borda (documento vazio, só `\n`, sem `\n` final) e o isolamento de snapshots.

**Resultado: 20 de 20 testes passam**, em release e em debug (com checagem de overflow). `cargo clippy` não emite avisos.

## 3. Resultados — documento de 100 MiB

Mac mini M1, 8 GB, macOS 26.7.3. Valores em p99 (o pior 1% das operações), exceto onde indicado.

| Cenário | crop | ropey | piece table | gap buffer |
| --- | --- | --- | --- | --- |
| Carregar (p50) | **13 ms** | 30 ms | 85 ms | 54 ms |
| Memória após carregar | **1,05×** o texto | 1,14× | 1,16× | 1,16× |
| Digitar 1 caractere | **84 ns** | 209 ns | 292 ns | 166 µs |
| Digitar + snapshot | **375 ns** | 667 ns | 2,5 µs (máx 139 µs) | ❌ 54 ms |
| Edição aleatória | **2,9 µs** | 5,0 µs | 11 µs | ❌ 6,5 ms (máx 32 ms) |
| Edição alternando 10%↔90% | 750 ns | **333 ns** | 3,2 µs | 4,5 ms |
| 1 tecla com 1.000 cursores | 945 µs | **571 µs** | ❌ 9,9 ms | ❌ 11,3 ms |
| Linha → byte | **500 ns** | 666 ns | 8,4 µs | 1,3 µs |
| Byte → UTF-16 (absoluto) | **250 ns** | 292 ns | 3,3 µs | ❌ 28 ms |
| UTF-16 → byte (absoluto) | **791 ns** | 1,2 µs | 4,8 µs | ❌ 207 ms |
| Ler viewport de 60 linhas | **4,8 µs** | 5,6 µs | 3,8 µs | 6,7 µs |

❌ = ultrapassa o orçamento de 8,3 ms por quadro (ou o consome de forma relevante, no caso da edição aleatória).

No documento de 1 MiB (tamanho de um arquivo de código grande), todas as quatro estruturas ficam dentro do orçamento em quase tudo. A exceção é o gap buffer: digitar com snapshot tem máximo de 14 ms, e UTF-16 → byte custa 2 ms. A diferença entre as estruturas só aparece com documentos grandes, muitas edições ou muitos cursores — exatamente os casos que o `AGENT.md` pede para testar.

## 4. Análise

**Por que o gap buffer foi descartado.** Ele é o mais rápido para digitar no mesmo lugar, mas qualquer snapshot é uma cópia do documento inteiro: O(n). Num editor em que o parser e o LSP precisam de uma versão estável do texto a cada edição, isso é fatal em arquivos grandes. Também não tem índice UTF-16; criar um exigiria uma árvore de somas parciais, e aí ele já teria a complexidade de uma rope sem as vantagens.

**Por que o piece table foi descartado.** Com metadados bem feitos (índices por buffer de origem), ele é competitivo em quase tudo. O ponto fraco é encontrar uma posição: O(quantidade de peças). Com 1.000 cursores, cada tecla cria 1.000 peças novas e o custo cresce rápido. A correção conhecida é guardar as peças numa árvore balanceada (o "piece tree" do VS Code). Isso daria O(log n), mas significa construir e manter uma árvore própria — o mesmo trabalho de uma rope, sem uma biblioteca pronta e testada em Rust. Ele também tem um custo escondido: quando um snapshot ainda está vivo, a próxima edição copia o buffer de texto adicionado (o máximo de 139 µs no cenário com snapshot).

**Rope: crop versus ropey.** As duas são adequadas. O `crop` é melhor na maioria dos cenários:

- indexa por **byte**, a mesma unidade do Tree-sitter e do Rust, sem conversão para caractere em cada operação;
- carrega 2× mais rápido e usa menos memória (1,05× versus 1,14× o tamanho do texto);
- digitação e snapshot 2–3× mais rápidos.

O `ropey` foi melhor nas edições alternadas e na tecla com 1.000 cursores. Nos dois casos, porém, ambos ficam muito abaixo de 1 ms.

**Snapshot nas ropes.** Nas duas ropes o snapshot é um `clone()` que só incrementa um contador de referência: O(1), na casa de centenas de nanossegundos. Isso confirma o argumento principal da avaliação de viabilidade: parser, LSP e busca podem receber uma versão imutável do documento a cada tecla, sem lock e sem cópia.

## 5. Recomendação

1. **Estrutura: rope.** Aprovar D4 com rope.
2. **Implementação inicial: `crop`.**
3. **Encapsular a dependência.** O núcleo expõe um tipo `Document` do próprio Orka (nome a definir no ADR). Nenhum outro módulo importa `crop` diretamente. Se o `crop` deixar de ser mantido ou se mostrar inadequado, a troca fica restrita a um módulo.

### Trade-offs e riscos

| Risco | Avaliação | Mitigação |
| --- | --- | --- |
| Manutenção do `crop` | Projeto de um mantenedor principal, versão 0.x. O `ropey` tem o mesmo perfil, com a 2.0 em desenvolvimento. | Encapsulamento (item 3); o `ropey` é um substituto já validado por esta PoC. |
| Licença | MIT nas duas. Atende à D18. | — |
| Dependências transitivas | O `crop` tem uma única dependência obrigatória, `str_indices` (MIT OR Apache-2.0). `serde` e `unicode-segmentation` são opcionais. | Auditoria formal na adoção (Agente 8). |

## 6. Limitações desta PoC

- **Uma execução, sem isolamento de CPU.** Houve variação entre execuções: digitar com `crop` em 1 MiB mediu 125 ns numa execução e 42 ns em outra. As conclusões dependem de diferenças de ordem de grandeza, não de nanossegundos. O relógio do M1 tem resolução de cerca de 42 ns: valores "0 ns" e "42 ns" significam "abaixo da resolução".
- **As linhas de base são ingênuas por definição.** Um piece tree de produção resolveria o problema dos cursores. A conclusão é que, para chegar lá, teríamos de escrever o equivalente a uma rope.
- **A leitura concorrente não foi medida.** Medimos o custo de *criar* o snapshot, não o de ler dele em outra thread enquanto o documento é editado. Isso entra na PoC-4 (Tree-sitter sobre snapshots).
- **Desfazer/refazer não foi medido.** Com ropes persistentes, guardar versões antigas é barato, porque elas compartilham estrutura. O desenho do histórico fica para o ADR do núcleo.
- **Só `\n` conta como quebra de linha.** O tratamento de CRLF, de `\r` sozinho e das quebras Unicode fica para o design do núcleo; o `crop` trata `\r\n` nas iterações por linha.
- **Grafemas não foram testados.** O movimento do cursor por grafema (emoji com ZWJ, bandeiras) é responsabilidade do modelo de cursor. O `crop` tem suporte opcional a grafemas, ainda não avaliado.

## 7. Próximos passos

1. O fundador aprova (ou não) a recomendação da seção 5.
2. Se aprovada: ADR `docs/decisions/0001-text-storage.md`, registrando rope + `crop` + encapsulamento.
3. A PoC-2 (fronteira Rust/Swift) usa `crop` como armazenamento.
