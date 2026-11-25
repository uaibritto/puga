# Workspace e modelo de projetos — consolidação da análise

- **Status:** **ANÁLISE CONSOLIDADA PARA RETOMADA FUTURA. Nada aqui está aprovado.** Nenhuma decisão arquitetural foi tomada, nenhum ADR foi alterado, nenhuma dependência foi acrescentada e nada foi implementado. Este documento organiza a discussão de 2026-11-25 entre o fundador e o Engenheiro de Produto.
- **Data:** 2026-11-25
- **Situação (2026-11-25, depois do Bloco 8, P0):** as decisões de produto da parte 1 do workspace (abrir pasta e explorador somente leitura) foram aprovadas pelo fundador e estão no [ADR 0006](../decisions/0006-project-explorer.md), que prevalece sobre este documento no que decide. Todas as decisões do ADR estão tomadas, inclusive a T3 (FSEvents nos projetos comuns, kqueue por pasta expandida nas pastas amplas, seção 6.2); falta a confirmação do texto final.
  - **Decididas pelo fundador:** D-W3, D-W4, D-W6, D-W7, D-W23 (com ajuste: `.git` e `.DS_Store` escondidos, visíveis sob pedido) e D-W35 (com as condições da D7 do ADR 0006). D-W1 e D-W2 foram **adiadas, não descartadas**.
  - **Também decidida pela T3:** D-W5 (granularidade): por item (O2) nos projetos comuns; kqueue por pasta expandida nas pastas amplas.
  - **Substituída para a parte 1:** a PoC-W (seção 13), pela P0 do Bloco 8 ([relatório](../benchmarks/bloco-8-p0.md)).
  - **Respondidas pela P0** (seção 5.2 e investigações 2, 3, 4 e 6 da seção 13, parcialmente): marcadores se acumulam; renomeações chegam em par com o mesmo identificador; o `docID` não é atribuído; há perdas em enxurradas; o fluxo por pasta não reduz o volume.
  - Todo o resto continua como está, para as partes seguintes.
- **Relação com outros documentos:**
  - [`WORKSPACE.md`](WORKSPACE.md) é a **proposta inicial** (antes da discussão). Várias recomendações dela foram revistas aqui: abas (agora N+S), dono do sistema de arquivos (agora o arranjo H), um terceiro modo de busca (agora dois alcances mais "nesta pasta"). **Onde os dois divergirem, vale este documento como registro mais recente da análise** — ainda sem aprovação.
  - ADRs que limitam o desenho: [0001](../decisions/0001-text-storage.md) (rope, cópias instantâneas), [0002](../decisions/0002-rust-swift-boundary.md) (fronteira), [0003](../decisions/0003-rendering.md) (superfície de texto, R1–R6), [0004](../decisions/0004-syntax-and-style-contract.md) (destaque com revisões), [0005](../decisions/0005-workspace-trust.md) (confiança de workspace).

**Legenda**

| Marca | Significado |
| --- | --- |
| **[Aprovado]** | Decisão já existente (ADR ou registro do fundador anterior a esta discussão) |
| **[Orientação do fundador]** | Preferência de produto expressa na discussão; **não é decisão arquitetural** |
| **[Princípio de desenho]** | Princípio que o fundador declarou considerar importante, sem aprovar implementação |
| **[Documentado]** | Garantia lida na documentação oficial (páginas de manual, cabeçalhos do SDK, manual do Git) |
| **[Fato]** | Confirmado no código ou nos registros do Puga |
| **[Hipótese]** | Depende de verificação prática |
| **[Recomendação]** | Posição do Engenheiro de Produto, para análise |
| **[Pendente]** | Precisa de decisão do fundador |

---

## 1. Princípios

**[Aprovado]** (inalterados): Privacidade > Desempenho > Nativo > Navegação; o núcleo é a única fonte do texto dos documentos; a digitação nunca espera por trabalho de fundo; nada do projeto executa sem o modelo de confiança (ADR 0005); nenhum critério de aceitação é enfraquecido (R1–R6); nenhuma dependência sem justificativa, licença e autorização; distribuição fora da Mac App Store, sem App Sandbox (D11); macOS 15 como mínimo (D15).

**[Princípio de desenho]** declarados pelo fundador durante a discussão:

1. A experiência orienta a infraestrutura, e não o contrário. A infraestrutura existente é custo, não argumento de experiência.
2. Eventos do sistema de arquivos são **indicações, não fatos**; o estado do disco é confirmado por releitura.
3. **Uma falha de leitura nunca é interpretada como pasta vazia** ou ausência de arquivos.
4. A reconciliação é **determinística e testável com eventos sintéticos**.
5. **Eventos atrasados não modificam projetos encerrados.**
6. Operações **revalidam as condições no momento de agir**; um caminho validado antes não é autorização suficiente.
7. Nenhum trabalho de observação, reconciliação, índice ou busca prejudica a latência da digitação.
8. **Links simbólicos não permitem escapar** dos limites autorizados nas operações confinadas ao workspace.
9. **Nunca sobrescrever silenciosamente** um item existente.
10. **Nunca deixar arquivos finais parcialmente gravados.**
11. **Nunca vazar descritores** para processos filhos.
12. **Não prometer proteção absoluta** contra processos com os mesmos privilégios do usuário.
13. Abrir um workspace **não autoriza execução**; o Puga **não executa o Git** nem comandos encontrados no projeto para interpretar regras.
14. Exclusões **não escondem arquivos importantes sem que o usuário perceba**.
15. Não esconder incertezas do usuário (estados como atualizado, verificando, indisponível, possivelmente desatualizado).

---

## 2. Modelo conceitual

### 2.1. Quatro camadas — [Orientação do fundador] + [Recomendação]

| Camada | O que é | Vive enquanto | Estado próprio |
| --- | --- | --- | --- |
| **Projeto** | Contexto compartilhado de trabalho | Houver ao menos uma janela dele | Raízes, árvore de arquivos, índice, busca, regras de exclusão, observadores, confiança (futuro) |
| **Janela** | Visualização independente do projeto | O usuário a mantiver aberta | Visualizações de documentos, layout (abas, divisões), estado visual da barra lateral, histórico de navegação |
| **Documento** | Texto com **uma única fonte de verdade** no núcleo | Houver ao menos uma visualização dele | Texto, revisões, **desfazer e refazer**, modificado, estado em disco, destaque de sintaxe, cópia de recuperação |
| **Visualização do documento** | Um documento mostrado num lugar | Estiver em alguma janela | Cursor, seleção, rolagem, texto marcado do IME, destaque da busca |

