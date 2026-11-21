> Parecer produzido por um revisor independente no papel de Engenheiro de Desempenho, em contexto separado da implementação, com acesso somente de leitura. Texto transcrito sem edições. Nenhum artefato existente da PoC-4 foi alterado em razão dele.

# Parecer de desempenho: revisão independente da PoC-4 (Tree-sitter e parsing incremental)

## 1. Cabeçalho

- **Papel:** Engenheiro Principal de Desempenho (Agente 5), conforme `AGENT.md`.
- **Data:** 2026-11-21.
- **Material revisado:**
  - Branch `claude/poc-4-syntax-3d46c8`, HEAD `1d4d4cf`.
  - Código medido: `c813410`. Conferi com `git diff --stat c813410 1d4d4cf`: entre os dois commits só mudaram `docs/` e `coordination/`, então o código medido é o mesmo do HEAD.
  - Código lido: `poc/syntax/src/*`, `tests/*`, `benches/syntax_benchmarks.rs`, `examples/*` e `run-final-bench.sh`.
  - Documentos lidos: o relatório `docs/benchmarks/poc-4-syntax.md`; os resultados brutos `poc-4-syntax-raw-results.md` e `poc-4-final-raw/*` (`.md`, `-memoria.tsv`, `-time.txt`, `testes-release.txt`); os exploratórios; os ADRs 0002 e 0003; o relatório da PoC-3; o registro `coordination/tasks/POC-4.md`; e o plano v2, seção 2.
- **Limites observados:**
  - Revisão só de leitura. Não modifiquei arquivos do repositório nem fiz commits.
  - Não rodei benchmarks, exemplos cronometrados nem `cargo test`, e não compilei nada.
  - Usei um único script Python, no scratchpad da sessão (fora do repositório). Ele reproduz o gerador determinístico de documentos (`generator.rs`) para descobrir **onde** fica o cursor do harness. Só gera texto; não mede tempo.
  - Não toquei na PoC-5.

## 2. Resumo executivo

1. **O mecanismo central funciona e o isolamento da thread principal está demonstrado.** O que foi validado:
   - parse incremental em segundo plano lendo o snapshot da rope;
   - consulta limitada ao viewport;
   - resultados versionados por revisão;
   - estilos antigos deslocados na thread principal enquanto o novo resultado não chega;
   - cancelamento com a política anti-inanição.

   Em ≤ 10 MiB, o custo por tecla na thread principal fica entre microssegundos e poucas dezenas deles. Os números do relatório batem com os brutos, com pequenos deslizes (§4, §5). O gerador determinístico torna o resultado reprodutível: o p99 do backspace em Rust 1 MiB foi 72,25 ms na rodada exploratória e 72,93 ms na final.

2. **O relatório subestima os piores casos.** Ele resume o pior caso de 1 MiB como "50–340 ms" (§4 do relatório). Os brutos (`poc-4-syntax-raw-results.md`, "Pior caso", Fase 1) mostram mais:
   - Markdown, abrir comentário HTML: **364 ms** (p50) para inserir e **572 ms** (p50; máx. 610 ms) para desfazer;
   - Rust, desfazer `/*`: **103 ms** em 1 MiB e **1,04 s** em 10 MiB.

   Nenhum desses números aparece no relatório.

3. **Parte dos veredictos de C4.2 se apoia em cenários pouco representativos.** O cursor do harness fica no meio do documento:
   - em **Rust 1 MiB**, ele cai no começo de um braço de `match` (`Some(fator) if fator > 0.0 => …`);
   - em **TypeScript 1 MiB**, cai dentro do corpo de uma classe (`salvar(item: T): void {`).

   Digitar `let valor_atual = …;` nessas posições é sintaticamente inválido. A "digitação típica" de Rust e TS foi, portanto, medida com a árvore em recuperação de erro. Além disso:
   - há uma única posição por documento;
   - as edições são sequenciais, sem fila;
   - o backspace apaga 400 bytes seguidos de código existente, um teste de estresse arbitrário.

   Os "aprovados" e os "reprovados" de C4.2 precisam ser medidos de novo antes de virarem metas.

4. **Memória: o fator de ~42× é confiável; o risco real é maior do que o relatado.**
   - O alocador instrumentado mede 4.206 MiB de árvore em 100 MiB. O kernel confirma: o *peak memory footprint* da fase é **4.739.753.792 bytes (4,4 GiB)** (`grande-100-time.txt`).
   - A tabela-resumo dos brutos usa o **pico de RSS** (2.572 MB), que no macOS não conta a memória comprimida e por isso subestima.
   - Na fase de 10 MiB, o footprint de pico foi **946.244.352 bytes (~902 MiB)**, cerca de **2,1× a árvore viva** (423 MiB). Isso é compatível com a árvore antiga e a nova coexistindo durante um reparse sem reaproveitamento. Hipótese forte, não verificada.
   - No fim da fase de 100 MiB o processo ainda tinha **2.392 MiB de RSS com 0 MiB de árvores vivas**, o que indica que a memória liberada não volta ao sistema.

