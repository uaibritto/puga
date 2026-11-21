# Avaliação de Viabilidade — Orka

- **Autor:** Engenheiro Principal de Produto (Agente 1)
- **Data:** 2026-11-21
- **Status:** REVISADO — questões da seção 5 respondidas (ver 5.1) e plano de PoCs aprovado (ver 7.1) pelo fundador em 2026-11-21
- **Escopo:** Passo 3 da Primeira Missão (`AGENT.md` §9), com os achados do Passo 1 que afetam a viabilidade.
- **Não cobre ainda:** a base técnica consolidada (Passo 4) e o plano completo de documentação.

Legenda usada ao longo do documento:

- **[FATO]** — informação verificável e estabelecida.
- **[RECOMENDAÇÃO]** — posição técnica deste agente.
- **[PREMISSA]** — suposição ainda não validada.
- **[ABERTO]** — questão sem resposta; depende de PoC ou do fundador.

---

## 1. Veredito

**O projeto é tecnicamente viável. O escopo inicial, como está escrito, não é.**

Nenhuma das tecnologias propostas apresenta um impedimento técnico. Todas têm precedentes reais em editores existentes. Os riscos estão em três lugares:

1. **Volume de escopo.** A lista "Incluído no produto inicial" (§3) equivale a um editor completo de nível profissional. Projetos comparáveis levaram anos com equipes dedicadas. Para um fundador com agentes de IA, isso precisa ser dividido em marcos menores, cada um utilizável.
2. **A fronteira Rust ↔ Swift.** É a decisão mais difícil de reverter e o ponto onde o precedente mais próximo (xi-editor) falhou. Ela define latência, modelo de concorrência e onde mora a "verdade" do documento.
3. **A superfície de texto no macOS.** Escolher renderização própria significa reimplementar coisas que o `NSTextView` dá de graça: métodos de entrada (IME), acessibilidade (VoiceOver), texto bidirecional. Esses requisitos não aparecem na proposta.

Há também lacunas de produto e de segurança que precisam de decisão do fundador antes da arquitetura (seção 5).

---

## 2. Avaliação por área

### 2.1. Rust como backend principal — **Aprovada**

[FATO] Rust é usado no núcleo de editores de produção ou maduros: Zed, Helix, Lapce e o xi-editor. O ecossistema tem bibliotecas sólidas para o que precisamos: estruturas de texto (`ropey`), Tree-sitter (bindings oficiais), busca (`ignore` e `grep-searcher`, as bibliotecas do ripgrep), e tipos LSP (`lsp-types`).

[RECOMENDAÇÃO] Manter. Rust atende diretamente aos princípios de desempenho, segurança de memória e testabilidade independente do núcleo.

Ressalva: o núcleo deve ser uma **biblioteca** carregada no processo do app, não um processo separado (ver 2.5).

### 2.2. SwiftUI + AppKit — **Aprovada com modificações**

[FATO] SwiftUI não oferece uma superfície de edição de texto adequada para um editor de código. Também tem limitações conhecidas de desempenho e controle em listas/árvores grandes e em gerenciamento fino de foco e teclado.

[RECOMENDAÇÃO] Inverter a ênfase: **AppKit como base, SwiftUI onde for conveniente.**

| Componente | Tecnologia recomendada | Motivo |
| --- | --- | --- |
| Janela, abas, split view | AppKit | Controle de foco, responder chain, atalhos |
| Superfície do editor | AppKit (`NSView` próprio) | Controle total do layout, input e desenho |
| Explorador de arquivos | AppKit (`NSOutlineView`) | Árvores grandes, lazy loading, desempenho |
| Paleta de comandos | AppKit ou SwiftUI (PoC leve) | Precisa de latência baixa na filtragem |
| Preferências, diálogos, telas simples | SwiftUI | Produtividade; sem requisito de desempenho |

Isso não muda a direção do produto, apenas a proporção entre os dois frameworks.

### 2.3. Estrutura do buffer — **Requer PoC (hipótese forte: rope)**

