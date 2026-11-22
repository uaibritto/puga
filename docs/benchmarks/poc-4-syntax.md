# PoC-4 — Tree-sitter e parsing incremental

- **Agente:** Engenheiro de Linguagem (4). Revisão de metodologia e números pendente: Engenheiro de Desempenho (5).
- **Data:** 2026-11-21
- **Status:** CONCLUÍDA — medições feitas, aguardando revisão e decisões do fundador. **Não é aprovação para produção.**
- **Decisões relacionadas:** D7 (Tree-sitter com gramáticas embutidas), D9 (sem gramáticas dinâmicas), D18 (licenças); ADR 0001 (snapshots da rope), ADR 0002 (trabalho pesado fora do caminho crítico, resultados por revisão), ADR 0003 R4 (estilos sem "piscar").
- **Código:** `poc/syntax/` (descartável). Medido no commit `c813410`.
- **Resultados brutos:** [poc-4-syntax-raw-results.md](poc-4-syntax-raw-results.md) e [poc-4-final-raw/](poc-4-final-raw/). Exploratórios: [poc-4-syntax-exploratory-results.md](poc-4-syntax-exploratory-results.md).

## Resumo

**O mecanismo funciona.** Parsing incremental em segundo plano a partir de snapshots da rope, destaque só do viewport, estilos antigos deslocados até o resultado novo chegar e descarte de revisões antigas: tudo foi implementado e testado nas quatro gramáticas. O custo na thread principal é de microssegundos e o viewport nunca perdeu as cores por causa do mecanismo.

**O orçamento de um quadro só é cumprido em parte:**

- **Atende** (p99 < 8,3 ms, arquivo de 1 MiB): digitar com fechamento automático de pares e colar blocos, em Rust, TypeScript e Swift; digitar numa linha de 100 mil caracteres.
- **Não atende:**
  - **Markdown:** p99 de ~19 ms em todos os cenários;
  - **apagar delimitadores** de código existente: p99 de 73 a 238 ms nas linguagens de programação;
  - **Rust sem pares automáticos:** p99 de 56 ms, porque abrir `"` deixa a string aberta até a próxima aspa.

**Arquivos grandes são o problema principal.** O reparse incremental do Tree-sitter cresce com o número de itens no nível superior do arquivo, e a árvore ocupa ~42 vezes o tamanho do texto:

| Rust | Parse inicial | Memória da árvore | Edição → estilos |
| --- | --- | --- | --- |
| 1 MiB | 0,1 s | 43 MiB | p50 2,7 ms |
| 10 MiB | 1 s | 423 MiB | p50 42 ms |
| 100 MiB | 12,6 s | 4,2 GB | ~3,5 s por tecla, com o Mac em pressão de memória |

**Recomendação para a D7:** manter o Tree-sitter, com quatro condições:

1. um modo para arquivos grandes, com limite e alternativa a decidir;
2. fechamento automático de pares;
3. a política de cancelamento anti-inanição;
4. uma decisão específica sobre o Markdown.

## 1. Pergunta

O parsing incremental em segundo plano, a partir de um snapshot da rope `crop`, entrega destaque de sintaxe correto e sem "piscar" dentro de um quadro (8,3 ms) para edições típicas, sem custo perceptível na thread principal?

## 2. O que foi feito

### Arquitetura da PoC

```text
thread principal                                  thread do parser (QoS user-initiated)
─────────────────                                 ──────────────────────────────────────
editar rope (crop) ──► snapshot (clone O(1)) ──┐
registrar edição (StyleView)                   ├─ canal mpsc ─► coalescer pedidos pendentes
gravar revisão mais recente (AtomicU64) ───────┘                Tree::edit em todas as árvores
                                                                reparse incremental lendo a rope em pedaços
a cada quadro: try_recv (nunca espera)  ◄── canal mpsc ──        (cancelável se superado)
  aceita só revisão > exibida                                    injeções só nas regiões alteradas
  spans exibidos = resultado deslocado                           consulta de destaque limitada ao viewport
  pelas edições pendentes                                        → HighlightResult { revisão, viewport, spans }
```