Uma edição em uma janela é refletida em todas as visualizações do mesmo documento. Várias janelas do mesmo projeto fazem parte da **experiência desejada** (vários monitores; código numa janela, testes ou documentação noutra), **sem exigência de que estejam na primeira versão** [Orientação do fundador].

### 2.2. Pertença ao projeto — [Orientação do fundador]

- Um documento pertence ao projeto **cuja raiz contém o seu caminho real**; com raízes aninhadas, prevalece a **raiz mais específica**.
- A pertença é **do documento, não da janela**, e é **dinâmica** (muda com "Salvar como…", movimentações e abertura ou fechamento de projetos).
- **Três identidades distintas** [Orientação do fundador]: caminho real (decide a pertença num instante); identidade do arquivo (volume + identificador; **troca em salvamentos atômicos** [Fato]: o próprio Puga troca, limitação 3 do bloco 1); identidade da raiz (tripla do ADR 0005). **A identidade de uma entrada da árvore e a de um documento aberto são problemas diferentes** e podem ter soluções diferentes. A identidade estável de documento continua **em aberto** (ver `ATTR_CMN_DOCUMENT_ID`, seção 6.3).

### 2.3. Arquivos externos — [Orientação do fundador]

Podem ser abertos na janela de um projeto (exemplo: `~/.zshrc`), preservando a identidade externa: não pertencem ao workspace, não entram na busca global, não aparecem no explorador, não recebem o contexto de confiança, não vão aos servidores de linguagem daquele projeto. Aparecem na **abertura rápida, numa seção separada** de documentos abertos. **Sem lista "Outros arquivos" na barra lateral** por enquanto. A interface precisa tornar a distinção compreensível (marcador na aba e no título; "do projeto B" quando o documento pertence a outro projeto aberto).

Casos cobertos pela regra de pertença [Recomendação]: arquivo de outro projeto aberto (é "do projeto B" mesmo numa janela de A); link simbólico de dentro para fora da raiz (documento **externo**); "Sem título" (externo até ser salvo dentro de uma raiz); o mesmo arquivo externo em janelas de dois projetos (um documento, duas visualizações).

### 2.4. Destino de arquivos abertos — [Orientação do fundador]

1. **Destino explícito vence o automático** (arrastar para uma janela abre nela, mesmo sendo de outro projeto).
2. Documento já aberto: reutiliza uma visualização existente e traz a janela à frente (a última usada, se houver várias).
3. Não aberto: vai para a **última janela ativa do projeto** ao qual pertence.
4. Fora de qualquer projeto aberto: janela independente.
5. Abrir pelo Finder, terminal ou "Abrir com" **nunca abre nem indexa um workspace implicitamente**; uma ação explícita "Abrir o projeto deste arquivo" pode ser oferecida no futuro.

Observação [Recomendação]: trazer à frente uma janela noutro espaço ou em tela cheia muda de espaço — comportamento do sistema, aceitável.

### 2.5. Ciclo de vida do projeto — [Orientação do fundador]

O projeto deixa de estar ativo quando sua **última janela** é fechada. Documentos dele ainda visíveis em janelas de outros projetos **continuam abertos**, deixam de receber serviços daquele workspace, e a interface informa que o projeto foi fechado. Sem projetos ativos invisíveis; sem fechar documentos automaticamente. O estado necessário à restauração é preservado.

Consequência [Recomendação]: como o índice não é persistido (privacidade), reabrir o projeto reconstrói o índice; os primeiros segundos mostram "indexando".

### 2.6. Desfazer e refazer — [Orientação do fundador]

- **Histórico por documento**, independente da janela que editou (⌘Z na janela B desfaz a última alteração do documento, mesmo feita em A).
- **Fronteira no agrupamento da digitação** quando outra visualização modifica o documento.
- A janela que desfaz **revela a alteração e restaura a seleção**; as demais preservam seus estados, com posições deslocadas.

### 2.7. Barra lateral — [Orientação do fundador]

Dados da árvore, carregamento, cache, observadores e índice **compartilhados pelo projeto**; **estado visual independente por janela** (pastas expandidas, seleção, rolagem). Uma janela nova pode começar com uma **cópia** do estado visual da janela de origem (preferência a avaliar).

### 2.8. Mesmo documento duas vezes — [Orientação do fundador]

Possibilidade futura (divisão interna mostrando trechos distantes do mesmo arquivo), a ser considerada no modelo. Coberta naturalmente: são duas visualizações.

---

## 3. Janelas, abas e divisões

| Desenho | Estrutura | A favor | Contra |
| --- | --- | --- | --- |
| **N** — abas nativas | Janela conceitual = grupo de abas; cada aba (`NSWindow`) = uma visualização | Máximo comportamento nativo; arrastar aba para fora cria janela do mesmo projeto | Unidade técnica (`NSWindow`) ≠ janela conceitual; estado por grupo a sincronizar |
| **N+S** — abas nativas + divisões internas | Cada aba pode conter uma ou mais visualizações lado a lado | Une o nativo (abas, vários monitores) à comparação (divisões); precedente do Xcode | Dois níveis de organização; várias superfícies de texto vivas |
| **P** — abas próprias | Abas e grupos desenhados pelo Puga numa `NSWindow` | Modelo e implementação coincidem; aba de pré-visualização, fixar | Reimplementar abas com qualidade nativa (arrastar, acessibilidade, Mission Control) |
| **W** — sem abas | Uma ou poucas visualizações por janela; alternar pela abertura rápida e pelo histórico | Simples, leve, nativo | Menos familiar; pior com muitos arquivos |

**[Orientação do fundador]** N+S é a **candidata preferencial**, **não aprovada**.

**[Recomendação]** N+S, tratando **o grupo de abas como a janela conceitual** (barra lateral, histórico e estado visual pertencem ao grupo; arrastar uma aba para fora cria uma janela conceitual nova com cópia do estado). Condicionada às investigações: isolamento de grupos entre projetos (o "Mesclar todas as janelas" do macOS e o `tabbingIdentifier`); confiabilidade dos avisos de entrada e saída de abas (`NSWindowTabGroup`); sincronização do estado compartilhado; VoiceOver; foco e navegação entre divisões; custo de várias superfícies de texto; arrastar abas entre janelas e monitores. Sem aba de pré-visualização em N e N+S (seria um argumento para P).

---

## 4. Responsabilidades entre Swift e Rust

### 4.1. Por responsabilidade