5. **A arquitetura protege a latência de digitação, mas não a memória.** E a pressão de memória causada pela árvore volta para a thread principal: em 100 MiB, o p99 de C4.1 vai a **688 µs** e as edições isoladas custam de 24 a 166 µs (`grande-100.md`), porque até as páginas da rope são comprimidas ou paginadas. Um modo para arquivos grandes, com limite definido por **orçamento de memória**, é condição necessária, não opcional. O limite de 8–16 MiB sugerido no relatório me parece alto para o Mac de referência de 8 GB (§9, §11).

6. **Contrato de integração.** Concordo com UTF-16 na fronteira. **Discordo** de fazer a conversão no worker, como o relatório recomenda (§6). O deslocamento pelas edições pendentes acontece na thread principal, em bytes. Por isso a conversão deve ser feita **depois** do deslocamento, ao montar o quadro, por linha, junto com a leitura do texto da mesma revisão. Detalhes em §8.

7. **Parecer: aprovado com condições** para integrar a *arquitetura* (não o código descartável da PoC). As condições estão em §11 e §12. A decisão final é do fundador.

## 3. Avaliação da metodologia

### 3.1 Pontos fortes

- **Harness próprio**, com cada operação cronometrada individualmente e p50, p95, p99 e máximo reportados (`syntax_benchmarks.rs`, `Samples`).
- **QoS realista:** o harness roda como *user interactive* e o worker como *user initiated*.
- **Fases em processos separados**, com monitor de pressão e swap e `/usr/bin/time -l` (`run-final-bench.sh`).
- **Estado de memória impresso** no início de cada seção.
- **PoC-5 parada** durante a medição.
- **Documentos determinísticos:** dá para reproduzir os resultados.
- Os resultados exploratórios foram preservados e separados dos finais.
- O cenário de **ritmo fixo** (2 ms e 30 ms) é o mais próximo da experiência real e revelou a inanição. Foi um achado valioso.

### 3.2 Problemas e vieses

| # | Problema | Evidência | Efeito |
| --- | --- | --- | --- |
| M1 | **Posição de digitação sintaticamente inválida** em Rust e TS 1 MiB | `case()` em `syntax_benchmarks.rs` põe o cursor no início da linha em `text.len()/2`. Reconstruí os documentos: em Rust 1 MiB cai num braço de `match` (linha 22 do modelo); em TS, no corpo de uma classe. Em Swift (corpo de `for`) e em Rust 10 MiB (corpo de `for`, linha 31 do modelo) a posição é válida | A "edição típica" de Rust e TS ocorre com ERROR na árvore. A comparação entre 1 MiB e 10 MiB em Rust mistura tamanho com contexto sintático |
| M2 | **Uma única posição** de edição por documento | idem | O custo do reparse provavelmente depende da posição da edição (§5, G1). O meio do arquivo não é nem o melhor nem o pior caso. As 400 amostras são ~9 repetições da mesma linha no mesmo lugar: o p99 retrata 4 ou 5 teclas específicas, não uma distribuição de edições |
| M3 | **Medição sequencial** (cada edição espera o resultado da anterior) | `measure_edits` | Mede latência sem fila. Com fila (ritmo de 30 ms, Rust 1 MiB, sem pares), "tecla → estilos" vai a p50 10,45 ms, p95 120 ms e p99 150 ms (`raw-results`, "Digitação contínua"). Esse cenário de ritmo só existe sem pares automáticos e só para Rust |
| M4 | **Quantização do quadro** no cenário de ritmo, não explicada | `bench_typing_cadence` dorme até 8,33 ms entre consultas | O p50 de 10,45 ms ≈ reparse (~2,5 ms) + até 1 quadro de espera. É a métrica certa ("visível na tela"), mas difere da de C4.2 e o relatório não diz isso |
| M5 | **Backspace = 400 apagamentos seguidos** a partir do meio, atravessando `}` e `)` de código anterior | `EditKind::Backspace` | Depois da primeira chave apagada, o documento fica quebrado até o fim do cenário. O p95 e o p99 medem *quanto tempo do cenário* o arquivo passa quebrado, um valor arbitrário. O fenômeno (apagar um delimitador custa de 100 a 340 ms) é real; o percentil, não |
| M6 | **"Pior caso" depende do conteúdo do modelo** | Inserção na linha 2 (`bench_worst_case_edits`) | Em Rust, `"` na linha 2 cai numa posição de item, onde não pode haver string: vira ERROR local (2,4 ms), não pior caso. Em TS, o `/*` fecha no `*/` do próximo modelo (1,5 ms). Em Rust e Swift não existe `*/` no arquivo, então o comentário vai até o fim. Os "piores casos" não são comparáveis entre linguagens |
| M7 | **Orçamento de 6 s por cenário trunca as amostras** | `TIME_BUDGET_PER_SCENARIO` | TS backspace: 240 amostras. 10 MiB: de 63 a 149. 100 MiB: 2. Com n < 100, o "p99" é o 1º ou 2º maior valor. Com n = 2, a fórmula `round((n−1)·f)` faz o **"p50" impresso ser o máximo** |
| M8 | **Só os percentis são preservados** | Saída do harness | Não dá para saber se o máximo de ~130–140 ms do Markdown (presente nos 4 cenários) é a primeira edição depois do parse inicial ou um evento recorrente. Também não dá para avaliar autocorrelação |
| M9 | **Memória por RSS** na tabela-resumo | `raw-results`, "Resumo de memória por fase" | O RSS do macOS não inclui páginas comprimidas. O `time -l` imprime o *peak memory footprint*, que é a métrica correta, mas ele não é citado |
| M10 | **Pico transitório e retenção não medidos** | Footprint de 10 MiB ≈ 2,1× a árvore. RSS final de 2.392 MiB com 0 árvores vivas (`raw-results`, fim da Fase 3) | O "~42×" é o custo em regime. O custo de pico e o custo depois de fechar o arquivo não foram medidos |
| M11 | **Documentos sintéticos densos** | `generator.rs`: ~474 modelos por MiB em Rust (contei), cada um com cerca de 11 nós no nível superior (atributos e comentários são irmãos na gramática do Rust) | Esses arquivos têm muitos irmãos no nível superior: pessimista para código escrito à mão, realista para código gerado. A linha longa tem só 100 mil caracteres; um bundle minificado real chega a 1 MB numa linha |
| M12 | **Afirmações sem evidência bruta preservada** | Não encontrei saídas para: perfil `sample` (`ts_subtree_summarize_children`…); rope contra `&str` (46,1 contra 47,3 ms); "5,7 ms → 26 µs"; "sem cancelamento as divergências são as mesmas"; "100–340 ms nos piores casos" (que vem de `examples/spikes.rs`) | Plausíveis, mas não verificáveis pelo material |
| M13 | **Um só processo por fase, num Mac com outros apps abertos e pressão "aviso" antes da medição** | `raw-results`, "Estado da memória antes da medição" | Aceitável para 1 e 10 MiB, porque o workload determinístico domina a variância. Em 100 MiB, o próprio relatório reconhece que os números dão só ordem de grandeza |