- **Leitura do snapshot** (`text.rs`): o `parse_with_options` recebe pedaços da rope, sem copiar o documento. O custo é igual ao de um `&str` contíguo (46,1 ms contra 47,3 ms no reparse de 10 MiB).
- **Destaque** (`syntax.rs`): usa `QueryCursor` com `set_byte_range(viewport)` sobre a árvore incremental. A precedência é a mesma do `tree-sitter-highlight` 0.27: o nó interno vence, e para o mesmo nó vence o padrão posterior.
  - O `tree-sitter-highlight` **não foi usado**: ele exige o texto inteiro contíguo e faz o parse do zero a cada chamada.
- **Injeções:** uma árvore por trecho (bloco de código, trecho inline do Markdown).
  - Cada trecho só é reparseado se foi tocado por uma edição.
  - A lista de trechos só é recalculada nas regiões alteradas (edições + `changed_ranges`).
  - O `Tree::edit` das árvores injetadas é preguiçoso: só é aplicado quando o trecho volta a ser usado.
- **Sem "piscar"** (`StyleView`): o último resultado aceito é deslocado pelas edições feitas depois dele.
  - Texto antes da edição não muda; texto depois é deslocado.
  - Texto digitado dentro de uma palavra herda o estilo dela.
- **Revisões:** a thread principal aceita um resultado só se a revisão dele for maior que a exibida.
- **Cancelamento:** o worker abandona um reparse quando chega uma revisão nova, sob a política padrão anti-inanição: só depois de 8 ms de trabalho e no máximo 2 vezes seguidas.
- **Formato dos spans** (`styles.rs`): triplas `u32` `[início relativo, comprimento, estilo]`, com cabeçalho de revisão e byte base. O início e o comprimento podem ir em bytes UTF-8 ou em unidades UTF-16.
- **Gramáticas** (todas compiladas no binário, D7/D9):
  - Rust: `tree-sitter-rust` 0.24.2;
  - TypeScript: `tree-sitter-typescript` 0.23.2, mais as consultas do `tree-sitter-javascript` 0.25.0, das quais as do TypeScript dependem;
  - Markdown: `tree-sitter-md` 0.5.4, gramáticas de bloco e inline;
  - Swift: `tree-sitter-swift` 0.7.4;
  - núcleo: `tree-sitter` 0.27.2.
- **Documentos de teste:** gerados repetindo um modelo realista de 2 a 3 KiB por linguagem, com acentos, CJK e emoji. O Markdown tem blocos Rust e Swift. A linha longa é um TypeScript "minificado" de 100 mil caracteres.

### Metodologia de medição

- **Harness próprio** (`cargo bench`), com cada operação cronometrada individualmente e p50, p95, p99 e máximo reportados.
- **"Edição → estilos":** vai do instante antes de editar a rope até o resultado com aquela revisão chegar à thread principal. Nas medições em sequência, cada edição espera o resultado da anterior.
- **Thread principal (C4.1):** editar a rope, criar o snapshot e enviar ao worker.
- **QoS:** a thread do harness roda como *user interactive*, como a thread principal de um app AppKit. O worker roda como *user initiated*.
- **Memória da árvore:** contada com um alocador C instrumentado (`tree_sitter::set_allocator` + `malloc_size`). A memória de sistema foi amostrada a cada 2 s por `run-final-bench.sh`, que interromperia a fase se a pressão ficasse crítica ou se a swap livre caísse abaixo de 256 MB.
- **Isolamento:** a PoC-5 ficou parada durante toda a medição. Três fases em processos separados: 1 MiB e linha longa, depois 10 MiB, depois 100 MiB.

### Validação de correção