| Estrutura | Pontos fortes | Pontos fracos |
| --- | --- | --- |
| Gap buffer | Simples; ótimo para edição localizada | Edições distantes custam O(n); snapshots exigem cópia; ruim para múltiplos cursores espalhados |
| Piece table / piece tree | Arquivo original intacto; undo natural (usada pelo VS Code) | Indexação por linha precisa de árvore auxiliar; snapshots imutáveis não são naturais |
| Rope (árvore balanceada) | O(log n) para edição e indexação; **snapshots baratos por compartilhamento estrutural**; métricas agregadas (linhas, UTF-16) | Mais complexa; overhead em arquivos pequenos |

[RECOMENDAÇÃO] Hipótese principal: **rope com métricas agregadas** (bytes UTF-8, unidades UTF-16, quebras de linha).

O argumento decisivo não é velocidade de edição — as três são rápidas para uso normal. É **concorrência**. O Tree-sitter, o cliente LSP e a busca precisam ler o documento em threads de fundo enquanto o usuário digita. Com uma rope imutável, cada um recebe um snapshot em O(1), sem lock e sem cópia. Isso atende diretamente à regra "o mecanismo de linguagem não deve bloquear a edição".

[ABERTO] Usar `ropey` (dependência madura) ou uma rope própria. A PoC deve medir se `ropey` atende às métricas UTF-16 e de snapshot que precisamos; se atender, não há justificativa para escrever uma.

### 2.4. Renderização — **Requer PoC (é o maior risco técnico)**

| Opção | Avaliação |
| --- | --- |
| **TextKit 2** (`NSTextView` ou base tipo STTextView) | Dá IME, acessibilidade e bidi prontos. Porém: exige `NSTextStorage` como armazenamento, o que **duplica o documento** fora do núcleo Rust (duas fontes de verdade). Há relatos públicos de altura estimada instável e saltos de rolagem em documentos grandes — precisa ser medido, não presumido. |
| **Core Text + viewport próprio** | Layout por linha (`CTLine`) só para as linhas visíveis, com cache. O Rust continua sendo a única fonte de verdade. Desenho via Core Animation. Custo: implementar `NSTextInputClient` (IME), acessibilidade e seleção. |
| **Metal (estilo Zed/GPUI)** | Máximo controle e desempenho, mas exige atlas de glifos, gerenciamento de GPU e ainda depende do Core Text para shaping. Custo alto para um fundador solo. |

[RECOMENDAÇÃO] Hipótese principal: **Core Text + viewport próprio em AppKit**, com Metal apenas se a PoC demonstrar que Core Text não cumpre o orçamento de latência. TextKit 2 entra na PoC como linha de base de comparação, não como favorito, por causa da duplicação do documento.

[FATO] A proposta não menciona três requisitos que se tornam obrigatórios com renderização própria:

- **Métodos de entrada (IME)** — japonês, chinês, coreano, acentos com teclas mortas, "pressione e segure" para acentos.
- **Acessibilidade de texto** — VoiceOver precisa ler linhas, seleção e posição do cursor.
- **Texto bidirecional** (árabe, hebraico) em comentários e strings.

Eles precisam estar nos critérios de aceitação da PoC desde o início. Não são acabamento.

### 2.5. Comunicação Rust ↔ Swift — **Requer PoC (decisão crítica)**

[FATO] O xi-editor tinha exatamente esta arquitetura: núcleo em Rust e front-end nativo em Swift (xi-mac). Comunicava-se por JSON-RPC entre processos, de forma assíncrona. O projeto foi descontinuado. A retrospectiva pública do autor aponta como erros principais a fronteira assíncrona entre processos (consistência difícil entre front-end e núcleo) e a complexidade excessiva (CRDT) para um editor local.

[RECOMENDAÇÃO]