| Responsabilidade | Recomendação | Motivo |
| --- | --- | --- |
| Escolha pelo usuário (painéis, arrastar, Finder, Dock) | Swift | Nativo |
| Reencontrar raiz movida (bookmark) | Swift | Nativo |
| Identidade (volume, identificador, criação) | Rust | Regra de pertença e confiança num lugar só |
| Listar pastas | **[Pendente]** — medir Rust (`readdir`/`lstat`, `getattrlistbulk`) contra Swift (`FileManager`) | Desempenho e ordenação igual à do Finder (`localizedStandardCompare`) |
| Observar a árvore (FSEvents) | Swift, **só repassando** eventos brutos | API nativa, sem `unsafe` novo |
| Interpretar eventos e reconciliar | Rust | Determinística e testável com eventos sintéticos |
| Regras de exclusão, classificador | Rust | Compartilhado por todas as superfícies |
| Índice de caminhos, abertura rápida | Rust | Trabalho de CPU em segundo plano |
| Busca global | Rust | Lê os documentos abertos pelas cópias instantâneas (fonte única do texto) |
| Criar, renomear, mover | Rust | Operações por descritor, sem a corrida das APIs por caminho |
| Mover para o Lixo | Swift (API nativa), com conferência de identidade pelo Rust antes e depois | Integração com o Finder |
| Mostrar no Finder, ícones, tipos | Swift | Nativo |
| Pedidos de acesso do macOS | Swift apresenta; Rust trata o erro | — |
| Ciclo de vida (abrir e fechar projeto) | Swift avisa; Rust cria e libera recursos | — |
| Base para LSP e ferramentas | Rust tem o modelo | O lançador do ADR 0005 fica no núcleo |

### 4.2. Arranjos

| Arranjo | Resumo | Situação |
| --- | --- | --- |
| **R** — Rust faz tudo (FSEvents por FFI) | Uma fonte da verdade; menos integração nativa (Lixo não nativo, sem bookmarks); `unsafe` do CoreServices | Não descartado |
| **H** — Rust dono do modelo; Swift adaptador do sistema | Uma fonte da verdade no núcleo; integração nativa completa; reconciliação testável; sem `unsafe` novo para observar | **Hipótese preferida pelo fundador, não aprovada** |
| **S** — Swift faz tudo | Mais nativo; o núcleo, o LSP e as ferramentas dependeriam do Swift; segurança das operações menor (APIs por caminho) | Não recomendado |

**[Recomendação]** H. Pontos frágeis: o Lixo (API por caminho), o custo de listar no Rust e a ordenação do Finder. [Fato]: o desenho atual dos documentos (D2: Swift observa por kqueue, núcleo decide por `DiskStatus`) já segue o padrão H.

---

## 5. FSEvents e reconciliação

### 5.1. Garantias documentadas (`FSEvents.h`, SDK desta máquina)

- O propósito declarado é indicar **quais pastas reler**, em lote. Os marcadores são **apenas dicas**; o fluxo **não** é um registro reproduzível; o disco pode mudar logo depois de conferido.
- Eventos por pasta por padrão; por item com `FileEvents` ("significativamente mais eventos"); identificador do arquivo e docID com dados estendidos (`UseExtendedData` 10.13+, `WithDocID` 10.15+).
- Latência agrupa eventos; `NoDefer` entrega o primeiro imediatamente (recomendado para apps interativos).
- Número de evento crescente e global; por caminho, é o do evento **mais recente** naquela pasta.
- `MustScanSubDirs`: reler a subárvore. `UserDropped`/`KernelDropped`: reler **tudo** o que o fluxo observa; o caminho pode ser `/`. A perda mais provável é do lado do cliente.
- `WatchRoot` → `RootChanged` (número zero, caminho original). Para acompanhar a raiz, abrir a pasta antes e usar `F_GETPATH`.
- `Mount`/`Unmount` dentro da hierarquia: não percorrer às cegas.
- `FSEventStreamStop`: o callback não é mais chamado depois que retorna.
- Número do último evento só vale com o UUID do banco do volume; `EventIdsWrapped` invalida números antigos.
- Exclusões no fluxo: **no máximo 8 pastas**.

### 5.2. Hipóteses a validar

Marcadores acumulados num mesmo caminho; ordem dentro de um lote; renomeação em dois eventos e em lotes diferentes; identificador presente em itens removidos; o docID sobrevive a salvamentos atômicos; latência real e frequência de perdas em tempestades; comportamento em rede, exFAT e volumes de terceiros (lembrança: rede só vê mudanças da própria máquina); forma dos caminhos (links, ligações internas do APFS); maiúsculas e normalização Unicode; detectar raiz apagada pelo descritor; latência se os documentos abertos dependessem só do FSEvents.

### 5.3. Desenho proposto — [Recomendação]

1. **Receber** (rápido, sem disco): marcar pastas "sujas" num conjunto; nada pesado no tratamento dos eventos (evita a perda causada pelo próprio cliente).
2. **Identificar**: mapear para o nó conhecido; classificar (pasta, subárvore, raiz, montagem; dicas de identificador).
3. **Confirmar**: trabalhador de baixa prioridade relê, em fatias, só o que o modelo conhece (pastas listadas ou indexadas) e compara por nome, tipo e identificador.
4. **Publicar**: nova geração da árvore; a interface recebe mudanças pequenas, com limite de frequência, aplicadas só às pastas expandidas de cada janela.

| Situação | Ação |
| --- | --- |
| Evento numa pasta conhecida | Reler a pasta (ou conferir os itens citados) |
| `MustScanSubDirs` | Reler a subárvore conhecida |
| `UserDropped`/`KernelDropped` | Reler tudo o que é conhecido |
| `RootChanged` | Conferir identidade: movida → recriar o fluxo e reler; trocada → projeto novo; sumiu → indisponível |
| Volume desmontado e montado | Conferir identidade; reler tudo o que é conhecido |
| Um `.gitignore` mudou | Reavaliar exclusões da subárvore; percorrer pastas que deixaram de ser ignoradas |
| Inconsistência percebida | Reler a subárvore |
| Volume sem suporte confiável | Releitura periódica e ao voltar ao app, **com estado visível** |

Renomeações [Orientação do fundador]: **não depender só do identificador** (hard links, salvamentos atômicos, substituições, volumes limitados). Interpretações a partir da listagem: criação; exclusão (com período curto de "removidos recentes" antes de concluir); renomeação ou movimentação (mesmo identificador); **substituição** (mesmo nome, identificador novo — não é exclusão); pasta renomeada (move a subárvore).

Eventos atrasados [Recomendação]: ordem de encerramento (parar e invalidar o fluxo → marcar o projeto encerrado → cancelar trabalhadores → liberar o modelo); **geração do projeto** que nunca se repete em cada lote e resultado; a interface ignora notificações de projetos ou janelas que não existem mais.