| Teste | O que verifica | Resultado |
| --- | --- | --- |
| `differential.rs` — edições aleatórias | 1.500 edições × 3 sementes × 4 linguagens. Edições acumuladas, reparses cancelados no meio e retomados. A cada 10 edições, compara camada a camada com um parse do zero: tipo, intervalo e ERROR de cada nó, S-expression e destaque do documento inteiro | Passa |
| `differential.rs` — digitação realista | 40 linhas apagadas e redigitadas tecla a tecla, comparando com o parse do zero **a cada tecla**. Ao fim de cada linha, exige que as árvores voltem a ser iguais | Passa |
| `no_flicker.rs` | 400 quadros × 3 sementes × 4 linguagens. Todo byte fora do trecho editado mantém o estilo do quadro anterior até o resultado novo chegar | Passa |
| `concurrency.rs` | 2.000 edições sem pausa com o worker real em 1 MiB. Rejeição de revisões antigas. Cancelamento de reparse superado | Passa |
| Testes de unidade | Leitor de snapshot (saltos para o meio de caracteres multibyte), `InputEdit`, deslocamento de spans, UTF-16 | Passam |

`cargo test` passa em debug e release (19 testes); `cargo clippy --all-targets` não emite avisos.

## 3. Resultados por critério

Arquivos de 1 MiB, salvo indicação. Os valores completos, com p50, p95, p99, máximo e número de amostras, estão nos resultados brutos.

### C4.1 — Custo na thread principal por edição (meta: p99 abaixo de ~10 µs)

| Situação | p50 | p95 | p99 | máx |
| --- | --- | --- | --- | --- |
| 1 MiB, em sequência, 4 linguagens × 4 cenários | 0,8–3,8 µs | 1,7–7,9 µs | **3,0–11,6 µs** | 4–92 µs |
| Linha de 100 mil caracteres | 0,8–1,0 µs | 1,7–3,5 µs | 3,0–5,6 µs | até 12,8 µs |
| 1 MiB, uma tecla a cada 2 ms, worker ativo | 1,3 µs | 2,2 µs | 4,5 µs | 12,5 µs |
| 1 MiB, uma tecla a cada 30 ms, worker ativo | 8,8 µs | 17,3 µs | **23,3 µs** | 38,5 µs |
| 10 MiB, em sequência | 3,9–8,0 µs | 7,2–11,8 µs | **10,5–22,4 µs** | até 168 µs |
| 100 MiB, uma tecla a cada 30 ms (sob pressão de memória) | 6,3 µs | 18,9 µs | **688 µs** | 773 µs |

**Avaliação: aprovado parcialmente.**
- Não há lock nem espera no caminho da tecla; o pior valor de 1 MiB equivale a ~0,3% de um quadro.
- A meta numérica estrita de ~10 µs de p99 é **cumprida** em 1 MiB com edições em sequência e com digitação rápida.
- **Não é cumprida** em três situações: no ritmo humano (30 ms), com 23 µs de p99; em 10 MiB, com até 22 µs; e em 100 MiB, com até 688 µs.
- Hipótese não verificada para o ritmo humano: a thread "acorda fria" entre teclas (caches e frequência da CPU).

### C4.2 — Edição → estilos novos, 1 MiB (meta: p99 abaixo de 8,3 ms)

| Linguagem | Digitar com pares automáticos | Digitar sem pares | Apagar (backspace) sobre código existente | Colar bloco de 10 linhas / desfazer |
| --- | --- | --- | --- | --- |
| Rust | ✅ p95 4,2 · p99 **4,7 ms** | ❌ p95 47,9 · p99 **55,9 ms** | ❌ p95 12,5 · p99 **72,9 ms** | ✅ p95 3,3 · p99 **3,9 ms** |
| TypeScript | ✅ p95 3,0 · p99 **3,9 ms** (máx 26 ms) | ✅ p95 3,1 · p99 **4,1 ms** | ❌ p95 210 · p99 **222 ms** | ✅ p95 1,7 · p99 **1,8 ms** |
| Markdown | ❌ p95 9,9 · p99 **18,6 ms** | ❌ p95 9,8 · p99 **18,9 ms** | ❌ p95 14,2 · p99 **19,2 ms** | ❌ p95 10,0 · p99 **19,1 ms** |
| Swift | ✅ p95 1,9 · p99 **2,0 ms** | ✅ p95 1,9 · p99 **2,4 ms** | ❌ p95 38,1 · p99 **238 ms** | ✅ p95 1,3 · p99 **1,4 ms** |

A mediana fica entre 1,5 e 3,2 ms em todos os casos, exceto o backspace no Markdown (6,8 ms). A latência é quase toda reparse; a consulta do viewport custa 0,15 a 0,26 ms.