1. **Núcleo no mesmo processo**, como biblioteca estática ligada ao app.
2. **Edição síncrona no caminho crítico**: a tecla chega no Swift, a edição é aplicada no Rust e o Swift lê o viewport afetado na mesma iteração do run loop. Sem fila assíncrona entre a tecla e o pixel.
3. **Trabalho pesado assíncrono e fora do caminho crítico**: parsing, LSP, busca, indexação. Resultados chegam como eventos versionados pela revisão do documento; resultados de revisões antigas são descartados ou reconciliados.
4. **API em grão grosso**: o Swift pede "o viewport das linhas 120–180, com estilos" em uma chamada, e não um caractere por chamada.

Opções de mecanismo:

| Mecanismo | Avaliação |
| --- | --- |
| UniFFI | Gera bindings Swift automaticamente; maduro. Custo de serialização por chamada, aceitável para APIs grossas. |
| C ABI manual (`cbindgen`) | Menor overhead; mais código `unsafe` e manual; maior superfície de erro. |
| swift-bridge | Alternativa intermediária; menor adoção. |

[ABERTO] A PoC deve medir o custo real de "aplicar edição + obter viewport" via UniFFI. Se couber no orçamento, usar UniFFI em tudo. Caso contrário, um caminho C ABI estreito só para o hot path. Também precisa validar a interação com o modelo de concorrência estrita do Swift 6 (`Sendable`, `@MainActor`).

### 2.6. Tree-sitter — **Aprovada com modificações**

[FATO] O Tree-sitter oferece parsing incremental robusto e queries de destaque. Trabalha nativamente com offsets em bytes UTF-8, o que combina com uma rope em Rust.

Modificações necessárias:

- **"Qualquer linguagem" não é um objetivo de v1.** Cada linguagem exige uma gramática, queries de destaque, de dobramento e de indentação mantidas e testadas. [RECOMENDAÇÃO] Começar com um conjunto curado (por exemplo 6–10 linguagens) e ter um degradado digno para as demais: texto puro, ou destaque básico por gramática genérica.
- **Gramáticas são código nativo em C.** Carregar gramáticas de terceiros dinamicamente equivale a executar código nativo arbitrário. [RECOMENDAÇÃO] Na v1, apenas gramáticas embutidas e compiladas no app. Carregamento dinâmico só com isolamento (por exemplo gramáticas em WASM), e isso pertence ao futuro sistema de extensões.
- **Licenças variam por gramática** — precisa de auditoria por dependência.

### 2.7. LSP — **Aprovada com modificações (requer modelo de confiança)**

[FATO] LSP é o padrão de fato e dá acesso à inteligência de quase todas as linguagens. Toda a lista de "Inteligência de Código" (§3) é implementável via LSP.

Problemas que a proposta não trata:

1. **Servidores de linguagem executam código do projeto.** O rust-analyzer executa build scripts e macros procedurais; servidores de JavaScript e TypeScript podem carregar plugins de `node_modules`; outros executam ferramentas de build. **Abrir uma pasta maliciosa pode executar código.** [RECOMENDAÇÃO] Um modelo de **confiança de workspace**: pastas não confiáveis abrem só com Tree-sitter, e os servidores LSP só iniciam após consentimento explícito. Isso conversa com o princípio de privacidade e com "execução controlada de processos".
2. **Codificação de posições.** O LSP usa UTF-16 por padrão; o LSP 3.17 permite negociar UTF-8. O `NSString` é UTF-16 e o Tree-sitter usa bytes UTF-8. Por isso a rope precisa manter as duas métricas, e a conversão precisa de testes exaustivos com emojis e grafemas compostos.
3. **Instalação dos servidores.** O app instala servidores automaticamente (o que implica rede e, portanto, consentimento) ou usa apenas os que o usuário já tem? [ABERTO] — decisão do fundador.
4. **Ciclo de vida.** Falhas, reinícios com backoff, timeouts, cancelamento (`$/cancelRequest`) e respostas que chegam para revisões já obsoletas.

### 2.8. Distribuição e sandbox — **Aguardando aprovação do fundador**