Dimensionamento [Recomendação]: tempestades esperam um período de calma, com teto de tempo para mudanças contínuas; pastas enormes conferidas por item quando possível; interface com no máximo cerca de 10 atualizações por segundo; **medição obrigatória** da digitação p99 durante tempestades, índice, busca e alternância de documentos, comparada com `main`.

Estados visíveis [Orientação do fundador]: **atualizado, verificando, indisponível, possivelmente desatualizado**; o Puga não promete tempo real onde o sistema não garante.

Estados intermediários [Orientação do fundador]: não apresentar exclusões falsas durante salvamentos atômicos, Git e extrações. Uma **segunda conferência** antes de consequências visíveis em documentos abertos é prudente, mas **custo, condições e alternativas melhores ainda precisam ser entendidos** [Pendente].

### 5.4. Alternativas de observação — [Pendente]

| Alternativa | Situação |
| --- | --- |
| O1 — eventos por pasta | Em aberto |
| O2 — eventos por item com identificador | Em aberto |
| O3 — híbrido adaptativo | Interessante; **complexidade não assumida como compensada** [Orientação do fundador]; comparar cenários reais |
| O4 — releitura periódica | Plano B para volumes sem suporte |
| Documentos abertos | **Manter o kqueue atual** enquanto se investiga se o FSEvents o substitui; não unificar só por uniformidade [Orientação do fundador] |
| Exclusões nativas do fluxo (máx. 8) | Em aberto |
| Guardar o número do último evento por projeto (detectar mudanças com o Puga fechado, útil ao ADR 0005) | Em aberto — decisão de privacidade |

---

## 6. Segurança nas operações e contenção de caminhos

### 6.1. Quatro tipos de ameaça

| Tipo | Objetivo realista |
| --- | --- |
| A — erro acidental | Garantir muito: validações, nunca sobrescrever, Lixo |
| B — corrida benigna (Git, build, sincronização, outro editor) | Garantir bastante: agir sobre o objeto validado, revalidar, falhar sem estrago, convergir pela reconciliação |
| C — conteúdo malicioso no projeto (links para `~/.ssh`, Unicode enganoso, FIFOs, aninhamento profundo) | Garantir bastante: a ameaça mais realista |
| D — processo malicioso do mesmo usuário | **Não piorar** (o Puga não vira intermediário enganado); detectar trocas; sem promessa absoluta (risco residual 6 do ADR 0005) |

### 6.2. Base proposta — [Princípio de desenho] + [Recomendação]

**Descida por descritores, componente a componente** (`openat` com `O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC` a cada pasta; ação final com as variantes `*at` relativas à pasta pai), conferindo a identidade de cada passo com a do modelo e abortando se algo foi trocado. As opções recentes do kernel (`O_RESOLVE_BENEATH`, `AT_RESOLVE_BENEATH`, `RENAME_RESOLVE_BENEATH`, `*_NOFOLLOW_ANY`) são **reforço ou simplificação possíveis**, **sem dependência delas** antes de confirmar disponibilidade e comportamento no macOS 15 [Orientação do fundador], incluindo o risco [Hipótese] de uma opção desconhecida ser ignorada em silêncio por um sistema mais antigo (o valor de `O_RESOLVE_BENEATH` coincide com o antigo `FMARK`).

Limite [Documentado/derivado]: um descritor garante a operação **no mesmo objeto**, não que ele **continue dentro da raiz** (uma pasta movida para fora depois de aberta) — aceitável para B; limite contra D.

### 6.3. APIs relevantes (manual e SDK do macOS 26.7; versões no 15 a confirmar)

`openat`; `O_NOFOLLOW` (último componente); `O_NOFOLLOW_ANY` (caminho inteiro); `O_RESOLVE_BENEATH`; `O_DIRECTORY`; `O_EXCL` (falha até sobre link que aponta para nada); `O_UNIQUE`/`AT_UNIQUE` (hard links); `O_CLOEXEC`; `O_NONBLOCK`; `O_EVTONLY`; `fstatat` com `AT_SYMLINK_NOFOLLOW(_ANY)`/`AT_RESOLVE_BENEATH`; `mkdirat`; `unlinkat` com `AT_REMOVEDIR`, `AT_NODELETEBUSY`; `renameat` (**sobrescreve**); `renameatx_np` com `RENAME_EXCL`/`RENAME_SWAP` (**só onde o volume declara a capacidade**, `VOL_CAP_INT_RENAME_EXCL`/`_SWAP`), `RENAME_NOFOLLOW_ANY`, `RENAME_RESOLVE_BENEATH`; `linkat`+`unlinkat`; `F_GETPATH`/`F_GETPATH_NOFIRMLINK`; `getattrlist` (`ATTR_CMN_FILEID`; `ATTR_CMN_DOCUMENT_ID` — documentado: "sobrevive a salvamentos seguros", mas [Hipótese] pode ser zero na maioria dos arquivos); `FileManager.trashItem` (por caminho; devolve o destino; o nome pode mudar); `NSWorkspace.recycleURLs` (assíncrono, "como o Finder"); `NSFileCoordinator` (cooperativo); `flock` (consultivo).

### 6.4. Operações — [Recomendação]

| Operação | Mecanismo | Pendências |
| --- | --- | --- |
| Criar arquivo | `openat(…, O_CREAT \| O_EXCL \| O_NOFOLLOW \| O_CLOEXEC)` | — |
| Criar pasta | `mkdirat` | — |
| Criar com conteúdo | Temporário na mesma pasta → gravar → sincronizar → publicar com `RENAME_EXCL` (ou `linkat`) | — |
| Renomear/mover no volume | `renameatx_np` com `RENAME_EXCL` | Volume sem `RENAME_EXCL` [Pendente] |
| Só maiúsculas, normalização Unicode | — | [Hipótese] `RENAME_EXCL` recusa; testar |
| Mover entre volumes | Copiar → sincronizar → conferir → origem para o Lixo (nunca zero cópias) | Oferecer ou só copiar [Pendente] |
| Lixo | API nativa + conferência de identidade antes e depois; corrida **detectada**, item **recuperável** | `trashItem` ou `recycleURLs`; "Devolver" do Finder; volumes sem Lixo [Pendente] |
| Exclusão definitiva | Nunca pelo explorador sem confirmação explícita | — |

Permissões e falhas [Recomendação]: informar sem contornar (nunca senha de administrador, nunca mudar permissões); pastas protegidas pelo sistema explicadas; volume desmontado → indisponível; disco cheio sem arquivo final parcial; operações com vários itens informam o resultado de cada um; reler pastas envolvidas depois de qualquer falha.