**Conclusão sobre a metodologia:** adequada para validar o *mecanismo* e as *ordens de grandeza*. **Insuficiente** para fixar metas de C4.2 por linguagem ou para escolher o limite de arquivos grandes. Os testes T1–T5 da §10 corrigem isso a baixo custo.

## 4. Avaliação dos critérios de aceitação

Legenda: ✅ atendido · ⚠️ parcial · ❌ reprovado · 🔁 precisa ser revisto (critério ou metodologia).

| Critério | Relatório | Este parecer | Evidência e comentário |
| --- | --- | --- | --- |
| **C4.1** Thread principal, p99 < ~10 µs | Parcial | ⚠️ + 🔁 | Sequencial em 1 MiB: p99 de 4,0 a 11,6 µs. O relatório escreve "3,0–11,6", mas o 3,0 é da linha longa. Ritmo de 30 ms: **23,3 µs**. 10 MiB: até **22,4 µs**. 100 MiB: **688 µs** no ritmo de 30 ms (`raw-results`, Fases 1–3). Sem lock nem espera (`worker.rs`: `mpsc` + `AtomicU64`). A meta veio da PoC-3, medida com operações da rope num laço quente; a medição aqui inclui envio pelo canal e thread "fria". **A meta precisa ser revista**: proponho p99 ≤ 50 µs no ritmo humano, sem bloqueio. O caso de 100 MiB é efeito da pressão de memória da árvore, e isso é um risco de arquitetura, não do caminho da tecla |
| **C4.2** Edição → estilos, 1 MiB, p99 < 8,3 ms | Parcial | ⚠️ + 🔁 | **Robusto:** Markdown reprova nos 4 cenários (p95 ~10 ms, p99 ~19 ms); edições que quebram a estrutura reprovam, e de forma pior que a relatada (Markdown `<!--`: 364/572 ms; Rust, desfazer `/*`: 103 ms). **Frágil:** os "aprovados" de Rust e TS foram medidos em posição inválida (M1) e numa única posição (M2), sem fila (M3); o "reprovado" do backspace depende do tamanho arbitrário do cenário (M5). Swift é o único aprovado medido em posição válida (p99 2,0 ms com pares) |
| **C4.3** 100 MiB e linha longa | Medido | ✅ (com lacunas de relato) | Linha longa viável: p99 de 5,9 a 8,9 ms. 10 MiB: p50 ~41–45 ms. 100 MiB: 3,3–3,6 s por tecla (2 amostras, sob pressão). O relatório omite o pior caso de 10 MiB (desfazer `/*`: 1,04 s; `raw-results`, Fase 2) e a lacuna de **~1,2 s** em 100 MiB entre reparse (2.294 ms) e edição → estilos (3.527 ms). Essa lacuna não é explicada; o `WorkerTiming.tree_edit` existe mas não é impresso, e o *drop* da árvore antiga fica fora de `parse_host` |
| **C4.4** Parse inicial e memória | Medido | ✅ (com correções) | Os tempos conferem. A memória da árvore viva é confiável (o alocador instrumentado bate com o footprint do kernel). Faltam o pico transitório (~2×, M10) e a retenção depois de liberar. O parse de 100 MiB (12,6 s) é 1 amostra sob pressão |
| **C4.5** Correção do incremental (mesma S-expression) | Aprovado com ressalva | ⚠️ + 🔁 | Como está escrito, **não é atendido**: há divergências em Markdown (27/450), Swift (7/450) e TS (1/1.448) (`testes-release.txt`). O comportamento é inerente à recuperação de erro do Tree-sitter, então o **critério** precisa ser reescrito: igualdade em código válido, convergência ao corrigir e divergência limitada à região do erro. O oráculo atual é fraco (§8.1) |
| **C4.6** Viewport nunca sem estilo | Aprovado | ⚠️ | O **mecanismo** passa: 0 quadros sem estilo em 1.200 quadros por linguagem. Mas o critério visível ("nunca uma janela sem estilo") é **violado** quando a gramática devolve zero spans: Rust com `/*` sem fechamento, 42 resultados vazios (`testes-release.txt`, semente 2). O teste também não cobre mudança de viewport: rolagem durante um reparse, ou linhas que entram por baixo depois de apagar uma quebra de linha (§8.3) |
| **C4.7** Concorrência | Aprovado | ✅ (com ressalvas) | Revisões estritamente crescentes, rejeição de revisões antigas e cancelamento verificados (`concurrency.rs`). O envio mais lento nos brutos vai de **3,9 a 5,0 µs**; o relatório diz "3,6–8,7 µs". A anti-inanição foi validada até 10 MiB; em 100 MiB nenhuma política funciona. Ressalvas na §5 (G5, G6) |
| **C4.8** Licenças e código nativo | Concluído | ✅ (pendências para a Segurança) | Fora da minha área. Registro que dois crates não trazem arquivo LICENSE (TS, Markdown) e que a gramática TSX é compilada sem uso (8,8 MB de C) |
| **C4.9** Cobertura (4 gramáticas passam em C4.2, C4.5 e C4.6) | Parcial | ❌ no Markdown / ⚠️ no resto | O Markdown reprova em C4.2 com evidência robusta. As outras três herdam as ressalvas de C4.2, C4.5 e C4.6 |