**Avaliação: aprovado parcialmente.**
- **Aprovado:** digitação e colagem em Rust, TypeScript e Swift, desde que o editor feche pares automaticamente.
- **Reprovado:**
  - **Markdown:** a gramática de blocos leva 2,3 ms de p50 e 16 ms de p99 no reparse de 1 MiB, com picos de até 142 ms;
  - **backspace sobre código existente**, nas três linguagens de programação. Apagar `)`, `]` ou parte de uma palavra-chave dispara uma recuperação de erro que reparseia o resto do arquivo (100–340 ms nos piores casos);
  - **Rust sem pares automáticos:** a tecla que abre `"` custa ~50 ms, porque a string fica aberta até a próxima aspa do arquivo.
- Nesses casos a tela não pisca: mostra os estilos antigos deslocados durante esse tempo (C4.6).

### C4.3 — Documentos grandes e linha longa (sem meta fixa)

| Documento | Cenário | p50 | p95 | p99 | máx |
| --- | --- | --- | --- | --- | --- |
| Linha de 100 mil caracteres | digitar com pares | 4,0 ms | 4,9 ms | 5,9 ms | 36 ms |
| Linha de 100 mil caracteres | digitar sem pares | 4,4 ms | 6,2 ms | 8,8 ms | 9,7 ms |
| Linha de 100 mil caracteres | apagar | 4,3 ms | 7,2 ms | 8,9 ms | 49 ms |
| Linha de 100 mil caracteres | rolar na horizontal (janela de 8 KiB) | 1,6 ms | 1,7 ms | 1,8 ms | 1,9 ms |
| Rust 10 MiB | digitar com pares | 41,7 ms | 52,6 ms | 81,1 ms | 91 ms |
| Rust 10 MiB | colar bloco | 40,9 ms | 45,7 ms | 77,6 ms | 92 ms |
| Rust 10 MiB | apagar | 45,1 ms | 146 ms | 767 ms | 1.125 ms |
| Rust 10 MiB | rolar (só consulta) | 0,21 ms | 0,26 ms | 0,29 ms | 0,30 ms |
| Rust 100 MiB (2 amostras por cenário) | digitar / colar / apagar | 3,3–3,6 s | — | — | — |
| Rust 100 MiB | abrir `/*` e desfazer | 3,8 s / 13,8 s | — | — | — |
| Rust 100 MiB | rolar (só consulta) | 0,28 ms | 0,49 ms | 1,8 ms | 4,3 ms |

**Avaliação: medido (sem meta).**
- **Linha longa:** viável, perto do limite (p99 entre 5,9 e 8,9 ms).
- **10 MiB:** cada tecla leva ~40 ms até os estilos, ou seja, ~5 quadros de atraso. Funciona, mas sem margem.
- **100 MiB:** inviável no Mac de referência com a arquitetura atual. O reparse é O(itens no nível superior): o perfil (`sample`) aponta `ts_parser_parse`, `ts_subtree_summarize_children`, `reusable_node_advance` e `ts_subtree_compress`, dentro do Tree-sitter. Em 100 MiB isso se soma à paginação de memória (2,2–2,4 s de reparse por tecla).
- A **rolagem** continua barata em qualquer tamanho, porque a consulta é limitada ao viewport.
- **Digitação contínua em 100 MiB** (uma tecla a cada 30 ms): mesmo com a política padrão, só 4 resultados para 150 teclas, com p50 de 8,2 s até os estilos aparecerem.

### C4.4 — Parse inicial e memória da árvore

| Documento | p50 | p95 / máx | Memória da árvore | × o texto |
| --- | --- | --- | --- | --- |
| Rust 1 MiB | 106 ms | 176 ms | 42,6 MiB | 42,6× |
| TypeScript 1 MiB | 98 ms | 99 ms | 37,0 MiB | 36,9× |
| Markdown 1 MiB (15.792 trechos injetados) | 568 ms | 606 ms | 114,3 MiB | 114,3× |
| Swift 1 MiB | 180 ms | 195 ms | 43,8 MiB | 43,7× |
| TypeScript, linha de 100 mil caracteres | 16 ms | 18 ms | 7,0 MiB | 73,0× |
| Rust 10 MiB | 1,03 s | 1,28 s | 423 MiB | 42,3× |
| Rust 100 MiB (1 amostra) | 12,6 s | — | **4.206 MiB** | 42,1× |