[FATO] Apps na Mac App Store precisam do App Sandbox. Processos filhos herdam o sandbox. Na prática, um servidor de linguagem lançado pelo app não conseguiria acessar toolchains, caches e arquivos fora das pastas autorizadas. Isso inviabiliza LSP de forma geral.

[RECOMENDAÇÃO] Distribuir **fora da Mac App Store**: Developer ID, Hardened Runtime, notarização e atualização assinada (Sparkle ou equivalente). É o caminho seguido por editores de código no macOS que dependem de processos externos. A segurança passa a vir do modelo de confiança de workspace, não do sandbox.

### 2.9. Metas de desempenho — **Aprovadas como direção; números precisam de definição**

A proposta fala em desempenho sem números. Sem números não há como aprovar ou reprovar uma PoC.

[RECOMENDAÇÃO] Orçamentos iniciais propostos, a serem ratificados pelo Engenheiro de Desempenho:

| Métrica | Orçamento proposto |
| --- | --- |
| Tecla → pixel (p99), arquivo típico | ≤ 8 ms (um quadro a 120 Hz) |
| Tecla → pixel (p99), arquivo de 100 MB | ≤ 16 ms |
| Inicialização a frio até janela interativa | ≤ 300 ms |
| Abrir arquivo de 10 MB até primeira tela | ≤ 100 ms |
| Rolagem | 120 fps sustentados em ProMotion, sem quadros perdidos |
| Destaque de sintaxe após edição | Sem "piscar": o estilo anterior permanece até o novo estar pronto |
| Memória ociosa, um arquivo pequeno aberto | ≤ 100 MB |

Esses números são [PREMISSA] até serem medidos em hardware de referência, que também precisa ser definido.

### 2.10. Processo e protocolo de coordenação — **Aprovado com modificações**

[FATO] `AGENT_COORDINATION.md` define registro de propriedade, seis estados de evento, onze estados de tarefa, checkpoints e worktrees. É um protocolo bem pensado para vários agentes paralelos.

Problemas:

- **O repositório ainda não é Git.** O protocolo pressupõe branches e worktrees. [RECOMENDAÇÃO] `git init` antes de qualquer trabalho de agente.
- **Custo de processo versus princípio de simplicidade.** Nesta fase de descoberta, com trabalho majoritariamente sequencial, o protocolo completo gera mais documentos de coordenação do que de engenharia. [RECOMENDAÇÃO] Ativá-lo de forma proporcional: por ora, ADRs em `docs/decisions/` e um `STATE.md` curto; `ownership.md`, eventos e handoffs só quando houver de fato dois ou mais agentes escrevendo em paralelo.
- **Nomes inconsistentes:** a estrutura proposta cita `AGENTS.md`, o arquivo existente é `AGENT.md`; `NEXT.md` e `STATE.md` são citados mas não definidos. Ajuste menor.

---

## 3. Inconsistências e lacunas da proposta

### 3.1. Inconsistências

1. **"Inteligência avançada" como princípio, mas IA generativa adiada.** Hoje "inteligência" significa Tree-sitter + LSP — o que todo editor moderno já oferece. Falta dizer o que diferencia o Orka. Ver seção 5.
2. **Propriedade do sistema de arquivos ambígua.** "Workspace Layer (Rust)" e "Integração com a Plataforma (Swift/Rust)" ambas citam operações no sistema de arquivos. [RECOMENDAÇÃO] O Rust é dono de leitura, escrita, observação de mudanças e busca; o Swift fica com diálogos, permissões e integração com Finder.
3. **Comandos e atalhos.** A paleta de comandos e os atalhos configuráveis estão na camada de apresentação, mas o **registro de comandos** é um conceito central (comandos são operações de edição). [RECOMENDAÇÃO] Registro de comandos no núcleo; a apresentação só mapeia teclas e mostra a paleta.
4. **Cursor e seleção** aparecem tanto na apresentação ("visualização do cursor") quanto no núcleo. Correto, mas o contrato precisa ser explícito: o núcleo é dono do modelo; a apresentação só desenha.

### 3.2. Requisitos ausentes

Agrupados por quem precisa decidir:

**Editor (núcleo e renderização)**
- Quebra de linha visual (soft wrap) — afeta profundamente o layout e o mapeamento linha lógica ↔ linha visual.
- Métodos de entrada (IME), acessibilidade, texto bidirecional (ver 2.4).
- Codificações além de UTF-8 (detecção, conversão, BOM) e finais de linha (LF/CRLF).
- Detecção de indentação, tabs versus espaços, `.editorconfig`.
- Arquivos binários e limites para arquivos gigantes (modo degradado).
- Ligaduras de fonte e fallback de fontes para emoji e CJK.

**Confiabilidade**
- Arquivo modificado externamente enquanto aberto (observação via FSEvents, recarregar ou resolver conflito).
- Recuperação após falha: salvamento de estado não salvo (hot exit).
- Escrita atômica de arquivos (sem corromper o arquivo se o app falhar durante o salvamento).

**Inteligência de código** (faltam na lista do §3, mas são esperados)
- Formatação de documento, ajuda de assinatura (signature help), inlay hints.

**Segurança e privacidade**
- Modelo de confiança de workspace (ver 2.7).
- Política de rede: quais funcionalidades podem acessar a rede, e com qual consentimento.
- Atualização do app: canal, assinatura, verificação.

**Busca**
- A busca global deve respeitar `.gitignore`, mesmo com a integração Git adiada. As bibliotecas do ripgrep fazem isso sem depender de Git.

---

## 4. Tabela de decisões

| # | Decisão | Classificação |
| --- | --- | --- |
| D1 | Rust como núcleo | **Aprovada** |
| D2 | Núcleo no mesmo processo do app (não processo separado) | **Aprovada pelo fundador** (2026-11-21) — [ADR 0002](../decisions/0002-rust-swift-boundary.md) |
| D3 | AppKit como base da UI, SwiftUI para telas periféricas | **Aprovada com modificações** |
| D4 | Estrutura do buffer: rope com `crop`, encapsulada | **Aprovada pelo fundador** (2026-11-21) — [ADR 0001](../decisions/0001-text-storage.md) |
| D5 | Renderização: Core Text com viewport próprio | **Aprovada pelo fundador** (2026-11-21), com requisitos obrigatórios R1–R6 e critérios de conclusão — [ADR 0003](../decisions/0003-rendering.md) |
| D6 | Mecanismo da fronteira Rust/Swift: UniFFI com dados empacotados | **Aprovada pelo fundador** (2026-11-21) — [ADR 0002](../decisions/0002-rust-swift-boundary.md) |
| D7 | Tree-sitter com gramáticas embutidas e conjunto curado | **Aprovada com modificações** |
| D8 | LSP com modelo de confiança de workspace | **Aprovada com modificações** |
| D9 | Carregamento dinâmico de gramáticas de terceiros na v1 | **Rejeitada** — executa código nativo não confiável; adiar para o sistema de extensões |
| D10 | Fronteira assíncrona entre processos para edição (modelo xi) | **Rejeitada** — precedente documentado de falha e complexidade |
| D11 | Distribuição fora da Mac App Store | **Aprovada pelo fundador** (2026-11-21) |
| D12 | Escopo da v1 reduzido a marcos (seção 6) | **Aprovada pelo fundador** (2026-11-21) |
| D13 | Diferencial do produto | **Decidida pelo fundador** — ver 5.1 |
| D14 | Servidores LSP: só os já instalados; instalação assistida adiada | **Decidida pelo fundador** (2026-11-21) |
| D15 | Versão mínima: macOS 15 Sequoia | **Decidida pelo fundador** (2026-11-21) |
| D18 | Dependências limitadas a licenças permissivas até a licença ser definida (exceção: D19) | **Decidida pelo fundador** (2026-11-21) |
| D19 | Aceitar MPL-2.0 para o UniFFI, sem modificações | **Aprovada pelo fundador** (2026-11-21) — exceção pontual à D18 |
| D20 | Plano de PoCs da seção 7 | **Aprovada pelo fundador** (2026-11-21) |
| D16 | Orçamentos de desempenho e hardware de referência | **Requer PoC** para ratificar |
| D17 | Protocolo de coordenação proporcional à fase | **Aprovada com modificações** |