O que se pode garantir: nunca sobrescrever (ou recusar onde o volume não permite); nunca seguir links para fora da raiz nas operações; agir sobre o objeto validado ou abortar; nada parcial com nome final; exclusão nunca definitiva sem confirmação; convergência do modelo. O que **não** se pode garantir: imunidade a mudanças logo depois; proteção contra processo do mesmo usuário; ausência de corrida no Lixo (só detecção); atomicidade de vários arquivos; mesmo comportamento em rede e volumes não APFS; isolamento de hard links. A interface **não promete** além disso.

### 6.5. Achado registrado — **sem correção autorizada**

[Fato] `Document::open` (`core/src/document.rs`, bloco 1) confere o tipo pelo caminho (`fs::metadata`) antes de `File::open`; há uma pequena janela de corrida em que o arquivo pode ser trocado por um FIFO e a abertura bloquear. A identidade é conferida depois pelo descritor. A forma robusta seria abrir com `O_NONBLOCK | O_NOFOLLOW` e conferir o tipo pelo descritor. **Mantido apenas como registro.**

### 6.6. Pendências de segurança — [Pendente]

Hard links; volumes sem `RENAME_EXCL`; movimentação entre volumes; `trashItem` × `recycleURLs`; volumes sem Lixo; descritores abertos por projeto × por operação (descritores comuns podem impedir ejetar volumes [Lembrança]; uso de `O_EVTONLY` como descritor de pasta a investigar).

---

## 7. Classificação de arquivos e exclusões

### 7.1. Fatos do `.gitignore` (manual do Git 2.56.1)