Além do parse, cada linguagem tem um custo único por processo para compilar a consulta de destaque: Rust 27 ms, TypeScript 24 ms, Markdown 4 + 2 ms e **Swift 163 ms**.

**Avaliação: medido.**
- Até 1 MiB, o parse inicial cabe em ~0,1–0,2 s, exceto o Markdown (0,57 s).
- O fator de memória de ~40× é **o achado de maior risco**: num Mac de 8 GB, 100 MiB de código exigem ~4,2 GB só de árvore. A fase de 100 MiB levou o sistema a pressão de memória "aviso", a swap subiu ~1,4 GB e o macOS ampliou o arquivo de swap de 3 para 4 GB.
- O Markdown ocupa 114× o texto: são milhares de árvores pequenas, uma por parágrafo.

### C4.5 — Correção do incremental

| Linguagem | Edições aleatórias (3 × 1.500): comparações divergentes | Digitação tecla a tecla: teclas divergentes | Divergências com código válido |
| --- | --- | --- | --- |
| Rust | 0 / 450 | 0 / 1.071 | 0 |
| TypeScript | 0 / 450 | 1 / 1.448 | 0 |
| Markdown (+ Rust e Swift injetados) | 27 / 450 | 0 / 689 | 0 |
| Swift | 7 / 450 | 0 / 1.014 | 0 |

**Avaliação: aprovado, com uma ressalva documentada.**
- **Código válido:** a árvore incremental é **sempre** idêntica ao parse do zero, incluindo posições e as camadas injetadas.
- **Código com erro:** a recuperação de erro do Tree-sitter depende do histórico de edições. Com ERROR nas duas árvores, a incremental pode diferir do parse do zero. Isso afeta a cor do trecho quebrado. Quando o erro é corrigido, as árvores voltam a ser iguais, e o teste exige isso ao fim de cada linha redigitada.
  - Testei se o cancelamento era a causa: rodando sem cancelamentos, as divergências são as mesmas.
- **Trechos inline do Markdown:** o modo incremental diverge mesmo **sem** erro, por causa do scanner externo de delimitadores dessa gramática. Por isso esses trechos são sempre parseados do zero (são pequenos, um parágrafo).
- **Trecho injetado cujos limites mudaram:** reaproveitar a árvore antiga divergiu, então nesse caso o parse é feito do zero.

### C4.6 — Sem "piscar"

- 1.200 quadros por linguagem, cada um desenhado **antes** do resultado novo chegar: **0 quadros** em que o mecanismo apagou estilos existentes. Todo byte fora do trecho editado manteve exatamente o estilo anterior.
- Quando o resultado novo chega, 2,8–6,0% dos bytes do viewport mudam de estilo (o texto digitado ganha cor ou o destaque é corrigido).
- No teste de concorrência (2.000 edições sem pausa), 0 quadros sem estilo nas quatro linguagens.
- **Fora do mecanismo:** um `/*` sem fechamento no Rust faz a **gramática** devolver zero spans para o resto do arquivo. Isso apareceu em 42 resultados de uma das sementes. É uma escolha de recuperação de erro da gramática, não um "piscar" da PoC, mas o usuário veria o arquivo perder as cores até fechar o comentário.

**Avaliação: aprovado.**

### C4.7 — Concorrência

- A thread principal usa só um canal `mpsc` e um `AtomicU64`, sem nenhum `Mutex` compartilhado. O envio mais lento no teste de 2.000 edições sem pausa ficou entre 3,6 e 8,7 µs, conforme a linguagem.
- Resultados de revisões antigas nunca foram aplicados: as revisões exibidas foram estritamente crescentes, com teste dedicado de rejeição.
- Um reparse superado é cancelado e o resultado dele nunca aparece. No teste, colei 4 MiB e desfiz em seguida: a revisão da colagem não foi exibida e houve 1 cancelamento.
- **Achado — inanição:** cancelar o reparse a cada edição nova faz o worker **nunca terminar** quando as teclas chegam mais rápido que um reparse.