---

## 5. Questões para o fundador

Ordenadas por impacto na arquitetura.

1. **Qual é o diferencial do Orka?** Já existem editores nativos e rápidos para macOS (Nova, Sublime Text, BBEdit, CotEditor) e editores rápidos com inteligência (Zed). "Leve, rápido, nativo, com LSP" é necessário, mas não diferencia. A resposta muda prioridades: se o diferencial for a navegação de código, por exemplo, ela deveria vir antes de snippets e temas.
2. **Distribuição fora da Mac App Store é aceitável?** (D11) Recomendação: sim; dentro da loja, LSP fica impraticável.
3. **Qual a versão mínima do macOS?** Afeta as APIs de TextKit 2, SwiftUI e Swift Concurrency. Sugestão: macOS 14 ou superior, a confirmar.
4. **O escopo da v1 pode ser dividido em marcos** conforme a seção 6? (D12)
5. **Servidores de linguagem:** usar apenas os que o usuário já instalou, ou oferecer instalação com consentimento? (D14)
6. **Licença futura.** Se o projeto puder se tornar código aberto, a licença deve ser pensada agora, porque afeta quais dependências são aceitáveis (por exemplo, dependências GPL).

### 5.1. Respostas do fundador (2026-11-21)

| # | Questão | Resposta | Consequência para a arquitetura |
| --- | --- | --- | --- |
| 1 | Diferencial | Os quatro eixos juntos: **privacidade e segurança, desempenho extremo, nativo e minimalista, navegação de código**. Ordem de desempate em conflitos: **Privacidade > Desempenho > Nativo > Navegação**. | Nenhuma funcionalidade de navegação pode exigir rede, telemetria ou violar o orçamento de desempenho. A confiança de workspace e "sem rede por padrão" passam a ser requisitos do produto, não só de segurança. A ordem é coerente com a hierarquia de decisão do `AGENT.md` §6 (segurança antes de desempenho). |
| 2 | Distribuição | Fora da Mac App Store (Developer ID, Hardened Runtime, notarização). | Sem App Sandbox. O isolamento vem da confiança de workspace e do controle de processos filhos. Atualização assinada é requisito. |
| 3 | macOS mínimo | **macOS 15 Sequoia** (a sugestão era 14). | Permite usar as APIs de TextKit 2, SwiftUI e Swift 6 sem caminhos de compatibilidade. O hardware de referência dos benchmarks deve rodar macOS 15 ou mais novo. |
| 4 | Escopo | Divisão em marcos, conforme a seção 6. | O §3 do `AGENT.md` passa a ser o destino, não a primeira entrega. |
| 5 | Servidores de linguagem | Usar apenas os já instalados (PATH ou caminho configurado). Instalação assistida fica para uma fase posterior. | Zero acesso à rede na v1. O cliente LSP precisa de descoberta de binários e de mensagens claras quando faltar um servidor. |
| 6 | Licença | Ainda não definida. | Só dependências com licenças permissivas (MIT, Apache-2.0, BSD, Zlib, ISC e equivalentes). Nada de GPL/LGPL/AGPL. Vale também para gramáticas Tree-sitter. |

**Observação do Engenheiro de Produto sobre o diferencial:** os quatro eixos juntos formam uma identidade coerente ("um editor local, rápido e nativo que ajuda a entender código"), mas nenhum deles sozinho é exclusivo do Orka. A ordem de desempate é o que torna a escolha operacional: ela diz o que perde quando não dá para ter tudo. Vale revisitar a questão depois da Fase 2, com o editor em uso real.

---

## 6. Sequência de desenvolvimento recomendada (alto nível)

O detalhamento entra na base técnica (Passo 4). A ideia central é **um esqueleto ponta a ponta primeiro**: uma tecla que atravessa Swift → Rust → renderização, medida, antes de qualquer funcionalidade ampla.