Precedência: linha de comando; `.gitignore` da pasta e acima até o topo da árvore de trabalho (o mais fundo vence); `$GIT_COMMON_DIR/info/exclude`; `core.excludesFile` (padrão `$XDG_CONFIG_HOME/git/ignore` ou `~/.config/git/ignore`). Dentro de um nível, vence o último padrão. Sintaxe: `*`, `?`, intervalos, `**`, âncoras por `/` no começo ou meio, `/` final só pastas, `\`, comentários, espaços finais. **Negação não inclui de novo o que está em pasta excluída.** Regras de fora da árvore valem como se estivessem na raiz. **O Git não segue links ao ler `.gitignore`.** **Arquivos rastreados não são afetados.** `core.ignoreCase` é ligado em volumes que não diferenciam maiúsculas.

### 7.2. Classificador central no núcleo — [Orientação do fundador] (preservar a possibilidade) + [Recomendação]

Informações por caminho: pertença (raiz ou externo); tipo (arquivo, pasta, link com alvo dentro/fora, outro); acesso (legível, sem permissão, erro, indisponível); interno de controle de versão; oculto (nome, marcação do Finder); exclusão (origem, arquivo, linha, padrão; incluído de novo por negação; herdado de pasta excluída); conteúdo (desconhecido, texto, binário, grande demais); estado no índice; rastreado pelo Git (desconhecido hoje); **geração das regras**.

| Consumidor | Filtro |
| --- | --- |
| Explorador | Tudo menos `.git` e afins (e ocultos conforme preferência); estados para visual e explicação |
| Abertura rápida | Incluídos e ocultos; abertos e recentes sempre; ignorados conforme seção 8.3 |
| Busca global | Conforme o alcance; sem binários, sem grandes demais, nunca `.git`; resumo do que ficou de fora |
| Símbolos (futuro) | Incluídos por padrão; documentos abertos sempre |
| LSP e ferramentas (futuro) | Pertença e raiz definem o que pode ser enviado; padrões de observação aplicados **sobre** o classificador, nunca fora das raízes |

Limite [Recomendação]: o classificador controla o que **o Puga** lista, indexa, busca e envia. Um servidor de linguagem confiado **lê o disco por conta própria**; o Puga não impõe exclusões a ele (coerente com o ADR 0005: confiar não é sandbox).

### 7.3. Decisões de regras — [Pendente], com recomendação

| Tema | Alternativas | Recomendação e motivo |
| --- | --- | --- |
| Configuração global | G1 ignorar; G2 só caminho padrão; G3 reproduzir o Git (`~/.gitconfig` com inclusões); G4 exclusões globais do próprio Puga | G1 ou G4 como base (previsíveis); G2 opcional e visível; evitar G3 (complexidade) |
| `.gitignore` sem repositório Git | Aplicar; não aplicar | Aplicar, com indicação visível (sem Git não há o problema dos rastreados) |
| Rastreados e ignorados | Aceitar divergência com mitigações; ler o índice do Git no futuro | Aceitar por ora, com as mitigações da seção 8; leitura do índice é integração com Git (adiada) |
| `gitdir:` (worktrees, submódulos) | Seguir; não seguir | Não seguir sem decisão; se seguir, abertura segura (regular, sem bloqueio, com limite) |
| Mecanismo de regras | I1 `ignore` inteiro; I2 só o matcher do `ignore` + percurso próprio por descritor; I3 `globset` + semântica própria; I4 tudo próprio; I5 só exclusões do Puga | **Percurso próprio por descritor** em qualquer caso (o percurso do `ignore` trabalha por caminho [Hipótese]); entre I2, I3 e I4, decidir após comparar fidelidade, dependências e desempenho. **Nenhuma dependência autorizada.** |
| Referência de fidelidade nos testes | `git check-ignore` só no ambiente de testes; tabela de casos fixos | Em aberto (o produto nunca executa o Git) |
| Heurísticas por nome (`node_modules` sem `.gitignore`) | Excluir sozinho; perguntar de forma visível | Perguntar uma vez, guardar nas preferências do Puga (fora do projeto) |
| Busca em andamento quando as regras mudam | Refazer; avisar | Em aberto |

Pontos sobre o crate `ignore` a confirmar [Lembrança, a confirmar]: `require_git` (só aplica `.gitignore` dentro de repositório); localização do arquivo global lendo a configuração do Git; leitura de `.ignore`/`.rgignore`; opção de maiúsculas; licenças (Unlicense OR MIT; transitivas MIT OR Apache-2.0); várias transitivas já presentes (`regex-automata`, `memchr`, `aho-corasick`).

Regras como entrada não confiável [Recomendação]: limite de tamanho e quantidade; abrir sem seguir links e sem bloquear; padrões inválidos ignorados; matcher **linear** (evitar tempo exponencial com `**`).

Várias raízes [Recomendação]: regras por raiz; raiz externa não indexa a subárvore de uma raiz interna; repositórios aninhados com escopo próprio [Hipótese a testar]; regras globais e do Puga valem para todas.

---

## 8. Experiência: explorador, abertura rápida e busca

### 8.1. Explorador — [Recomendação]

| Estado | Sinal único |
| --- | --- |
| Normal | Nenhum |
| Ignorado | Nome em cor secundária |
| Oculto (visível) | Nenhum (o ponto no nome já indica) — para não confundir com ignorado |
| Sem acesso | Selo de cadeado do sistema |
| Não indexado ainda | Nenhum por linha; indicador geral no rodapé da barra lateral |
| Pasta carregando | Progresso só na linha expandida |

- Pasta ignorada expande normalmente (conteúdo esmaecido); vazia mostra "Pasta vazia"; sem acesso mostra "Sem permissão" ou "Volume indisponível" — **nunca parece vazia**.
- Explicação em três camadas: dica ao passar o ponteiro ("Corresponde à regra `node_modules/` em `.gitignore`, linha 12"); faixa no rodapé para o item selecionado; ação "Mostrar a regra" que abre o arquivo de regras na linha. VoiceOver com o estado no rótulo e a regra como ajuda.
- **Redação:** "corresponde à regra de exclusão" em vez de "ignorado pelo Git" (o Puga não sabe o que está rastreado).
- Arquivo ignorado aberto explicitamente: abre normalmente; **pertença ≠ exclusão** (continua do projeto).

### 8.2. Busca global — [Recomendação]

- **Dois alcances + "nesta pasta"**: "Projeto" (padrão); "Tudo nas raízes" (+ ignorados e exclusões do usuário; nunca `.git`, nunca fora das raízes, nunca links para fora); "Nesta pasta" (tudo na pasta escolhida, mesmo ignorada). Princípio: **uma escolha explícita do usuário vence a exclusão**. Um terceiro modo acrescentaria pouco (ocultos já entram; binários e `.git` ficam sempre fora).
- **Seletor visível** junto ao campo, destacado quando fora do padrão; duração do alcance em aberto.
- **Resumo**: resultados, arquivos pesquisados, e o que ficou de fora — **pastas ignoradas por nome** (contar arquivos exigiria percorrê-las), arquivos ignorados soltos, binários, grandes demais, sem acesso; com a ação "Incluir os ignorados".
- **Ampliar sem perder contexto**: mantém texto, resultados, seleção e rolagem; pesquisa só o que faltava; seção "Em arquivos ignorados" esmaecida; progresso e cancelamento.

### 8.3. Abertura rápida — [Recomendação]

Mais simples, sem seletor: documentos abertos e recentes primeiro (externos numa seção separada); índice do projeto; ignorados soltos (como `.env`) marcados e no fim, sem custo, ou só sob pedido [Pendente]; linha "Procurar também dentro das pastas ignoradas" quando há poucos resultados; **navegação por caminho** ao digitar `/` (lista a pasta real, sem índice, sem exclusões).

### 8.4. Casos testados mentalmente

| Caso | Comportamento esperado | Situação problemática |
| --- | --- | --- |
| `node_modules` | Esmaecido, recolhido, não percorrido; "Buscar nesta pasta" ou caminho na abertura rápida | "Incluir ignorados" no projeto inteiro pode percorrer 100 mil arquivos: progresso, cancelamento, limites; aviso prévio em aberto |
| `target` (Rust) | Idem; binários e limites de tamanho essenciais | [Hipótese] Cargo pode criar `.gitignore` dentro de `target` |
| Sem Git, com `.gitignore` | Aplicar e indicar | — |
| Rastreado e ignorado | Esmaecido e fora da busca normal — **errado em relação ao Git**; mitigado (visível, explicado, resumo) | Só a leitura do índice do Git resolve |
| `.env` ignorado | Encontrado sem percorrer nada (pasta já listada); conteúdo fora da busca normal (bom para segredos) | Se ocultos ficarem escondidos por padrão, o `.env` some do explorador; envio de ignorados abertos a servidores (futuro) em aberto |
| Arquivo em pasta gerada (`dist/…`) | Expandir, caminho na abertura rápida, "Buscar nesta pasta" | — |
| Dezenas de milhares de ignorados | Custo quase zero no uso normal | Custo só sob pedido; `.gitignore` estilo "ignorar tudo e incluir algumas" deixa a raiz quase toda esmaecida (explicado pela dica) |

---

## 9. Impactos transversais

### 9.1. Desempenho (R1, R2, R3)

- Nada do workspace no caminho da tecla. Riscos: trabalho de fundo disputando CPU (prioridade baixa, limite de threads); várias visualizações vivas do mesmo documento (**a visualização com foco é redesenhada no caminho da tecla; as demais no ciclo seguinte, agrupadas** [Recomendação]); trocar de aba e de janela; reconciliação em tempestades.
- **Medições obrigatórias**, alternando com `main`: digitação p99 com índice de 100 mil arquivos sendo montado, com busca global, durante tempestades de eventos, alternando documentos, com o mesmo documento visível em duas e em quatro janelas.
- R1 (segmentação) e R2 (rolagem horizontal) não são afetados diretamente; a barra lateral só reduz a largura da área de texto. **Critérios inalterados.**
- Memória: árvore e índice num lado só (Rust); Swift só com as pastas expandidas por janela; nada persistido além de recentes e restauração.

### 9.2. Acessibilidade

Cada visualização é uma área de texto própria para o VoiceOver; a com foco anuncia a edição, as outras só o valor mudado [Recomendação]; explorador com estado no rótulo e regra como ajuda; abertura rápida e resultados acessíveis; foco e navegação entre divisões; **validação manual com o VoiceOver** nos elementos novos (lição do bloco 4, cuja validação dos elementos novos continua pendente).

### 9.3. IME

- O texto marcado continua fora do núcleo, por visualização (E6). Outra janela editando o documento durante uma composição: o ponto da composição é **ancorado e deslocado**; se o trecho que o contém for apagado, vai para o início do trecho; **nunca confirmar nem descartar automaticamente** [Recomendação; integridade acima da sincronização visual — Orientação do fundador].
- **Salvar em outra janela durante uma composição pendente** — **em aberto, contrato E6 inalterado** [Orientação do fundador]. Alternativas para investigar: (a) salvar o confirmado e indicar a composição pendente na outra janela; (b) aguardar o término da composição; (c) pedir confirmação. Requisito: preservar a composição e não dar impressão falsa do que foi gravado.
- [Hipótese] Reação dos métodos de entrada reais quando as posições mudam durante a composição (`invalidateCharacterCoordinates`): só teste com teclado real responde.

### 9.4. Edição e desfazer

Seleção passa a ser **da visualização** ([Fato]: hoje é uma por documento no núcleo — muda um contrato do núcleo); histórico por documento com fronteira de agrupamento entre visualizações; seleção restaurada na janela que desfaz; demais deslocadas; "modificado", salvar e recarregar são do documento; **fechar uma visualização não fecha o documento** (a pergunta de salvar só na última visualização ou ao fechar o projeto); **cópia de recuperação passa a ser por documento** ([Fato]: hoje é por janela); **destaque de sintaxe por região** ([Fato]: hoje o núcleo guarda os estilos do último trecho pedido — duas visualizações em regiões distantes conflitam).

### 9.5. LSP e ferramentas (futuro)

O workspace fornece raízes com identidade, pertença dinâmica (um documento só vai a um servidor quando vira membro, e nunca antes), observação de arquivos (o servidor não precisa observar por conta própria), texto pelas cópias instantâneas, contexto da raiz de origem em toda execução (ADR 0005), descritores com `O_CLOEXEC`. Concorrência por threads e canais é compatível com a proposta da PoC-5 (não aprovada). Documentos de um projeto fechado perdem os serviços dele (seção 2.5). Envio de arquivos ignorados abertos aos servidores: [Pendente, futuro].

---

## 10. Principais trade-offs

| Trade-off | Lado A | Lado B | Posição da análise |
| --- | --- | --- | --- |
| Nativo × controle (abas) | Abas nativas (N, N+S) | Abas próprias (P) | N+S, se as investigações confirmarem isolamento e sincronização |
| Uma fonte da verdade × integração nativa (arquivos) | Rust dono do modelo | Swift dono de tudo | H: modelo no Rust, superfícies no Swift |
| Precisão × volume de eventos | Eventos por item | Eventos por pasta | Decidir medindo (O1–O3) |
| Prevenção × detecção (Lixo) | Lixo próprio por descritor (sem "Devolver") | API nativa por caminho com conferência | API nativa: a corrida é rara e o resultado é reversível |
| Fidelidade ao Git × dependências | Crate `ignore` | Implementação própria | Percurso próprio por descritor; matcher a decidir |
| Previsibilidade × fidelidade ao usuário (regras globais) | Ignorar a configuração do Git | Reproduzir o Git | Exclusões do próprio Puga ou nenhuma global; caminho padrão do Git só como opção visível |
| Ruído × completude (busca) | Excluir ignorados | Incluir tudo | Excluir por padrão, mas sempre dizer o que ficou de fora e oferecer ampliar |
| Simplicidade × liberdade (várias janelas) | Um arquivo num lugar só (hoje) | Visualizações independentes do mesmo documento | Visualizações, com seleção por visualização e histórico por documento |
| Integridade × sincronização imediata (IME) | Preservar a composição | Refletir a edição na hora | Integridade primeiro |

---

## 11. Registro de decisões que precisam de aprovação do fundador antes de qualquer implementação

Nenhuma está aprovada. "Bloqueia" indica o que não deveria começar sem a decisão.

| ID | Decisão | Alternativas | Recomendação | Bloqueia |
| --- | --- | --- | --- | --- |
| D-W1 | Modelo de quatro camadas como base | Adotar; manter um documento por janela | Adotar | Todo o workspace e a edição em várias janelas |
| D-W2 | Várias janelas do mesmo projeto na primeira versão | Já na primeira; depois, com o modelo preparado | Modelo preparado desde o início; entrega conforme custo medido | Escopo da primeira versão |
| D-W3 | Abas e divisões | N, N+S, P, W | N+S, condicionada às investigações da seção 3 | Interface de janelas |
| D-W4 | Arranjo Swift/Rust | R, H, S | H | Arquitetura do sistema de arquivos |
| D-W5 | Observação: granularidade | O1, O2, O3 | Decidir por medição | Reconciliação |
| D-W6 | Documentos abertos: kqueue ou FSEvents | Manter kqueue; unificar | Manter enquanto se investiga | — |
| D-W7 | Número do último evento por projeto | Guardar; não guardar | Não guardar por ora (privacidade); reavaliar com o ADR 0005 | Detecção de mudanças com o Puga fechado |
| D-W8 | Segunda conferência antes de consequências em documentos abertos | Adotar; outra estratégia | Investigar custo e alternativas | Avisos de exclusão |
| D-W9 | Base de segurança das operações | Descida por descritores; opções do kernel | Descritores como base; kernel só como reforço confirmado no macOS 15 | Operações de arquivo |
| D-W10 | Descritores de raiz | Por operação; mantidos abertos | Por operação | Ejetar volumes; desempenho |
| D-W11 | Volumes sem `RENAME_EXCL` | Recusar; `linkat`+`unlinkat`; conferir e avisar | Recusar ou `linkat` (só arquivos) | Renomear em exFAT, rede |
| D-W12 | Mover entre volumes | Oferecer (copiar e mandar a origem ao Lixo); só copiar | Em aberto | Arrastar entre volumes |
| D-W13 | Lixo | `trashItem`; `recycleURLs` | API nativa com conferência; escolher após investigar "Devolver" | Excluir pelo explorador |
| D-W14 | Volumes sem Lixo | Exclusão definitiva com confirmação; recusar | Em aberto | Excluir em rede e pendrives |
| D-W15 | Hard links | Avisar; recusar destrutivas; ignorar | Em aberto | — |
| D-W16 | Configuração global de exclusões | G1, G2, G3, G4 | G1 ou G4; G2 opcional e visível | Classificador |
| D-W17 | `.gitignore` sem Git | Aplicar; não | Aplicar com indicação | Classificador |
| D-W18 | Rastreados e ignorados | Aceitar com mitigação; ler índice do Git | Aceitar por ora | — |
| D-W19 | `gitdir:` | Seguir; não | Não seguir | — |
| D-W20 | Mecanismo de regras | I1–I5 | Percurso por descritor; matcher a decidir (sem dependência autorizada) | Classificador |
| D-W21 | Git como referência nos testes | Sim (só testes); tabela fixa | Em aberto | Testes de fidelidade |
| D-W22 | Pastas pesadas sem `.gitignore` | Heurística silenciosa; pergunta visível | Pergunta visível | Índice |
| D-W23 | Ocultos no explorador | Visíveis (menos `.git`); escondidos | Visíveis | Explorador |
| D-W24 | Visual de ignorados × ocultos; opção de esconder ignorados | — | Nome esmaecido para ignorados; nada para ocultos; esmaecidos por padrão | Explorador |
| D-W25 | Alcances da busca | Três modos; dois + "nesta pasta"; filtros | Dois + "nesta pasta" | Busca global |
| D-W26 | Duração do alcance ampliado | Por busca; por painel; por janela; por projeto | Por painel aberto, destacado | Busca global |
| D-W27 | Aviso antes de busca grande nos ignorados | Avisar; só progresso | Em aberto | Busca global |
| D-W28 | Ignorados soltos na abertura rápida | Sempre (marcados, no fim); sob pedido | Sempre, marcados | Abertura rápida |
| D-W29 | Navegação por caminho na abertura rápida | Sim; não | Sim | Abertura rápida |
| D-W30 | Busca em andamento quando regras mudam | Refazer; avisar | Em aberto | Busca global |
| D-W31 | Salvar durante composição em outra janela | Alternativas (a), (b), (c) da seção 9.3 | Investigar; **E6 inalterado** | Várias janelas com IME |
| D-W32 | Atalhos (abertura rápida, histórico, foco da barra lateral) e Return no explorador | — | Em aberto | Interface |
| D-W33 | Restauração de sessões | Do sistema; própria | Do sistema, com o mínimo, nunca conteúdo | Restauração |
| D-W34 | Recentes | Do sistema; própria; as duas | As duas, a própria como verdade | Recentes |
| D-W35 | Raízes recusadas do ADR 0005 (`/`, pasta do usuário, `~/Developer`) | Abrir restrito sem indexar; não abrir | Abrir restrito sem indexar nem buscar sozinho — **interpreta um ADR aprovado** | Abrir pasta |
| D-W36 | Substituir em vários arquivos | Agora; depois com desenho próprio | Depois | — |
| D-W37 | Ignorados abertos e servidores de linguagem | Enviar; não enviar | Em aberto (futuro) | LSP |
| D-W38 | Dependências (se alguma for considerada) | `ignore` e transitivas; `globset`; `notify`; nenhuma | Nenhuma autorizada; pedir só após auditoria e se a alternativa própria não compensar | — |

Antes de qualquer implementação, também seria necessário: um **ADR do workspace** (só depois das decisões acima) e a autorização explícita de uma PoC (seção 13).

---

## 12. Riscos identificados (consolidados)

1. Seleção por visualização muda um contrato do núcleo; cópia de recuperação e destaque de sintaxe também precisam mudar de escopo.
2. Custo da tecla crescer com o número de visualizações vivas (R3).
3. Abas nativas: mistura de projetos pelo sistema; avisos de grupo pouco confiáveis; sem aba de pré-visualização.
4. Tratamento lento de eventos provocando perda; tempestades sem fim.
5. Interpretar "ilegível" como "apagado"; estados intermediários gerando avisos falsos.
6. Renomeações não pareadas (perda de estado visual, avisos indevidos); hard links; identidade de documento instável em salvamentos atômicos.
7. Nós fantasmas por maiúsculas e normalização Unicode; forma dos caminhos nos eventos.
8. Lotes atrasados aplicados a projetos encerrados.
9. Volumes de rede silenciosamente desatualizados.
10. Corrida entre conferir e agir nas APIs por caminho; pasta movida para fora da raiz enquanto o descritor está aberto (limite contra D).
11. Abertura bloqueando num FIFO (janela pequena no código atual — achado registrado).
12. Volumes sem `RENAME_EXCL`; renomeação só de maiúsculas; movimentação entre volumes em vários passos.
13. Corrida no Lixo (detectável e reversível); "Devolver" do Finder incerto.
14. Opções do kernel ausentes ou ignoradas em silêncio no macOS 15.
15. Descritores impedindo ejetar volumes; descritores vazando para processos filhos.
16. Arquivos rastreados e ignorados escondidos da busca normal.
17. `.gitignore` malicioso escondendo arquivos; `gitdir:` apontando para fora da raiz; regras patológicas.
18. Busca ampla nos ignorados percorrendo centenas de milhares de arquivos.
19. Interface prometendo mais do que se pode garantir.
20. Servidores de linguagem confiados lendo o disco sem respeitar as exclusões do Puga.
21. Composição de IME afetada por edições em outra janela; salvamento dando impressão falsa do que foi gravado.
22. Pedidos de acesso do macOS a pastas protegidas ao abrir ou restaurar projetos.

---

## 13. Questões sem resposta e investigações necessárias

**Ainda sem resposta do fundador** — todas as decisões da seção 11.

**Investigações práticas (dependem de autorização de uma PoC; nenhuma foi iniciada):**

1. Abas nativas: isolamento de grupos entre projetos, avisos de grupo, arrastar entre janelas e monitores, VoiceOver, foco entre divisões, custo de várias superfícies de texto, troca de aba.
2. Listagem de 100 mil entradas (uma pasta e milhares de pastas) em Rust e em Swift; ordenação do Finder.
3. `NSOutlineView` com 100 mil linhas, inclusive com o VoiceOver.
4. FSEvents: marcadores acumulados, ordem, renomeação em dois eventos, identificador em removidos, docID em salvamentos atômicos, latência, perdas em tempestades (`git checkout`, `npm install`), raiz movida e desmontada, forma dos caminhos, maiúsculas e normalização, rede e exFAT; comparação com o kqueue para documentos abertos.
5. O1 × O2 × O3 em cenários reais.
6. `ATTR_CMN_DOCUMENT_ID` / `NSURLDocumentIdentifierKey`: atribuição e garantias reais no APFS.
7. Opções `*_RESOLVE_BENEATH` e `*_NOFOLLOW_ANY` no macOS 15, com teste de "ignorada em silêncio".
8. `RENAME_EXCL` por tipo de volume; renomeação só de maiúsculas; normalização Unicode.
9. `O_EVTONLY` como descritor de pasta; descritores e ejetar volumes.
10. "Devolver" no Finder para `trashItem` e `recycleURLs`; volumes sem Lixo.
11. Índice e abertura rápida com 100 mil caminhos; busca em ~1 GB; classificação de 100 mil caminhos em cada alternativa de regras.
12. Fidelidade das regras de exclusão (negação, `**`, regras aninhadas, `core.ignoreCase`, repositórios aninhados).
13. Comportamento do crate `ignore` (`require_git`, arquivo global, percurso por caminho), se for considerado.
14. `callback_interface` do UniFFI no produto, ou o padrão atual de consulta.
15. Pedidos de acesso do macOS a pastas protegidas para um app sem App Sandbox.
16. Métodos de entrada reais com posições mudando durante a composição.
17. **Digitação p99** com índice, busca, tempestades, alternância de documentos e o mesmo documento em duas e quatro janelas, alternando com `main`.

---

## 14. Retomada sugerida (sem compromisso e sem início)

1. Revisar este documento e decidir os itens da seção 11 que fixam a experiência (D-W1 a D-W3, D-W23 a D-W29) e a arquitetura (D-W4, D-W9, D-W16, D-W20).
2. Autorizar, se for o caso, uma PoC-W com o escopo da seção 13.
3. Só então: ADR do workspace e plano de blocos de implementação.