| Ritmo de digitação | Política | Resultados | Cancelados | Tecla → estilos (p50 / p99) |
| --- | --- | --- | --- | --- |
| 1 MiB, uma tecla a cada 2 ms | cancelar sempre | 2 | 992 | 1,0 s / 2,0 s |
| 1 MiB, uma tecla a cada 2 ms | anti-inanição (padrão) | 532 | 43 | 6 ms / 102 ms |
| 10 MiB, uma tecla a cada 30 ms | cancelar sempre | 2 | 148 | 2,3 s / 4,5 s |
| 10 MiB, uma tecla a cada 30 ms | anti-inanição (padrão) | 45 | 87 | 100 ms / 291 ms |

Com "cancelar sempre", as edições pendentes também se acumulam, e deslocar os spans de cada quadro passa a custar 252 µs de p50, contra 2,6 µs na política padrão.

**Avaliação: aprovado, com a política anti-inanição.**

### C4.8 — Licenças e código nativo

| Crate | Licença | Código C gerado | Scanner externo | `.a` compilado* | Observações |
| --- | --- | --- | --- | --- | --- |
| `tree-sitter` 0.27.2 | MIT (ICU/Unicode nos cabeçalhos UTF) | núcleo ~0,6 MB de C | — | 1,1 MiB | Traz código de suporte a Wasm, que não compilamos (feature `wasm` desligada) |
| `tree-sitter-rust` 0.24.2 | MIT | `parser.c` 6,5 MB (206 mil linhas) | `scanner.c` 403 linhas | 1,2 MiB | — |
| `tree-sitter-typescript` 0.23.2 | MIT | 8,7 MB (TS) + 8,8 MB (TSX) | `scanner.h` 347 linhas | 3,0 MiB | **Sem arquivo LICENSE no crate**. Compila também a gramática **TSX**, sem uso |
| `tree-sitter-javascript` 0.25.0 | MIT | 2,9 MB | 364 linhas | 0,5 MiB | Necessário só pelas consultas de destaque do TypeScript |
| `tree-sitter-md` 0.5.4 | MIT | 2,1 MB (bloco) + 2,3 MB (inline) | 1.684 + 397 linhas | 1,0 MiB | **Sem arquivo LICENSE no crate**. O scanner de 1.684 linhas é o maior código escrito à mão do conjunto |
| `tree-sitter-swift` 0.7.4 | MIT | **23,1 MB** (694 mil linhas) | 1.119 linhas | 4,2 MiB | Traz uma pasta `node_modules` (16 KiB, só arquivos de licença). A consulta leva 163 ms para compilar |

\* As bibliotecas estáticas incluem informação de depuração. O binário de exemplo com todas as gramáticas, sem símbolos (`strip`), tem 9,2 MiB.

- **Build:** os `build.rs` só compilam C com o crate `cc`. Nenhum acessa a rede nem executa outros programas.
- **Licenças:** todas as dependências de execução são MIT, MIT/Apache-2.0 ou Unlicense/MIT. Nas de build aparecem também Zlib (`foldhash`) e Unicode-3.0 (`unicode-ident`), ambas permissivas. A D18 é cumprida.
- **Para a revisão de segurança:** ~54 MB de C gerado (incluindo a gramática TSX sem uso) e ~4 mil linhas de scanners escritos à mão rodam no processo do app, sobre conteúdo não confiável (os arquivos abertos). Os scanners são o ponto a revisar e a testar com fuzzing.

**Avaliação: concluído;** os achados vão para o Engenheiro de Segurança.

### C4.9 — Cobertura das gramáticas

As quatro gramáticas passam em C4.5 (com a ressalva de recuperação de erro) e em C4.6. Em C4.2, Rust, TypeScript e Swift passam nos cenários de digitação com pares automáticos e de colagem; **o Markdown não passa** (p99 de ~19 ms).

**Avaliação: aprovado parcialmente.**

### Quadro-resumo