**Deslizes menores do relatório**, que vale corrigir:
- **Testes:** são 18, não 19 (`testes-release.txt`: 8 + 3 + 6 + 1).
- **Medianas de C4.2:** vão de 1,3 ms (colagem em Swift), não de 1,5 ms.
- **Consulta do viewport:** "0,15–0,26 ms" omite o backspace em Swift, com p99 de **12,05 ms** e máximo de 18 ms (consulta sobre uma árvore cheia de ERROR).
- **Status do registro:** `coordination/tasks/POC-4.md` marca `READY_FOR_INTEGRATION` com a revisão pendente. Pela §20 do `AGENT_COORDINATION.md`, o estado certo é `IN_REVIEW`.

## 5. Gargalos identificados e causas prováveis

| # | Gargalo | Medida (fonte) | Causa provável | Confiança |
| --- | --- | --- | --- | --- |
| G1 | **Reparse cresce com o documento** | Rust: 2,31 ms (1 MiB) → 39,1 ms (10 MiB) → 2,29 s (100 MiB, sob pressão) (`raw-results`). Linha longa: colar *fora* da linha custa 23 µs; editar *dentro* do array de ~5 mil elementos custa 2,2 ms | O custo cresce com o **número de irmãos nas listas ancestrais do ponto editado**, não só com o "nível superior": o array da linha longa mostra isso. É compatível com rebalanceamento ou recompactação das listas de repetição dentro do Tree-sitter. O fator de 17× para 10× de tamanho é superlinear (efeitos de cache e TLB? contexto diferente, M1?). Provavelmente depende da posição (mais caro perto do início?) | Média: o perfil não foi preservado |
| G2 | **Recuperação de erro que se propaga** | Rust sem pares: p95 de 47,9 ms; backspace: p99 de 73 (Rust), 222 (TS) e 238 ms (Swift); `/*` e `<!--` de 103 a 572 ms | Parte é da **linguagem**: strings de várias linhas em Rust invertem a paridade de aspas no resto do arquivo, enquanto TS e Swift (strings de uma linha) passam sem pares. Parte é da **ferramenta**: o Tree-sitter reparseia o resto sem reaproveitar nada. No Markdown, desfazer `<!--` (572 ms) ≈ parse inicial (568 ms), porque todas as 15.792 injeções são refeitas do zero (implementação, injeções ansiosas) | Alta |
| G3 | **Cauda do Markdown** | Reparse do bloco com p50 2,3 ms, p95 ~8,5 ms e p99 ~16 ms; máximo de ~125–140 ms nos 4 cenários | Scanner externo da gramática de blocos; o máximo pode ser a primeira edição depois do parse inicial (M8). Não explicado | Baixa |
| G4 | **Memória ~42× (114× no Markdown)** | 42,6 / 423 / 4.206 MiB (`raw-results`, C4.4) | Inerente ao formato do Tree-sitter: um nó por token, incluindo pontuação e nós ocultos de repetição. No Markdown, o excesso vem de 15.792 árvores injetadas criadas de forma ansiosa (implementação) | Alta |
| G5 | **A árvore fica presa ao worker durante o reparse** | Rolagem e reparse usam a mesma thread (`worker_loop`) | Rolar para uma região nova durante um reparse longo (40 ms em 10 MiB; até 1 s num reparse de erro) deixa as linhas novas **sem estilo** até o reparse terminar (implementação) | Alta (por leitura do código) |
| G6 | **Edições pendentes sem limite** | Custo por quadro de "spans do quadro": 252 µs de p50 com "cancelar sempre"; 45–115 µs (p50–p99) em 100 MiB (`raw-results`) | `StyleView` desloca os spans por **todas** as edições pendentes, O(spans × edições) por quadro; as edições não são compactadas (implementação) | Alta |
| G7 | **Pressão de memória atinge o caminho da tecla** | C4.1: 688 µs (p99) em 100 MiB; 24–166 µs nas edições isoladas | Páginas da rope comprimidas por causa da árvore de 4,2 GB. O *malloc* do sistema é compartilhado entre o worker, que aloca muito, e a thread principal (hipótese secundária para as caudas) | Média |
| G8 | **Lacuna de 1,2 s em 100 MiB** | 3.527 contra 2.294 ms | `Tree::edit` e *drop* da árvore antiga sob paginação. Ambos ficam fora do `parse_host` reportado | Média |
| G9 | **Compilação de consultas** | Swift: 163 ms, uma vez por processo | Consulta grande (70 padrões); inerente à gramática | Alta |