| Fase | Conteúdo | Saída |
| --- | --- | --- |
| **0. Descoberta** | Este documento, base técnica, PoCs 1–4 | ADRs aprovados |
| **1. Esqueleto** | Abrir/editar/salvar um arquivo, um cursor, undo, rolagem, IME | Editor de texto puro mensurável |
| **2. Editor sólido** | Múltiplos cursores, seleção, busca no arquivo, soft wrap, abas, explorador | Usável no dia a dia sem inteligência |
| **3. Sintaxe** | Tree-sitter, destaque, dobramento, correspondência de delimitadores | Editor de código sem LSP |
| **4. Inteligência** | LSP: diagnósticos, autocompletar, hover, definição, referências, renomear, ações | Paridade de inteligência básica |
| **5. Produtividade** | Paleta, busca global, símbolos, split view, snippets, breadcrumbs, temas, atalhos configuráveis | Escopo do §3 completo |

Cada fase termina em algo que o fundador pode usar e avaliar.

---

## 7. Provas de conceito necessárias

Cada PoC é descartável. Nenhum código de PoC vira código de produção sem revisão.

### PoC-1 — Superfície de texto e renderização (prioridade máxima)
- **Pergunta:** Core Text com viewport próprio cumpre os orçamentos de latência e rolagem com IME e acessibilidade funcionando? TextKit 2 seria suficiente?
- **Abordagens:** (a) TextKit 2; (b) Core Text + CALayer com viewport próprio.
- **Escopo:** janela AppKit, arquivo de 100 MB, digitação, rolagem, IME japonês, VoiceOver lendo a linha atual, uma linha de 100 mil caracteres, emojis.
- **Critérios:** latência tecla → pixel p99, fps de rolagem, memória, funcionamento de IME e VoiceOver, complexidade de código.
- **Decide:** D5. **Agentes:** Renderização + Desempenho.

### PoC-2 — Fronteira Rust/Swift
- **Pergunta:** o custo de "aplicar edição + obter viewport estilizado" via UniFFI cabe no orçamento?
- **Abordagens:** UniFFI versus C ABI via `cbindgen`.
- **Escopo:** rope mínima em Rust; Swift chamando edição e leitura de viewport em laço; integração com Swift 6.
- **Critérios:** latência por chamada (p50/p99), alocações, ergonomia, quantidade de `unsafe`.
- **Decide:** D2, D6. **Agentes:** Rust + Desempenho + Segurança (revisão).

### PoC-3 — Buffer
- **Pergunta:** `ropey` atende às métricas UTF-8/UTF-16/linhas e ao custo de snapshot? Rope versus piece tree em edição com muitos cursores?
- **Escopo:** benchmarks em Rust puro (criterion): edição local, edição com 1.000 cursores, indexação por linha, conversão de offsets, snapshot.
- **Decide:** D4. **Agentes:** Rust + Desempenho + QA.

### PoC-4 — Tree-sitter incremental sobre snapshots
- **Pergunta:** o reparse incremental em background, a partir de um snapshot, entrega destaque sem "piscar" dentro de um quadro para edições típicas?
- **Escopo:** 2–3 gramáticas (por exemplo Rust, TypeScript, Markdown com injeção), edições contínuas, medição de latência de destaque.
- **Decide:** D7 e o contrato de estilos entre núcleo e renderização. **Agentes:** Linguagem + Desempenho.

### PoC-5 — Cliente LSP mínimo (pode rodar em paralelo à PoC-4)
- **Pergunta:** ciclo de vida, cancelamento, codificação de posições e confiança de workspace funcionam com servidores reais?
- **Escopo:** rust-analyzer e typescript-language-server; diagnósticos e autocompletar; matar o servidor no meio de uma requisição.
- **Decide:** D8, D14. **Agentes:** Linguagem + Segurança.

**Ordem:** PoC-3 e PoC-2 primeiro (rápidas, alimentam a PoC-1), depois a PoC-1, e as PoCs 4 e 5 em paralelo.