| Critério | Avaliação |
| --- | --- |
| C4.1 Thread principal | ⚠️ Parcial: p99 ≤ 11,6 µs em 1 MiB em sequência; 23 µs no ritmo humano; 22 µs em 10 MiB; 688 µs em 100 MiB |
| C4.2 Edição → estilos, 1 MiB | ⚠️ Parcial: passa em Rust, TypeScript e Swift com pares automáticos e na colagem; reprova no Markdown, no backspace sobre delimitadores e no Rust sem pares |
| C4.3 10 MiB, 100 MiB e linha longa | 📏 Medido: linha longa viável; 10 MiB lento (~40 ms); 100 MiB inviável (segundos por tecla) |
| C4.4 Parse inicial e memória | 📏 Medido: ~40× o texto; 100 MiB de Rust = 4,2 GB e 12,6 s |
| C4.5 Correção | ✅ Aprovado (código válido sempre igual; divergência só em código com erro, que converge) |
| C4.6 Sem piscar | ✅ Aprovado |
| C4.7 Concorrência | ✅ Aprovado (com a política anti-inanição) |
| C4.8 Licenças e código C | ✅ Concluído, com achados para a segurança |
| C4.9 Cobertura | ⚠️ Parcial (Markdown reprova em C4.2) |

## 4. Análise

**Onde está o tempo.** Em edições típicas, ~85% da latência é o reparse dentro do Tree-sitter, e esse reparse é O(itens no nível superior) do arquivo. O resto é pequeno:
- a consulta do viewport custa ~0,2 ms;
- as injeções do Markdown, ~0,4 ms;
- a thread principal, microssegundos.

O leitor de snapshot custa o mesmo que um `&str` contíguo, então o ADR 0001 se sustenta: snapshot por clone e leitura em pedaços não têm custo extra mensurável.

**Recuperação de erro é o custo dominante no pior caso.** As edições que estouram o orçamento quebram a estrutura do código (apagar `)`, abrir `"` sem par). Nesses casos o Tree-sitter reparseia o resto do arquivo. Em 1 MiB isso custa 50–340 ms. O mecanismo de estilos deslocados esconde esse tempo: a tela não pisca, mas fica com cores antigas por até ~0,3 s.

**Markdown é outro perfil.** A gramática de blocos é mais lenta no reparse, e o documento vira milhares de árvores injetadas. Duas otimizações feitas durante a PoC foram necessárias para chegar ao resultado atual:
- **injeções limitadas às regiões alteradas:** o recálculo por tecla caiu de 52 ms para 0,4 ms;
- **`Tree::edit` preguiçoso nas árvores injetadas:** a preparação por tecla caiu de 5,7 ms para 26 µs.

Mesmo assim, o p99 fica em ~19 ms.

**Memória.** ~40 bytes de árvore por byte de texto é inerente ao formato de árvore do Tree-sitter, com nós até para pontuação. É aceitável até alguns MiB. Num Mac de 8 GB, deixa de ser a partir de algumas dezenas de MiB.

**Cancelamento.** Cancelar parece sempre bom, mas sem proteção vira inanição. A política padrão resolve até 10 MiB. Em 100 MiB, nenhuma política resolve, porque um único reparse já dura segundos.

## 5. Limitações desta PoC

- **Documentos sintéticos:** um modelo repetido, com muitos itens pequenos no nível superior. Arquivos reais com poucos itens grandes podem reparsear mais rápido. Vale repetir com arquivos reais de projetos abertos antes do design final.
- **100 MiB:** só 1 ou 2 amostras por cenário, com o sistema em pressão de memória e outros apps abertos. Esses números mostram ordem de grandeza, não latência estável.
- **Um único Mac,** com outros apps abertos (navegador, Claude, VS Code). A PoC-5 ficou parada.
- **Sem integração com AppKit:** "sem piscar" foi verificado sobre os spans, não na tela. O R4 (composição do método de entrada) não foi testado.
- **Destaque sem variáveis locais:** predicados como `#is-not? local` do JavaScript são ignorados.
- **Injeções só a partir do Markdown;** as injeções do Rust, como o corpo de macros, ficaram de fora.
- **Precedência do destaque:** reproduz a regra do `tree-sitter-highlight`, mas não foi comparada com ele cenário a cenário.
- **Alcance do teste de C4.6:** ele cobre o deslocamento e a substituição dos estilos. Não mede o tempo que a tela passa com estilos desatualizados; esse tempo é a própria latência de C4.2 e C4.3.