## 6. Limitações inerentes ao Tree-sitter versus decorrentes da implementação

| Tema | Inerente ao Tree-sitter ou à linguagem | Decorrente da implementação ou da PoC |
| --- | --- | --- |
| Custo do reparse | Cresce com os irmãos nas listas ancestrais; não há API para parsear "até o viewport" | Uma árvore por documento inteiro (não por blocos); medido numa só posição |
| Recuperação de erro | Reparse do resto do arquivo; a árvore incremental pode diferir do parse do zero quando há ERROR; resultado vazio da gramática Rust para `/*` sem fechamento | Política de exibição: aceita qualquer resultado novo, mesmo se ele "apaga" o viewport; sem reparse completo de convergência quando o usuário para |
| Semântica de strings | Strings de várias linhas em Rust invertem a paridade (é da linguagem) | Fechamento automático de pares (produto) |
| Memória | ~40 bytes por byte de código no formato de nós | Injeções ansiosas (Markdown 114×); árvores mantidas para todos os documentos; sem orçamento global; alocador sem arena, que retém memória depois do *free* |
| Cancelamento | Um parse cancelado não pode ser retomado se o texto mudou (`parser.reset()`) | Parâmetros de 8 ms e no máximo 2 cancelamentos seguidos, ajustados num único Mac |
| Concorrência | Uma `Tree` não pode ser usada por várias threads ao mesmo tempo, mas `Tree::clone` é barato (contagem de referências) | O worker guarda a única árvore; rolagem e reparse ficam serializados |
| Markdown inline | O scanner externo diverge no modo incremental | Parse do zero de todos os trechos inline, inclusive os fora do viewport |
| Harness e documentos | — | Posições inválidas (M1), posição única (M2), documentos sintéticos densos (M11), backspace arbitrário (M5) |
| QoS | — | Escolha adequada (*user initiated*); não há fila de prioridade entre documentos (uma thread por documento) |

## 7. Alternativas arquiteturais

Nenhuma é recomendada aqui como decisão. São insumos para o fundador, com custo, benefício e risco.

| Alternativa | Benefício | Custo | Risco |
| --- | --- | --- | --- |
| **A1. Modo para arquivos grandes por orçamento de memória** (estimar a árvore por linguagem: Rust ~42×, MD ~114×; desligar o Tree-sitter acima do limite) | Elimina G4 e G7 em arquivos grandes; simples | Baixo | Perde destaque estrutural nesses arquivos; o limite precisa de dados reais (T2) |
| **A2. Destaque léxico por linha com estado** (estilo TextMate: estado no fim de cada linha, reprocessa até o estado convergir), só como alternativa para arquivos grandes | Memória O(linhas); custo por tecla limitado e local | Médio: um tokenizador por linguagem ou um motor de gramáticas | Qualidade menor; expressões regulares patológicas; segunda fonte de verdade de cores |
| **A3. Parse por janela** (Tree-sitter só numa janela em volta do viewport, começando numa fronteira "segura") | Memória e tempo proporcionais à janela | Médio | Contexto errado no início da janela (dentro de string ou comentário); reparse a cada rolagem; precisa de heurística de fronteira por linguagem |
| **A4. Árvores por blocos** (dividir o documento em blocos nas fronteiras de itens do nível superior, cada um com sua `Tree` via `set_included_ranges`) | Reparse O(bloco) (ataca G1); permite descartar árvores de blocos distantes (G4) | Alto | Construções que atravessam blocos (`/*`, *raw strings*, cercas do Markdown) exigem reconciliação; a divergência do parse completo vira regra, não exceção |
| **A5. Duas camadas: reparse local rápido + reparse global em segundo plano** | Reduz o tempo visível dos reparses de erro (G2) | Alto | Duas árvores; os estilos podem "pular" quando o global chegar |
| **A6. Injeções preguiçosas** (parsear só os trechos visíveis, com LRU) | Markdown: menos memória (114× → perto de 40×?) e parse inicial menor; desfazer `<!--` deixa de custar ~570 ms | Baixo a médio | Atraso ao rolar até um bloco novo; precisa de overscan |
| **A7. Orçamento global de árvores** (LRU entre documentos; descartar a árvore de documentos em segundo plano e reparsear ao ativar: ~0,1 s por MiB) | Limita a memória total do app | Baixo | Atraso de cor ao trocar de aba em arquivos grandes |
| **A8. Arena por documento** via `tree_sitter::set_allocator` | Contabilidade exata e devolução da memória ao fechar (ataca a retenção) | Médio | Não reduz o tamanho vivo; o alocador é global ao processo, então seria preciso multiplexar |
| **A9. Consulta sobre a árvore anterior durante o reparse** (`Tree::clone` da última árvore completa, consultada por outra tarefa, com o deslocamento já existente) | Resolve G5 (rolagem sem estilo durante reparse) | Médio | Estilos aproximados na região editada |
| **A10. Política de exibição para resultados "destrutivos"** (por exemplo, manter os estilos antigos fora da linha editada quando o novo resultado trouxer ERROR em massa ou zero spans) | Evita o arquivo perder as cores com `/*` | Baixo | Mostra estilos "errados" segundo a gramática; decisão de produto |
| **A11. Compactar edições pendentes** (compor as `InputEdit` ou limitar a fila) | Resolve G6 | Baixo | Nenhum relevante |