### 7.1. Aprovação e condições (fundador, 2026-11-21)

- **Plano aprovado como está:** as cinco PoCs, na ordem acima. O código é descartável e não vira produção sem revisão.
- **Licença na PoC-2 (D19):** o UniFFI usa MPL-2.0 (copyleft fraca, por arquivo). Ele **pode ser avaliado** na PoC-2, mas só será adotado com nova aprovação do fundador. A PoC-2 deve incluir o swift-bridge (MIT/Apache-2.0) como terceira opção, para que exista uma alternativa permissiva caso o MPL-2.0 seja recusado. O `cbindgen` também é MPL-2.0, mas é só ferramenta de build: o código que ele gera não leva a licença dele.
- **PoC-5:** usa apenas servidores já instalados (D14) e testa o fluxo de confiança de workspace.

### 7.2. Mac de referência para benchmarks

| Item | Valor |
| --- | --- |
| Modelo | Mac mini (Macmini9,1) |
| Chip | Apple M1 — 8 núcleos (4 de desempenho + 4 de eficiência) |
| Memória | 8 GB |
| Sistema | macOS 26.7.3 (build 25G342) |
| Monitor | externo 3840×2160 |

Consequências para a metodologia:

1. **É um Mac modesto**, o que é bom: se o Orka cumprir os orçamentos aqui, tende a cumprir em quase qualquer Mac com Apple Silicon. Com 8 GB, o orçamento de memória (seção 2.9) passa a ser crítico.
2. **Não há tela ProMotion de 120 Hz** (a taxa do monitor externo ainda precisa ser confirmada, provavelmente 60 Hz). Por isso, a meta de rolagem a 120 fps será medida como **tempo de trabalho por quadro ≤ 8,3 ms**, por instrumentação (signposts e Instruments), e não por quadros exibidos.
3. **O sistema é mais novo que o mínimo suportado** (macOS 15, D15). Os resultados de renderização precisam ser conferidos também em macOS 15, por exemplo numa máquina virtual, antes da decisão D5.

---

## 8. Recomendação de agentes e modelos para o próximo ciclo

Conforme o formato do adendo (`AGENT.md`). Modelos disponíveis nesta data: Claude Opus 5.5, Sonnet 5.5 e Haiku 5.5.

| Tarefa | Agente | Modelo | Alternativa | Revisão | Complexidade |
| --- | --- | --- | --- | --- | --- |
| Base técnica consolidada (Passo 4) | Produto (1) | Opus 5.5 | — | Fundador | Crítica |
| PoC-1 Renderização | Renderização (3) | Opus 5.5 | — | Desempenho (5) | Crítica |
| PoC-2 Fronteira FFI | Rust (2) | Opus 5.5 | Sonnet 5.5 para o código; Opus para a análise | Segurança (8) | Alta |
| PoC-3 Buffer | Rust (2) | Sonnet 5.5 | — | Desempenho (5) | Média |
| PoC-4 Tree-sitter | Linguagem (4) | Sonnet 5.5 | — | Desempenho (5) | Média |
| PoC-5 LSP | Linguagem (4) | Sonnet 5.5 | — | Segurança (8) | Média |
| Modelo de ameaças inicial | Segurança (8) | Opus 5.5 | — | Produto (1) | Alta |
| Organização de documentação e ADRs | Redator (9) | Haiku 5.5 | — | Produto (1) | Baixa |

Justificativa: Opus onde o resultado fixa decisões difíceis de reverter (renderização, fronteira FFI, segurança, arquitetura). Sonnet onde a pergunta já está bem delimitada e o resultado é medido por benchmark. Haiku para trabalho mecânico de documentação.

---

## 9. Próximos passos

1. O fundador revisa este documento e responde às questões da seção 5.
2. `git init` no repositório.
3. Com as respostas, o Engenheiro de Produto produz a base técnica (Passo 4) e os primeiros ADRs.
4. As PoCs começam só depois que o fundador aprovar o plano da seção 7.