## 6. Recomendação

### Para a D7 (Tree-sitter com gramáticas embutidas)

**Manter o Tree-sitter** como mecanismo de destaque, com estas condições:

1. **Modo para arquivos grandes** (decisão do fundador). Acima de um limite (sugestão: entre 8 e 16 MiB, ou por número de itens no nível superior), não manter a árvore completa. Alternativas:
   - destaque léxico simples;
   - parse só de uma janela em volta do viewport;
   - sem destaque.
2. **Fechamento automático de pares** ligado por padrão. Ele tira do caminho comum o pior caso do Rust (abrir `"`).
3. **Política de cancelamento anti-inanição** como padrão do worker.
4. **Consultas de destaque compiladas fora da thread principal,** na primeira abertura de cada linguagem: a do Swift custa 163 ms.
5. **Markdown:** aceitar ~10 ms de p95 e ~19 ms de p99, ou investigar outra abordagem antes do produto.
6. **Gramáticas:**
   - incluir no repositório os textos de licença que faltam (TypeScript, Markdown);
   - registrar o custo da gramática TSX, que vem junto sem uso;
   - priorizar fuzzing dos scanners na revisão de segurança.

Nenhum ADR aprovado precisa mudar: ADR 0001, 0002 e 0003 se sustentam. Os limites acima são decisões novas e ficam para o fundador.

### Para o formato de estilos (insumo do contrato do R4, não a decisão)

- **Um vetor `u32` por viewport,** com triplas `[início, comprimento, categoria]`, mais revisão e byte base: 12 bytes por span, ~4,5 KB para 60 linhas, cerca de 400 spans. Atende à regra do ADR 0002 (dados de alto volume empacotados).
- **Offsets em UTF-16,** relativos ao início do viewport, porque é a unidade do Core Text e do `NSAttributedString`. A conversão custa ~2 µs por viewport e deve ser feita **no worker**, fora da thread principal. Com bytes UTF-8 o empacotamento custa 0,5 µs, mas a conversão iria para o lado Swift.
- **Categorias de estilo** como `u8` estável (20 categorias na PoC). A tabela de categoria para cor fica no tema, do lado Swift.
- **Deslocamento pelas edições pendentes** na thread principal: custa 2–8 µs por quadro com a política padrão e é o que garante o R4 sem "piscar".

## 7. Decisões pendentes para o fundador

1. **Arquivos grandes:** qual limite usar e o que fazer acima dele (destaque léxico, parse por janela ou sem destaque). Os 100 MiB de Rust custam 4,2 GB e segundos por tecla.
2. **Fechamento automático de pares** ligado por padrão? É ele que coloca a digitação em Rust dentro do orçamento.
3. **Markdown:** aceitar o p99 de ~19 ms ou investigar antes?
4. **Edições que quebram a estrutura** (50–340 ms em 1 MiB): aceitar as cores antigas deslocadas durante esse tempo, ou investigar mitigação, como limitar o reparse a uma região?
5. **Divergência em código com erro (C4.5):** aceitar, ou exigir um reparse completo em segundo plano quando o usuário para de digitar, para garantir a convergência?
6. **Unidade dos offsets no contrato de estilos:** UTF-16 (recomendado) ou UTF-8. Isso entra na consolidação com a PoC-5.
7. **Meta de C4.1 no ritmo humano:** o p99 de 23 µs (~0,3% do quadro) é aceitável, ou a meta de ~10 µs vale também com o worker ativo?

## 8. Próximos passos

- Revisão de metodologia e números pelo Engenheiro de Desempenho (plano, seção 7).
- Repetir C4.2 e C4.3 com arquivos reais grandes, além dos sintéticos.
- Achados de C4.8 para o Engenheiro de Segurança: scanners em C, fuzzing, licenças.
- Consolidação do contrato de estilos e revisões com a PoC-5 (Engenheiro de Produto).