## 8. Correção e contrato de integração (UTF-16)

### 8.1 Correção do incremental (C4.5)

- **Oráculo fraco:**
  - `compare()` (`tests/differential.rs`) tolera a divergência de uma **camada inteira** se ela tiver qualquer ERROR. Num documento de 48 KiB com um erro qualquer, uma divergência numa região válida e distante (por exemplo, um bug de deslocamento no `Tree::edit`) passaria despercebida.
  - Com ~74% dos reparses com ERROR (por exemplo, Rust com 1.110 de 1.500), a maior parte das comparações cai nessa zona tolerada.
  - O número de comparações **sem** erro não é reportado.
- **Prova para código válido:** a evidência de "código válido sempre igual" vem sobretudo das ~135 linhas redigitadas com convergência verificada (`testes-release.txt`). Isso sustenta a afirmação, mas com cobertura menor do que a tabela sugere.
- **Efeito visível não medido:** nas divergências, a comparação de destaque **não roda** (o `return Ok(false)` vem antes). A frase "isso afeta a cor do trecho quebrado" (relatório, C4.5) não está medida.
- **Recomendações:**
  - tolerância localizada, só nos nós com ancestral ERROR;
  - contar as comparações sem erro;
  - medir os bytes de destaque que divergem e a distância deles até o erro;
  - um **reparse completo ocioso** para garantir a convergência (decisão 5 do relatório). Custa ~0,1 s por MiB, fora da thread principal, e eu o recomendo para documentos abaixo do limite de A1.
- **Precedência do destaque:** a PoC aplica "o padrão posterior vence" e diz reproduzir o `tree-sitter-highlight` 0.27, mas não comparou (relatório, §5). Como as consultas de cada repositório seguem convenções diferentes conforme o editor, falta um teste diferencial contra o `tree-sitter-highlight` (T8).

### 8.2 Estilos antigos deslocados

`shift_spans` (`styles.rs`) está correto para o que promete: texto antes da edição não muda; texto depois é deslocado; texto apagado perde o estilo. Dois efeitos colaterais, transitórios e aceitáveis:
- texto digitado colado ao fim de *qualquer* span na mesma linha herda o estilo dele (por exemplo, depois de uma aspa de fechamento ou de uma palavra-chave);
- o custo cresce com o número de edições pendentes (G6).

### 8.3 Lacunas do C4.6

- O viewport do teste é um intervalo de **bytes** que acompanha a edição (`tests/no_flicker.rs`). Na tela real, o viewport tem 60 **linhas**: apagar uma quebra de linha faz uma linha nova entrar por baixo, sem spans no resultado anterior. Ela fica **sem estilo** até o próximo resultado, que pode levar de 40 ms (10 MiB) a centenas de ms (reparse de erro). O teste não pode detectar isso por construção.
- Mesmo efeito na rolagem durante um reparse (G5).
- Mitigações: o worker devolver spans de viewport ± margem (*overscan*), e A9.

### 8.4 Contrato de estilos e UTF-16 (ADR 0002 e ADR 0003)

- **Unidade:** concordo com UTF-16 na fronteira. É a unidade do `NSAttributedString`, do Core Text e do `NSTextInputClient` (os `NSRange` da composição do R4).
- **Onde converter (discordo do relatório):** o relatório manda converter no worker. Só que o `StyleView`, que desloca pelas edições pendentes, roda na thread principal **em bytes**: `InputEdit` usa bytes e as colunas de `Point` também são em bytes. Se o worker já entregar UTF-16, uma de duas coisas acontece:
  - (a) é preciso registrar as edições também em UTF-16, com duas aritméticas paralelas e risco de dessincronia;
  - (b) é preciso converter de volta.

  Proposta:
  - o núcleo mantém **bytes como unidade canônica** até o fim;
  - a conversão para UTF-16 acontece **ao montar o quadro**, depois do deslocamento, na mesma chamada que lê o texto do viewport. Assim texto e estilos saem **da mesma revisão** por construção;
  - custo medido: ~2 µs por viewport de 60 linhas (`raw-results`, "Formato dos spans"), cerca de 0,025% do quadro. É compatível com os ~28 µs de uma tecla completa do ADR 0002 (PoC-2).
- **Granularidade:** o ADR 0003 desenha por linha, com cache de `CTLine` por linha e segmentação de linhas longas (R1). Offsets relativos ao **início de cada linha** (ou segmento) são mais naturais do que relativos ao viewport, e preservam o cache das linhas não tocadas quando uma edição acima desloca as posições absolutas. Proposta de forma: cabeçalho com revisão e primeira linha, mais, por linha, triplas `[início UTF-16, comprimento, categoria u8]`. Continua "empacotado" (ADR 0002).
- **Composição do método de entrada (R4):** é preciso definir se o texto marcado entra na rope. Se não entrar, o lado Swift precisa de uma rotina de deslocamento em UTF-16 para a linha em composição. Não foi testado (o relatório reconhece).
- **Caso limite:** spans em fronteira de código Unicode podem cortar um cluster de grafemas (combinantes, sequências ZWJ). É raro em identificadores, mas o desenho por linha deve tolerar.
- **ADRs:** concordo que os ADRs 0001–0003 se sustentam e não precisam mudar. O que fica acima é insumo para o design de renderização e para o contrato do R4, não mudança de ADR.

## 9. Riscos técnicos

| # | Risco | Probabilidade | Impacto | Mitigação |
| --- | --- | --- | --- | --- |
| R1 | Abrir um arquivo grande (≥ 10 MiB) num Mac de 8 GB leva a swap ou pressão e degrada **a digitação de todo o app**, não só as cores (G7) | Alta sem A1 | Alto | A1 + A7, com limite por orçamento de memória |
| R2 | O pico transitório de ~2× a árvore (M10) dobra o custo de memória em reparses sem reaproveitamento | Média (indício forte) | Alto | T4; o limite de A1 deve considerar o pico |
| R3 | A memória não volta ao sistema depois de fechar o arquivo (2.392 MiB de RSS com 0 árvores vivas) | Média | Médio | T4; A8 |
| R4 | Metas de C4.2 fixadas sobre medições pouco representativas (M1, M2, M5) | Alta | Médio | T1, T2, T5 antes de fixar orçamentos |
| R5 | Cores "congeladas" ou erradas por 0,1–0,6 s em edições estruturais em 1 MiB, e por segundos em 10 MiB | Alta | Médio (percepção de lentidão) | Aceitar como produto, ou A5/A10 |
| R6 | Linhas sem estilo ao rolar ou ao apagar durante um reparse longo (G5, §8.3) | Alta em ≥ 10 MiB | Médio | *Overscan* + A9 |
| R7 | Markdown abaixo do orçamento (p95 de ~10 ms) e com custo de memória de 114× | Certa | Médio | Decisão do fundador; A6 |
| R8 | Divergência silenciosa do incremental mascarada pelo oráculo tolerante | Baixa | Médio | Oráculo localizado (T7); reparse completo ocioso |
| R9 | Parâmetros da anti-inanição ajustados num único Mac e num único ritmo | Média | Baixo a médio | T5 com ritmos e máquinas variados |
| R10 | Uma thread por documento (`SyntaxWorker::spawn`) com muitos arquivos abertos | Média | Baixo | Fila ou pool compartilhado com prioridade para os documentos visíveis |

## 10. Testes adicionais propostos (aguardam autorização; nenhum foi executado)

| # | Objetivo | Método | Custo | Risco |
| --- | --- | --- | --- | --- |
| **T1** | C4.2 representativo | Redigitar linhas **existentes e válidas**, como já faz `run_typing` em `differential.rs`, em várias posições (≈1%, 25%, 50%, 75%, 99%), com e sem pares automáticos, nas 4 linguagens. Gravar a série bruta por amostra (CSV) | ~2 h de desenvolvimento, ~10 min de execução | Baixo |
| **T2** | Representatividade | Repetir C4.2 a C4.4 com arquivos reais **já presentes na máquina** (por exemplo, fontes em `~/.cargo/registry/src`, `.d.ts` grandes de `node_modules`, CHANGELOGs). Sem baixar nada sem pedir antes, e sem commitar os arquivos | ~2–3 h | Baixo (privacidade: só arquivos locais, resultados agregados) |
| **T3** | Confirmar G1 | Custo do reparse × posição da edição × número de irmãos, com tamanho fixo (modelo com poucos itens grandes contra muitos pequenos) | ~1–2 h | Baixo |
| **T4** | Memória realista | Em **10 MiB, no máximo** (evitar a pressão do teste de 100 MiB): *phys_footprint* (`task_info`) antes e depois de cada evento; pico durante um reparse sem reaproveitamento; crescimento depois de N edições; memória depois de fechar o documento (retenção) | ~2 h | Baixo a médio (pressão moderada) |
| **T5** | UX no ritmo humano | Ritmo de 30 e 100 ms **com pares automáticos**, nas 4 linguagens e em 10 MiB; medir "tecla → estilos visíveis" e a fração de quadros com estilo desatualizado | ~1 h | Baixo |
| **T6** | C4.6 completo | Viewport em linhas; rolagem durante um reparse; apagar uma quebra de linha que puxa uma linha nova; medir a fração de bytes do viewport sem estilo por quadro, e não só quadros totalmente vazios | ~2 h | Baixo |
| **T7** | C4.5 estrito | Tolerância só para nós com ancestral ERROR; contar as comparações sem erro; quantificar os bytes de destaque divergentes | ~2 h | Baixo |
| **T8** | Precedência | Comparar o destaque da PoC com o `tree-sitter-highlight` no documento inteiro (texto contíguo), nas 4 linguagens | ~1–2 h | Baixo |
| **T9** | Lacuna G8 | Imprimir o `tree_edit` (já medido) e o tempo de *drop* da árvore antiga; rodar em 10 MiB | ~30 min | Baixo |
| **T10** | Cauda do Markdown (G3) | Série bruta por amostra (o máximo é a 1ª edição?) e perfil das teclas da cauda | ~1 h | Baixo |

**Fica para depois e depende de outra autorização:** protótipos de otimização (A6, A9, A11). Pelo `AGENT.md`, só com medição prévia e mandato explícito.

## 11. Recomendações priorizadas

**P0: condições para integrar**

1. **Modo para arquivos grandes por orçamento de memória (A1), desde o primeiro código integrado.**
   - Limite por linguagem, a partir de tamanho × fator (42× para Rust, 114× para Markdown) × ~2 de pico.
   - Por esse raciocínio, o limite de 8–16 MiB sugerido no relatório é **alto** para o Mac de 8 GB: 16 MiB de Rust ≈ 670 MiB em regime e ~1,3 GB no pico.
   - O valor final é decisão do fundador, depois de T2 e T4.
2. **Orçamento global de árvores entre documentos (A7).**
3. **Corrigir o relatório e o registro:**
   - incluir os piores casos omitidos (Markdown `<!--` 364/572 ms; Rust, desfazer `/*`, 103 ms e 1,04 s);
   - trocar o RSS pelo *peak memory footprint*;
   - acertar os deslizes da §4;
   - mudar o status para `IN_REVIEW` até a decisão do fundador.
4. **Não fixar metas de C4.2 por linguagem antes de T1, T2 e T5.**

**P1: no desenho de integração**

5. **Contrato:** bytes canônicos no núcleo; UTF-16 relativo à linha, montado no quadro depois do deslocamento, com a revisão no cabeçalho (§8.4).
6. ***Overscan*** nos resultados e **consulta sobre a árvore anterior** durante o reparse (A9).
7. **Política de exibição** para resultados destrutivos (A10) e **reparse completo ocioso** para a convergência (§8.1).
8. **Markdown:** decidir entre aceitar p95 de ~10 ms e p99 de ~19 ms ou investigar (T10, A6). As injeções preguiçosas parecem a hipótese de melhor custo-benefício, a confirmar.
9. **Compilar as consultas fora da thread principal,** na primeira abertura de cada linguagem (concordo com o relatório).

**P2: qualidade contínua**

10. **Harness de regressão:**
    - corpus fixo (sintético + real);
    - série bruta por amostra;
    - percentis só com n ≥ 100, e "máximo de n" quando n for menor;
    - footprint por fase;
    - limites de alerta.
11. **Fila ou pool de parsing compartilhado** com prioridade para o documento visível, no lugar de uma thread por documento.
12. **Compactar as edições pendentes** (A11).

## 12. Parecer final

**Aprovado com condições** para integrar a *arquitetura* de destaque validada pela PoC-4. Não é aprovação do código da PoC, que é descartável.

**Por que aprovar:**
- a separação entre a tecla (µs, sem lock) e o destaque (segundo plano, versionado) está demonstrada;
- não "piscar" por causa do mecanismo está demonstrado;
- a leitura de snapshots sem cópia confirma o ADR 0001;
- a anti-inanição resolve um problema real até 10 MiB;
- em arquivos de tamanho comum, nas linguagens de programação, a latência típica fica dentro de um quadro.

**Por que com condições:**
- a memória (~42× em regime, provavelmente ~2× disso no pico, e com retenção) e o custo de reparse que cresce com o documento tornam **obrigatório** um modo para arquivos grandes por orçamento de memória e um orçamento global de árvores, sem os quais um único arquivo grande degrada o app inteiro;
- os veredictos de C4.2 e C4.5 dependem de metodologia e de critérios que precisam ser revistos (§3, §4);
- o relatório subestima os piores casos;
- o contrato UTF-16 precisa ser reposicionado para depois do deslocamento.

Ver §11, itens 1 a 4.

**A decisão final é do fundador.** As decisões pendentes listadas no relatório da PoC-4 (§7) continuam abertas, e este parecer acrescenta três:
1. limite do modo de arquivos grandes por orçamento de memória;
2. onde converter para UTF-16 e com qual granularidade;
3. política de exibição para resultados destrutivos da gramática.
