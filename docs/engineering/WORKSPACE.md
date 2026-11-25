# Desenho do workspace e do modelo de projetos — PROPOSTA

- **Status:** **PROPOSTA para análise conjunta. Nada aqui está aprovado.** Nenhuma decisão foi formalizada, nenhum ADR foi alterado e nenhuma dependência foi acrescentada. Onde há uma recomendação, ela é só isso; a decisão é do fundador.
- **Data:** 2026-11-25
- **Situação (2026-11-25, depois do Bloco 8, P0):** documento **histórico**, mantido como registro da proposta inicial. Já foi revisto pela [consolidação](WORKSPACE-consolidacao.md), que prevalece onde os dois divergem. As decisões de produto da parte 1 do workspace (abrir pasta e explorador somente leitura) foram aprovadas pelo fundador e estão no [ADR 0006](../decisions/0006-project-explorer.md), que prevalece sobre ambos no que decide. Todas as decisões do ADR estão tomadas, inclusive a T3 (FSEvents nos projetos comuns, kqueue por pasta expandida nas pastas amplas, seção 6.2); falta a confirmação do texto final. Pontos deste documento **superados**:
  - ordenar no núcleo (seção 2.2): a ordem do Finder fica no Swift (ADR 0006, D2 e T2; a P0 mostrou que não dá para reproduzi-la no Rust);
  - FSEvents por FFI em `sys.rs` (tabela, W4): a observação fica no Swift, que só repassa eventos (ADR 0006, D2 e T3);
  - lista "sempre escondida" (seção 2.4): `.git` e `.DS_Store`, visíveis sob pedido (ADR 0006, D4);
  - dúvida de leitura do ADR 0005 (seção 6.2): decidida pela leitura (i), com as condições da D7 do ADR 0006.
- **Base:** [ADR 0001](../decisions/0001-text-storage.md) (rope, cópias instantâneas), [ADR 0002](../decisions/0002-rust-swift-boundary.md) (fronteira, dados empacotados, eventos por `callback_interface`), [ADR 0003](../decisions/0003-rendering.md) (superfície de texto, R1–R6), [ADR 0004](../decisions/0004-syntax-and-style-contract.md) (trabalho em segundo plano com revisões), [ADR 0005](../decisions/0005-workspace-trust.md) (confiança de workspace), [avaliação de viabilidade](feasibility-review.md) (D3, D11, D14, D18; seções 2.2, 3.1 e 3.2).
- **Princípios que não mudam:** Privacidade > Desempenho > Nativo > Navegação; o núcleo é a única fonte do texto dos documentos; a digitação nunca espera por trabalho de fundo; nada do projeto executa sem o modelo de confiança; nenhum critério de aceitação é enfraquecido; nenhuma dependência sem justificativa, licença e autorização.

Legenda: **[Fato]** confirmado no código ou nos registros; **[Recomendação]** posição deste desenho; **[Decisão do fundador]** ponto que precisa de escolha; **[Investigar]** depende de medição ou PoC antes de decidir.

---

## 0. Ponto de partida

**[Fato] O que existe hoje (blocos 1–6):**

- Um documento por janela (`DocumentWindowController`), cada um com o próprio histórico de desfazer. As "abas" são as **abas nativas de janela** do macOS: cada aba é uma `NSWindow` com o seu controlador.
- Um arquivo já aberto não é aberto de novo: a janela dele vem para a frente (comparação pelo caminho real, com symlinks resolvidos).
- Recentes: a lista pública do `NSDocumentController` (a mesma do Dock), sem `NSDocument`.
- O painel de abrir escolhe só arquivos (`canChooseDirectories = false`).
- Alterações externas: `FileWatcher.swift` observa **cada arquivo aberto** e a pasta dele com kqueue (`DispatchSource`); os eventos só disparam uma verificação, e quem decide é o núcleo (`DiskStatus`: igual, alterado, apagado ou movido, ilegível), comparando identidade (dispositivo e inode), tamanho e bytes.
- O núcleo lê e grava arquivos com segurança (troca atômica, `F_FULLFSYNC`); chamadas diretas ao sistema só em `core/src/sys.rs`. Só UTF-8 (com ou sem BOM); bytes inválidos são recusados com o deslocamento.
- Busca literal no núcleo, por documento, sobre uma cópia instantânea, em segundo plano, cancelável (D3).
- Recuperação após falha por janela (D2).
- Nenhum conceito de projeto, raiz ou workspace existe no código.

**O que este desenho cobre:** o modelo de workspace, o explorador, o sistema de arquivos, a navegação, a busca global e a base para a confiança e o LSP. **Fora do escopo:** implementar qualquer coisa; o LSP; a interface da confiança (ADR 0005, seção 8: vai a design próprio); terminal, Git e extensões.

---

## 1. Modelo de workspace

### 1.1. O que é um workspace

**[Recomendação]** Um **workspace** é o contexto de trabalho de uma ou mais janelas sobre **um conjunto ordenado de raízes** (pastas). Ele reúne:

| Elemento | Dono | Observação |
| --- | --- | --- |
| Raízes (pastas), com identidade e rótulo | Núcleo (Rust) | Identidade do ADR 0005, seção 3.2 |
| Árvore de arquivos conhecida (sob demanda) | Núcleo | Só o que foi listado; nada persistido |
| Regras de exclusão (ocultos, ignorados) | Núcleo | Seção 5 |
| Índice de caminhos (para abertura rápida e busca) | Núcleo, em segundo plano | Só em memória |
| Documentos abertos que pertencem às raízes | Núcleo (texto) + Swift (janelas) | O texto continua só no núcleo |
| Estado de confiança por raiz | Núcleo (futuro, ADR 0005) | Hoje tudo é "restrito" de fato: nada executa |
| Estado da interface (pastas expandidas, seleção, histórico) | Swift | Restaurável (seção 4.5) |

Um **arquivo aberto sozinho** (fora de qualquer raiz aberta) continua como hoje: janela própria, sem workspace. O ADR 0005 (seção 3.1, item 4) já trata esse caso: edição, destaque e recursos locais, nenhum servidor.

### 1.2. Uma ou várias raízes

| Alternativa | Vantagens | Desvantagens |
| --- | --- | --- |
| **(a) Uma raiz por workspace** | Modelo mais simples; confiança, busca e identidade por uma só pasta | Projetos com código em pastas irmãs exigem várias janelas |
| **(b) Várias raízes desde o início** | Cobre monorepos divididos e projetos irmãos; o ADR 0005 (seção 3.8) já prevê confiança por raiz | Mais estados na interface (várias árvores, conflitos de nome na abertura rápida); operações entre raízes exigem a confiança de todas |
| **(c) Modelo para várias, interface para uma** | O núcleo nasce com uma lista de raízes; a interface da primeira versão abre uma só; acrescentar raízes depois não muda o modelo | Uma parte do modelo fica sem uso visível no começo |

**[Recomendação] (c).** O custo de modelar uma lista é pequeno, e evita refazer a identidade, a busca e a confiança quando houver várias. Toda operação carrega **a raiz de origem** desde já (ADR 0005, seção 3.8, item 3: "toda execução carrega o contexto da raiz que a originou").

**[Decisão do fundador]** Várias raízes visíveis na primeira versão, ou só o modelo preparado?

### 1.3. Workspace, janelas, documentos e abas

Esta é a decisão mais visível do desenho, porque muda a forma da janela.

| Alternativa | Como é | Vantagens | Desvantagens |
| --- | --- | --- | --- |
| **(A) Abas nativas de janela** (como hoje e como o Xcode) | Cada aba é uma `NSWindow` com um documento; todas as janelas do workspace mostram a **mesma** barra lateral (cada janela tem a sua `NSOutlineView`, ligada ao mesmo modelo) | Totalmente nativo: arrastar aba para fora, juntar janelas, ⇧⌘], Mission Control, "Mover aba para nova janela"; o código de documentos e recuperação de hoje continua valendo; precedente do Xcode e do Finder | Uma barra lateral por janela (memória pequena: só as linhas visíveis existem; mas expandir e rolar precisa ser sincronizado pelo modelo); trocar de aba troca a janela inteira; sem "aba de pré-visualização" nativa |
| **(B) Abas próprias dentro de uma janela** (como o VS Code) | Uma janela por workspace, com barra lateral única e uma barra de abas desenhada pelo Puga | Uma só barra lateral; controle total (pré-visualização, fixar, dividir) | Não nativo: reimplementa abas, acessibilidade das abas, arrastar e soltar; dois mecanismos de aba no mesmo app (os arquivos soltos continuariam com abas nativas); contraria o eixo "Nativo" |
| **(C) Janela por workspace, sem abas** (lista "abertos" na barra lateral) | Um documento visível por vez; trocar pela barra lateral ou pela abertura rápida | Simples, nativo, como alguns editores minimalistas | Menos familiar para quem espera abas; voltar ao arquivo anterior depende do histórico |

**[Recomendação] (A).** É a que respeita "Nativo" sem custo de reimplementação, mantém o modelo de documento por janela que já está testado (recuperação, fechar perguntando, histórico próprio) e tem precedente direto no Xcode. A divisão de editor (*split view*, Fase 5) continua possível dentro de cada janela. Riscos a medir: o custo de cada janela ter a própria barra lateral, e o tempo de trocar de aba com uma árvore grande expandida (seção 7.5).

Regras propostas, com (A):

1. Um arquivo dentro de uma raiz aberta abre **como aba de uma janela daquele workspace**; fora de qualquer raiz, em janela própria, como hoje.
2. O arquivo continua aberto **uma vez só** em todo o app (regra atual): pedir de novo traz a aba dele para a frente.
3. Abrir como aba ou como janela continua seguindo a preferência do sistema ("Preferir abas"), com a opção "Abrir em nova janela" disponível (⌥ no clique, como no Finder).
4. Fechar a última janela do workspace fecha o workspace (pergunta pelos documentos não salvos, como hoje).

**[Decisão do fundador]** (A), (B) ou (C).

### 1.4. Abrir, fechar e restaurar projetos

**[Recomendação]**

- **Abrir pasta:** "Abrir…" (⌘O) passa a aceitar pastas além de arquivos; também arrastar uma pasta para o Dock ou para uma janela, e `open -a Puga pasta` pelo terminal. Uma pasta já aberta traz o workspace dela para a frente.
- **Abrir um arquivo de dentro de uma raiz aberta:** vai para aquele workspace (regra 1 acima).
- **Fechar o projeto:** fecha todas as janelas do workspace, perguntando por cada documento alterado (comportamento atual).
- **Raízes que não devem ser abertas como projeto:** ver seção 6.2 (há uma dúvida de leitura do ADR 0005).
- **Restaurar:** seção 4.5.

### 1.5. Projetos recentes

| Alternativa | Vantagens | Desvantagens |
| --- | --- | --- |
| **(a) Lista do `NSDocumentController`** (como os arquivos hoje) | Aparece no Dock e no menu do app sem código extra | [Investigar] se pastas aparecem e se comportam bem nessa lista sem `NSDocument`; não guarda identidade (só URL) |
| **(b) Lista própria** (Application Support, como a recuperação) | Guarda a identidade da raiz (ADR 0005) e um *bookmark* do macOS, que acompanha a pasta movida; o usuário apaga tudo de uma vez | Mais código; não aparece no Dock sozinha |
| **(c) Lista própria e também a do sistema** | Identidade correta + Dock | Duas listas para manter coerentes |

**[Recomendação] (c), com a lista própria como fonte da verdade.** Privacidade: só caminho, identidade e data do último uso; nenhum conteúdo, nenhum nome de arquivo de dentro do projeto; um item "Limpar" apaga as duas; arquivos com permissão 0600 numa pasta 0700, como a recuperação.

---

## 2. Explorador de arquivos

### 2.1. Apresentação

**[Recomendação]** `NSOutlineView` **baseada em views**, dentro de uma `NSSplitView` (ou `NSSplitViewController` com item de barra lateral), como recomendado na avaliação de viabilidade (D3: AppKit para árvores grandes).

- **Fonte de dados própria** (`NSOutlineViewDataSource`), sem `NSTreeController` (que pede a árvore inteira em objetos).
- **Nós leves no Swift:** um identificador do núcleo (número), nome, tipo e marcadores. O núcleo é dono da árvore; o Swift guarda só os nós das pastas expandidas.
- **Altura de linha fixa**, ícones do sistema (`NSWorkspace.icon(for: UTType)`, em cache por tipo, não por arquivo), cor secundária para ignorados.
- **Teclado nativo:** setas, ← e → para recolher e expandir, ⌥→ recursivo, *type-select* (digitar o começo do nome), Return para renomear (convenção do Finder) e ⌘↓ para abrir. **[Decisão do fundador]** Return abre ou renomeia (Finder renomeia; muitos editores abrem).
- **Menu de contexto nativo:** Abrir, Abrir em nova janela, Mostrar no Finder, Copiar caminho, Novo arquivo, Nova pasta, Renomear, Mover para o Lixo.
- **Arrastar:** do Finder para a árvore (copiar para dentro, com confirmação) e de dentro da árvore para o editor (abrir). Mover dentro da árvore arrastando: **[Decisão do fundador]** (risco de mover sem querer; o Finder faz).

### 2.2. Carregamento sob demanda

**[Recomendação]**

1. Abrir uma raiz lista **só o primeiro nível**. Cada pasta é listada quando é expandida (ou pré-listada quando o ponteiro ou o teclado param sobre ela, para a expansão parecer instantânea).
2. A listagem roda **fora da thread principal** e chega como um lote empacotado (ADR 0002): para cada entrada, nome, tipo (arquivo, pasta, link simbólico, outro), marcadores (oculto, ignorado, link para fora da raiz, sem permissão) e o identificador do nó.
3. A ordenação é feita no núcleo, num critério estável: pastas primeiro, depois nomes pela comparação do Finder (`localizedStandardCompare`: "arquivo2" antes de "arquivo10", sem diferenciar maiúsculas). **[Investigar]** reproduzir esse critério no Rust sem dependência nova, ou ordenar no Swift (só as pastas expandidas, então o volume é pequeno). Ordenar no Swift é a forma mais fiel ao Finder.
4. Uma pasta que ainda está sendo listada mostra a linha com um indicador de progresso; a interface nunca espera pela listagem.

### 2.3. Diretórios muito grandes (100 mil arquivos)

Dois casos diferentes:

| Caso | Exemplo | Tratamento proposto |
| --- | --- | --- |
| **Muitos arquivos no total** | Projeto com 100 mil arquivos em milhares de pastas (`node_modules`, `target`) | O explorador nem toca nas pastas não expandidas. O índice de caminhos (seção 4.1) é montado em segundo plano, respeitando as exclusões, com limite e cancelamento |
| **Muitos arquivos numa só pasta** | 100 mil entradas no mesmo diretório | Listagem em segundo plano, entregue em blocos (por exemplo, os primeiros 2.000 logo e o resto depois); a `NSOutlineView` só cria as views das linhas visíveis, então 100 mil linhas são viáveis [Investigar: medir]. Ordenação completa antes de mostrar, para a ordem não mudar enquanto chega |

**[Investigar]** Medições necessárias antes de qualquer implementação (seção 10): tempo de `readdir` + `lstat` de 100 mil entradas numa pasta e em 5 mil pastas; tempo de expandir e rolar uma pasta com 100 mil linhas; memória dos nós no Swift e no Rust.

**Memória estimada [Investigar]:** um nó no núcleo com nome em uma área única de texto e índices numéricos custaria por volta de 40–60 bytes mais o nome; 100 mil nós, por volta de 10 MB. No Swift, só as pastas expandidas.

### 2.4. Ocultos, binários e ignorados

| Categoria | Proposta para o explorador | Abertura rápida e busca global |
| --- | --- | --- |
| **Ocultos** (nome com ponto, atributo "oculto" do Finder) | Mostrados por padrão, exceto uma lista curta sempre escondida (`.git`, `.DS_Store`, e afins do sistema); um item de menu "Mostrar arquivos ocultos" | `.git` e afins sempre fora; os demais ocultos entram (`.gitignore`, `.editorconfig` são úteis) |
| **Ignorados** (`.gitignore`, seção 5.2) | Mostrados em cor secundária, como o Xcode e o VS Code fazem | Fora por padrão; uma opção na busca para incluir |
| **Binários** | Mostrados normalmente; abrir avisa que não é texto UTF-8 (erro já existente do núcleo) e oferece "Abrir com o app padrão" (`NSWorkspace`) | Fora da busca (detecção por byte nulo no começo do arquivo, como o ripgrep); na abertura rápida, mostrados (o usuário pode querer abrir uma imagem com o app padrão) |
| **Links simbólicos** | Mostrados com o indicador do sistema; um link para fora da raiz é marcado e **não é seguido** na listagem recursiva, na busca nem no índice | Não seguidos |
| **Sem permissão** | Mostrados com aviso; nunca pedem senha | Ignorados, com contagem no resumo da busca |

**[Decisão do fundador]** Ocultos visíveis por padrão? Ignorados visíveis em cor secundária ou escondidos?

### 2.5. Acessibilidade e integração nativa

- A `NSOutlineView` dá a árvore ao VoiceOver (papel de *outline*, linhas, nível, expandido ou recolhido). O rótulo de cada linha diz nome, tipo e estado ("ignorado", "link para fora do projeto", "alterado e não salvo").
- Estado de progresso anunciado ("Carregando a pasta…") e resultado ("1.240 itens").
- A barra lateral entra na ordem do Tab da janela e tem um atalho para receber o foco (**[Decisão do fundador]**: ⌃⌘1? ⌘1 como no Xcode?).
- Tipo e ícone pelo `UTType` do sistema; "Mostrar no Finder" e "Abrir com" nativos; o explorador respeita a aparência e o tamanho de fonte da barra lateral do sistema.
- Bateria automática de acessibilidade estendida para a barra lateral (como a E7 faz para a superfície de texto) e validação manual com o VoiceOver (lição do bloco 4: os elementos novos ficaram sem validação manual).

---

## 3. Sistema de arquivos

### 3.1. Quem lê e quem observa: Rust ou Swift

A avaliação de viabilidade (seção 3.1, item 2) **propôs** que o Rust seja dono da leitura, da escrita, da observação e da busca, e o Swift dos diálogos, permissões e integração com o Finder. **[Fato]** a D2 fez a observação do arquivo aberto em Swift (kqueue), com a decisão no núcleo.

| Alternativa | Vantagens | Desvantagens |
| --- | --- | --- |
| **(a) Tudo no Rust** (listagem, observação por FSEvents, índice, busca, operações) | Uma fonte da verdade para a árvore e para a busca; o núcleo testa tudo sem interface (`cargo test`); a busca global lê os documentos abertos direto das cópias instantâneas; prepara o LSP e ferramentas (o lançador do ADR 0005 já fica no núcleo) | FSEvents é uma API do CoreServices: no Rust é FFI com `unsafe` (fica em `sys.rs`, como as demais chamadas ao sistema) ou uma dependência nova; eventos para a interface pela `callback_interface` (ADR 0002), ainda não usada no produto |
| **(b) Observação no Swift, árvore e busca no Rust** | FSEvents é natural no Swift; o Swift só avisa o núcleo "esta pasta mudou"; sem `unsafe` novo | Dois lados precisam concordar sobre o que mudou; testes de observação só no app; o núcleo depende do Swift para saber da árvore (problema para ferramentas futuras sem interface) |
| **(c) Tudo no Swift** (`FileManager`, `NSFilePresenter` ou FSEvents) | Mais nativo; menos fronteira | Contraria a proposta da avaliação; a busca global e o LSP (Rust) precisariam pedir a árvore ao Swift; regras de ignorados duplicadas; testes mais lentos |

**[Recomendação] (a) para a árvore, o índice, a busca e as operações; e, para a observação, (a) com FSEvents chamado diretamente em `sys.rs`, sem dependência nova.** Motivos: o núcleo já é dono da leitura e da gravação segura; a busca precisa ver os documentos abertos (seção 5.1); e o futuro LSP e as ferramentas precisam da árvore e da identidade sem depender da interface. O custo é um trecho pequeno de FFI no módulo que já concentra as chamadas ao sistema.

Alternativa de dependência para a observação: o crate `notify` (licença CC0-1.0 nas versões que conheço, **[Investigar]** conferir a versão atual; traz várias dependências transitivas). **[Recomendação]** não usar: o ganho (multiplataforma) não interessa a um app só de macOS, e a superfície de dependências cresce.

**[Decisão do fundador]** (a), (b) ou (c); e, se (a), FFI direta ou dependência.

### 3.2. Observação: FSEvents para a árvore, kqueue para os abertos

**[Recomendação]**

- **Árvore do workspace:** um fluxo FSEvents por raiz, com eventos por arquivo (`kFSEventStreamCreateFlagFileEvents`), dados estendidos com inode (`UseExtendedData`, macOS 10.13+), latência de cerca de 100–200 ms para juntar rajadas, entregue numa fila própria (`FSEventStreamSetDispatchQueue`), nunca na thread principal.
- **Eventos perdidos:** o FSEvents avisa quando precisa reler uma subpasta (`MustScanSubDirs`, `UserDropped`, `KernelDropped`). Resposta: reler só as pastas que estavam listadas ou indexadas, em segundo plano.
- **Raiz movida, apagada ou desmontada:** `RootChanged` e a checagem de identidade do ADR 0005 (seção 3.2, item 5). Resultado: o workspace mostra o estado ("A pasta do projeto foi movida para …" / "não está mais disponível"), os documentos abertos continuam abertos com o texto em memória (o núcleo é a fonte), e salvar segue as regras atuais.
- **Arquivos abertos:** manter o observador atual (kqueue por arquivo e pela pasta dele) — ele é preciso, tem baixa latência e já está testado (D2). Os eventos do FSEvents para um arquivo aberto disparam a mesma verificação do núcleo, então os dois mecanismos não se contradizem: **quem decide continua sendo a comparação do núcleo** (identidade, tamanho e bytes). **[Investigar]** se o FSEvents sozinho bastaria para os abertos (simplificaria), medindo a latência.

### 3.3. Integração com a detecção atual de alterações externas

**[Fato]** hoje: evento → `checkDisk()` → `DiskStatus` → faixa de aviso (recarregar, manter minha versão, apagado ou movido).

**[Recomendação]** nada muda nessa decisão. O workspace só acrescenta:

1. **Renomeação externa de um arquivo aberto:** hoje vira "apagado ou movido". Com o FSEvents e o inode, o núcleo pode reconhecer o mesmo arquivo (mesmo dispositivo e inode) num caminho novo dentro da raiz. **[Decisão do fundador]** acompanhar automaticamente (atualiza o caminho do documento e avisa), ou perguntar ("O arquivo foi renomeado para X. Acompanhar?").
2. **Árvore e abas coerentes:** quando a árvore percebe um arquivo apagado, a aba dele recebe o mesmo aviso de hoje (a decisão continua no núcleo).
3. **Arquivos com alterações não salvas nunca são recarregados sem pergunta** (regra da D2).

### 3.4. Renomeações, exclusões e alterações externas

| Evento externo | Árvore | Documento aberto |
| --- | --- | --- |
| Arquivo criado | Aparece na pasta, se ela estiver listada | — |
| Arquivo renomeado na mesma raiz (mesmo inode) | Move o nó | Decisão 3.3.1 |
| Arquivo apagado ou movido para fora | Remove o nó | Aviso atual ("apagado ou movido"), texto continua aberto |
| Conteúdo alterado | Nada (a árvore não guarda conteúdo) | Verificação atual do núcleo |
| Pasta renomeada | Move a subárvore; abas abertas dentro dela são acompanhadas | Igual ao arquivo renomeado, para cada documento |
| Tempestade de eventos (checkout, `npm install`) | Junta os eventos; pastas não listadas não custam nada; acima de um limite, relê as pastas listadas | Verificação por documento, uma vez por rajada |

### 3.5. Consistência e segurança das operações

**[Recomendação]** todas as operações que **escrevem** ficam no núcleo, com as mesmas garantias da gravação de hoje:

- **Criar arquivo ou pasta:** criação exclusiva (`O_CREAT | O_EXCL`; `mkdir` falha se existir). Nunca sobrescreve.
- **Renomear:** `renamex_np` com `RENAME_EXCL` (falha se o destino existir; sem condição de corrida entre conferir e renomear). Trocar só maiúsculas e minúsculas num volume que não diferencia (o caso comum no APFS) precisa de tratamento próprio **[Investigar]**.
- **Excluir:** **sempre para o Lixo** (`FileManager.trashItem`, no Swift, por ser a integração nativa e reversível). Nunca exclusão definitiva pelo explorador. **[Decisão do fundador]** confirmar antes de mover para o Lixo (o Finder não confirma; o Lixo já é a rede de segurança).
- **Mover arrastando:** mesma regra do renomear, entre pastas.
- **Operações relativas à raiz:** o núcleo abre a raiz como descritor de pasta e resolve os caminhos a partir dela (`openat` com `O_NOFOLLOW`), recusando componentes `..` e links simbólicos que saiam da raiz. Isso evita que um link ou uma corrida façam uma operação "dentro do projeto" atingir outro lugar.
- **Documento aberto:** renomear ou mover pelo Puga atualiza o caminho do documento no núcleo, de forma atômica com a operação (o próximo salvamento vai para o lugar novo); excluir um arquivo aberto com alterações pergunta antes.
- **Desfazer de operações de arquivo:** **[Decisão do fundador]** fora da primeira versão (o Lixo cobre a exclusão), ou com ⌘Z no explorador (como o Finder).

---

## 4. Navegação e gerenciamento

### 4.1. Abertura rápida (⇧⌘O, como o Xcode, ou ⌘P; [Decisão do fundador])

**[Recomendação]**

- **Índice de caminhos** no núcleo: montado em segundo plano ao abrir a raiz, respeitando as exclusões (seção 5.2), atualizado pelos eventos do FSEvents. Só em memória; **nunca gravado em disco** (privacidade: nenhuma lista de nomes de arquivos do projeto fora do projeto).
- **Correspondência aproximada** (letras na ordem, com bônus para início de palavra, separadores e nome do arquivo), feita no núcleo, numa thread de fundo, com cancelamento a cada tecla e resultados limitados (por exemplo, os 200 melhores). **[Recomendação]** implementação própria (poucas centenas de linhas, testável, sem dependência). Alternativas de dependência: `nucleo` (rápido, mas **MPL-2.0**: exceção à D18, não recomendada); `fuzzy-matcher` (MIT, **[Investigar]** manutenção).
- **Painel:** `NSPanel` flutuante com campo de busca e `NSTableView`, acessível, como o "Abrir rapidamente" do Xcode. Mostra o nome, a pasta e a raiz (com várias raízes).
- **Índice ainda incompleto:** a busca roda sobre o que já foi indexado e mostra "Indexando… N arquivos".
- **Também encontra** arquivos abertos e recentes primeiro.

**[Investigar]** Meta proposta, a medir: resultados de uma tecla em menos de 16 ms (p95) com 100 mil caminhos, sem afetar a digitação no editor.

### 4.2. Histórico de navegação

**[Recomendação]** pilha de posições (arquivo, posição do cursor) por janela do workspace, com ⌃- e ⌃⇧- (convenção do Xcode) ou ⌘[ e ⌘] (convenção do Safari; mas ⌘[ e ⌘] hoje não estão em uso, e ⌥⌘[ move linhas). **[Decisão do fundador]** os atalhos. Entra uma posição nova ao abrir arquivo, ir para a linha (⌘L), buscar (⌘G) e, no futuro, ir para a definição. Posições são guardadas em bytes e deslocadas pelas edições (como os estilos do bloco 6), para não apontarem para o lugar errado depois de editar.

### 4.3. Criar, renomear e excluir

Seção 3.5. Na interface: renomear no próprio campo da linha (como o Finder), com o nome selecionado sem a extensão; erros (nome inválido, já existe, sem permissão) em mensagem nativa, sem perder o que foi digitado.

### 4.4. Arquivos abertos, abas e documentos

- Um arquivo = no máximo um documento aberto no app (regra atual).
- O explorador marca os arquivos abertos e os alterados não salvos.
- Selecionar um arquivo na árvore pode revelar a aba dele, e trocar de aba pode revelar o arquivo na árvore ("revelar o arquivo ativo"). **[Decisão do fundador]** automático ou só por comando (o Xcode tem as duas opções).
- **Aba de pré-visualização** (abrir com um clique sem criar aba nova): não existe nas abas nativas; **[Recomendação]** não fazer na primeira versão (seria a única razão para abas próprias).

### 4.5. Restauração de janelas e sessões

| Alternativa | Vantagens | Desvantagens |
| --- | --- | --- |
| **(a) Restauração do sistema** (`NSWindowRestoration`, estado codificado) | Nativo: respeita "Fechar janelas ao encerrar um app" dos Ajustes do Sistema e ⌥ ao abrir; o sistema guarda o estado | O sistema guarda o estado numa pasta própria, fora do controle do Puga; depurar é mais difícil |
| **(b) Sessão própria** (arquivo em Application Support) | Controle total do que é guardado e de quando é apagado | Reimplementa o comportamento do sistema; pode contrariar a preferência do usuário |

**[Recomendação] (a)**, guardando o mínimo: raízes (com *bookmark* e identidade), arquivos abertos por janela, abas, posição do cursor e da rolagem, pastas expandidas. **Nunca conteúdo de documentos**: o texto não salvo continua sendo responsabilidade da recuperação após falha (D2), que já tem regras aprovadas. Na volta, uma raiz que mudou de identidade abre como projeto novo (ADR 0005, seção 3.2, item 3) e, quando houver confiança, em modo restrito.

**[Investigar]** Restaurar um workspace de uma pasta protegida pelo macOS (Mesa, Documentos, Downloads) pode disparar o pedido de acesso do sistema ao abrir o app.

---

## 5. Busca global

### 5.1. Busca em todos os arquivos do workspace

**[Recomendação]**

- **Mesma semântica da busca da D3** (literal, diferenciar maiúsculas, palavra inteira), para o comportamento ser previsível. Expressões regulares continuam fora até haver autorização (a dependência `regex` já está na árvore como dependência interna do Tree-sitter, mas **usá-la no produto** é outra decisão).
- **Documentos abertos são buscados no texto do núcleo**, pela cópia instantânea, e não no disco. Isso respeita "o núcleo é a única fonte do texto": o que está na tela, inclusive não salvo, é o que aparece no resultado. Os demais arquivos são lidos do disco.
- **Resultados:** painel com a lista agrupada por arquivo (`NSOutlineView`), com a linha e o trecho; clicar abre o arquivo na ocorrência (e entra no histórico de navegação).
- **Substituir em vários arquivos:** **[Recomendação]** fora deste desenho. É uma operação de alto risco (grava muitos arquivos) e merece desenho próprio, com prévia e desfazer.

### 5.2. Exclusões e `.gitignore`, sem exigir Git

Regras que valeriam:

1. Sempre fora: `.git` e equivalentes de outros sistemas de versão.
2. `.gitignore` de cada pasta, `.git/info/exclude`, e o arquivo de exclusões global do usuário (`core.excludesFile`, normalmente `~/.config/git/ignore`). **[Decisão do fundador]** ler o arquivo global (fica fora do projeto, mas é do próprio usuário e não executa nada).
3. Um arquivo de exclusões do próprio Puga, por workspace, nas preferências (nunca dentro do projeto, para o projeto não controlar o editor; mesma lógica do ADR 0005 sobre configurações).
4. Nenhuma chamada ao `git`: **ler regras não executa nada**, então é permitido em modo restrito.

| Alternativa | Vantagens | Desvantagens |
| --- | --- | --- |
| **(a) Crate `ignore`** (do ripgrep) para percorrer e aplicar as regras | Semântica do `.gitignore` completa e testada (negação, `**`, âncoras, regras aninhadas); percorre em paralelo | Dependência nova com transitivas: `globset`, `walkdir`, `same-file`, `bstr`, `log`, `crossbeam-*` (e `regex-automata`, `memchr`, `aho-corasick`, já presentes). Licenças conhecidas: Unlicense OR MIT (`ignore`, `globset`, `walkdir`, `same-file`), MIT OR Apache-2.0 (`bstr`, `log`, `crossbeam`). **[Investigar]** conferir as versões e as licenças no pacote antes de pedir autorização |
| **(b) Implementação própria** das regras | Sem dependência; só o que o Puga precisa | A semântica do `.gitignore` tem muitos casos-limite; risco de divergir do Git em casos reais; mais testes a escrever (comparação diferencial com o `git check-ignore` em casos gerados, rodada só em teste) |
| **(c) Só nomes fixos** (`node_modules`, `target`, `build`…) | Trivial | Errado em projetos reais; contraria o requisito |

**[Recomendação] (a)**, se a auditoria das transitivas confirmar licenças permissivas e manutenção ativa; (b) como alternativa se o fundador preferir não acrescentar dependências. A busca dentro dos arquivos pode reaproveitar o algoritmo literal que o núcleo já tem (D3), sem as bibliotecas de busca do ripgrep (`grep-searcher`, que traria também `encoding_rs` e `memmap2`).

### 5.3. Segundo plano, desempenho, cancelamento e limites

**[Recomendação]**

- **Threads de trabalho do núcleo** (como a busca da D3 e o parse do bloco 6), em número limitado (por exemplo, metade dos núcleos de desempenho), com prioridade baixa, para a digitação não sentir.
- **Cancelamento** por sinal compartilhado, conferido entre arquivos e a cada bloco dentro de um arquivo grande; uma busca nova cancela a anterior.
- **Resultados em lotes** pela fronteira (bytes empacotados), com revisão: um lote de uma busca antiga nunca é mostrado (mesma regra dos estilos).
- **Limites (valores a medir e aprovar):** número máximo de ocorrências guardadas (a D3 usa 1 milhão por documento), tamanho máximo de arquivo buscado (arquivos enormes são buscados em blocos, sem carregar inteiros na memória), e número máximo de arquivos indexados (acima dele, o índice para e avisa).
- **Arquivos não UTF-8:** ignorados na busca (o núcleo só lê UTF-8), com contagem no resumo.
- **Meta [Investigar]:** 100 mil arquivos (cerca de 1 GB de código): primeira ocorrência rapidamente; contagem completa em segundos; digitação p99 sem regressão durante a busca (a D3 já mediu digitação com buscas de 100 MiB em paralelo).

### 5.4. Dependências possíveis e licenças

| Necessidade | Opção sem dependência | Dependência candidata | Licença (a conferir) |
| --- | --- | --- | --- |
| Observar a árvore | FSEvents por FFI em `sys.rs` | `notify` | CC0-1.0 (versões que conheço) |
| Regras de ignorados e percurso | Implementação própria | `ignore` (+ `globset`, `walkdir`, `same-file`, `bstr`, `log`, `crossbeam-*`) | Unlicense OR MIT; MIT OR Apache-2.0 |
| Correspondência aproximada | Implementação própria | `nucleo` / `fuzzy-matcher` | **MPL-2.0** / MIT |
| Busca dentro dos arquivos | Algoritmo literal do núcleo (D3) | `grep-searcher` (+ `encoding_rs`, `memmap2`) | Unlicense OR MIT; (Apache-2.0 OR MIT) AND BSD-3-Clause |

Nenhuma delas foi baixada nem auditada nesta etapa. **[Recomendação]** pedir autorização, se for o caso, só para o `ignore` e as transitivas dele, depois da auditoria.

---

## 6. Segurança e confiança

### 6.1. Integração com o ADR 0005

**[Fato]** O ADR 0005 está aprovado e **não implementado**. Hoje o Puga não executa nada do projeto, então todo workspace está, na prática, em "modo restrito".

**[Recomendação]** O workspace deve nascer com o que o ADR 0005 precisa, **sem implementar a interface da confiança** (que vai a design próprio):

- cada raiz com a identidade da seção 3.2 (UUID do volume, identificador da pasta e data de criação), conferida ao abrir e observada enquanto aberta;
- o rótulo é o caminho canônico, que não prova identidade;
- toda operação carrega a raiz de origem;
- um lugar no modelo para o estado de confiança por raiz (hoje, sempre "não confiável").

### 6.2. Identidade, persistência e raízes recusadas

- **Persistência:** só na lista de recentes e na restauração (seções 1.5 e 4.5), no armazenamento do usuário, nunca dentro do projeto (ADR 0005, seção 3.6, item 6).
- **Volumes sem identidade confiável** (exFAT, rede, imagens de disco): o workspace funciona, mas recentes e restauração tratam a raiz como **nova** a cada sessão, coerente com o ADR 0005, seção 3.7.
- **Dúvida de leitura do ADR 0005 — [Decisão do fundador]:** a seção 3.1, item 3, lista "raízes recusadas" (`/`, a pasta do usuário, raízes de volumes, `~/Developer` e outras pastas contêineres). O texto está no escopo da **confiança**. Duas leituras:
  - (i) essas pastas **podem ser abertas** como workspace em modo restrito, mas **nunca recebem confiança**;
  - (ii) essas pastas **não podem ser abertas** como raiz.

  **[Recomendação]** a leitura (i), com um cuidado extra de desempenho e privacidade: nessas raízes, o índice de caminhos e a busca global **não começam sozinhos** (seria percorrer a pasta do usuário inteira); a interface explica e oferece abrir um projeto dentro dela. Essa leitura precisa da sua confirmação, porque interpreta um ADR aprovado.

### 6.3. Modo restrito

Tudo deste desenho funciona sem confiança, porque **nada executa**: listar, observar, indexar, buscar, abrir, editar, salvar, criar, renomear e mover para o Lixo. Ler o `.gitignore` também não executa nada. A confiança só passa a importar com o LSP e as ferramentas (seção 9).

### 6.4. Proteção contra acesso indevido a arquivos

- Operações confinadas à raiz (seção 3.5): sem seguir links simbólicos para fora; sem `..`; caminhos resolvidos a partir do descritor da raiz.
- Arquivos fora da raiz nunca entram no índice nem na busca do workspace.
- **Pastas protegidas do macOS (privacidade do sistema):** como o Puga não usa App Sandbox (D11), o próprio macOS pede autorização ao acessar Mesa, Documentos, Downloads, volumes removíveis e de rede. O Puga não tenta contornar nem antecipar esses pedidos; quando o acesso é negado, mostra a pasta como sem permissão. **[Investigar]** o comportamento exato no macOS 15 e 26 para um app não *sandboxed* assinado *ad hoc* e com Developer ID.
- Nenhum nome de arquivo, caminho ou conteúdo sai do computador; nenhum registro com caminhos em log.

### 6.5. Base para o LSP e ferramentas externas

O workspace dá ao futuro cliente LSP e ao lançador do ADR 0005:

- a lista de raízes com identidade (o `rootUri` / `workspaceFolders` do LSP);
- a regra "arquivos fora da raiz nunca vão ao servidor daquele projeto" (ADR 0005, seção 3.8, item 4), com a raiz de cada documento já conhecida;
- a observação de arquivos (o LSP pede `workspace/didChangeWatchedFiles`), que pode ser servida pelo mesmo FSEvents, **sem o servidor observar a pasta por conta própria** — o que evita processos extras e mantém o controle no Puga;
- o texto dos documentos abertos, pelas cópias instantâneas do núcleo, que é o que o LSP precisa receber (`didOpen`/`didChange`).

---

## 7. Arquitetura e desempenho

### 7.1. Responsabilidades

| Camada | Responsabilidade |
| --- | --- |
| **Núcleo Rust — novo módulo ou crate `workspace`** (recomendação: crate próprio, `orka-workspace`, ao lado do `orka-core`, como a "Workspace Layer" do `AGENT.md` §4.4) | Raízes e identidade; árvore sob demanda; observação (FSEvents); regras de exclusão; índice de caminhos; correspondência aproximada; busca global (com os documentos abertos pelas cópias do `orka-core`); operações de arquivo confinadas à raiz |
| **`orka-core`** (sem mudança de papel) | Documentos, edição, gravação segura, busca por documento, sintaxe; continua sem conhecer o workspace |
| **`orka-ffi`** | Só conversão: lotes empacotados em bytes, erros tipados, `callback_interface` para eventos (ADR 0002) |
| **Swift / AppKit** | Janelas, abas nativas, barra lateral (`NSOutlineView`), painel de abertura rápida, painel de resultados, diálogos, Lixo (`FileManager.trashItem`), "Mostrar no Finder", ícones, restauração de janelas |

### 7.2. Fronteiras entre os módulos

- O `orka-workspace` depende do `orka-core` (para buscar nas cópias dos documentos abertos), nunca o contrário.
- **Identificadores de nó** numéricos atravessam a fronteira; o Swift não monta caminhos sozinho para operações (pede ao núcleo pelo identificador, o que mantém o confinamento num só lugar).
- **Eventos núcleo → interface:** "a pasta N mudou", "lote de resultados da busca K", "o índice tem M arquivos", "a raiz mudou de estado". Pela `callback_interface` do ADR 0002, reencaminhados para a `MainActor`, ou por consulta da interface quando receber um aviso. **[Investigar]** o custo real da `callback_interface` no produto (só foi medida na PoC-2).

### 7.3. Concorrência e comunicação

- **Thread principal:** só a interface e as chamadas rápidas ao núcleo (pedir, aceitar resultado), como no bloco 6.
- **Fila do FSEvents:** uma por workspace; só registra as mudanças e agenda o trabalho.
- **Trabalhadores:** um conjunto pequeno de threads para listagem, índice e busca, com prioridade baixa e cancelamento; **sem runtime assíncrono** (coerente com o núcleo síncrono e com a recomendação da PoC-5 para o LSP: threads e canais).
- **Estado compartilhado:** a árvore e o índice com escrita por uma só thread e leituras por cópias (como a rope), para a interface nunca esperar uma trava de escrita longa. **[Investigar]** estrutura (árvore imutável com compartilhamento, ou geração por versão).
- **Revisões:** cada lote carrega a geração da árvore ou da busca; lotes antigos nunca são aplicados (mesma regra do ADR 0004).

### 7.4. Memória

- Núcleo: nós com nomes numa área única; só pastas listadas e o índice (nomes, não conteúdo). Estimativa [Investigar]: ~10 MB para 100 mil arquivos.
- Swift: só as pastas expandidas e as linhas visíveis.
- Busca: lê arquivo por arquivo, em blocos; nenhum conteúdo guardado depois da busca, só as posições (com limite).
- Nada persistido em disco além de recentes e restauração (seção 6.2).

### 7.5. Impacto sobre R1, R2 e R3

- **R3 (tecla abaixo de 2 ms, p99):** nenhuma parte deste desenho fica no caminho da tecla. Riscos: (1) trabalho de fundo competindo por CPU — mitigado por prioridade baixa e limite de threads, e **medido**: digitação p99 com o índice de 100 mil arquivos sendo montado e com a busca global rodando (como a D3 fez); (2) a barra lateral reagindo a eventos durante a digitação — os eventos só redesenham linhas da árvore, nunca a superfície de texto.
- **R1 e R2:** a barra lateral reduz a largura da área de texto, o que só muda a rolagem horizontal (R2), já coberta. Nenhum efeito sobre a segmentação de linhas longas (R1).
- **Trocar de aba** (com a alternativa 1.3-A): a janela nova já tem a sua superfície de texto pronta; o custo novo é a barra lateral dela estar sincronizada. **[Investigar]** medir.

### 7.6. Testabilidade e acessibilidade

- **Núcleo (sem interface):** testes com pastas temporárias para listagem, ordenação, exclusões (comparação diferencial com o `git check-ignore` gerado em casos aleatórios, rodado só nos testes), observação (criar, renomear, apagar, rajadas, eventos perdidos simulados), identidade, confinamento (links para fora, `..`, corridas), operações (criação exclusiva, renomear sem sobrescrever) e busca (igual a uma busca de referência, como a D3).
- **Fronteira:** como a bateria B5.13.
- **App:** baterias em janela real (barra lateral, abertura rápida, resultados da busca, abas por workspace, restauração), acessibilidade automática estendida, pixels onde houver desenho próprio.
- **Desempenho:** pastas de 100 mil arquivos geradas, com medições registradas no `STATE.md`.
- **Manual:** VoiceOver na barra lateral e nos painéis; teclado real.

---

## 8. Decisões principais, alternativas e recomendações (resumo)

| # | Decisão | Alternativas | Recomendação | Impacto principal |
| --- | --- | --- | --- | --- |
| W1 | Raízes por workspace | Uma; várias; modelo para várias e interface para uma | Modelo para várias, interface para uma | Simplicidade agora, sem refazer depois |
| W2 | Janelas e abas | Abas nativas por janela (Xcode); abas próprias (VS Code); sem abas | Abas nativas por janela | Nativo; reaproveita D1 e D2 |
| W3 | Dono do sistema de arquivos | Rust; observação no Swift; tudo no Swift | Rust (árvore, índice, busca, operações, observação) | Uma fonte da verdade; base para LSP |
| W4 | Mecanismo de observação | FSEvents por FFI; crate `notify`; FSEvents no Swift | FSEvents por FFI em `sys.rs` + kqueue atual para os abertos | Sem dependência; `unsafe` concentrado |
| W5 | Regras de exclusão | Crate `ignore`; implementação própria; nomes fixos | `ignore`, após auditoria | Correção do `.gitignore` × dependência nova |
| W6 | Arquivo de exclusões global do Git | Ler; não ler | Ler (é do usuário, não executa) | Privacidade: lê um arquivo fora do projeto |
| W7 | Correspondência aproximada | Própria; `fuzzy-matcher`; `nucleo` | Própria | Sem dependência |
| W8 | Exclusão de arquivos | Lixo; definitiva | Sempre o Lixo | Segurança dos dados |
| W9 | Renomeação externa de arquivo aberto | Acompanhar; perguntar; tratar como apagado (hoje) | Perguntar na primeira versão | Previsibilidade |
| W10 | Restauração | Do sistema; sessão própria | Do sistema, com o mínimo | Nativo; respeita os Ajustes |
| W11 | Recentes | Do sistema; própria; as duas | As duas, a própria como verdade | Identidade correta + Dock |
| W12 | Pastas contêineres do ADR 0005 | Abrir restrito sem indexar; recusar | Abrir restrito, sem indexar nem buscar sozinho | Interpreta um ADR aprovado |
| W13 | Ocultos e ignorados no explorador | Visíveis; escondidos | Ocultos visíveis (exceto `.git` e afins); ignorados em cor secundária | Expectativa de quem programa |
| W14 | Substituir em vários arquivos | Agora; depois | Depois, com desenho próprio | Risco de gravar muitos arquivos |
| W15 | Crate do workspace | Módulo no `orka-core`; crate `orka-workspace` | Crate próprio | Fronteiras claras |

---

## 9. Evolução futura

Como o desenho acomoda o que vem depois, **sem implementar antes**:

- **Busca global com expressões regulares:** o motor de busca fica atrás de uma interface (literal hoje); trocar ou acrescentar um motor não muda a árvore nem o índice. Depende de autorizar o uso do `regex` no produto.
- **Símbolos (Tree-sitter):** o mesmo conjunto de trabalhadores pode extrair símbolos dos arquivos (em modo restrito, porque o Tree-sitter não executa nada) e alimentar "ir para símbolo no projeto". Precisa de mais gramáticas e da revisão de segurança delas.
- **LSP:** recebe raízes, identidade, observação de arquivos e texto dos documentos do workspace (seção 6.5); a decisão de concorrência (threads e canais, proposta da PoC-5) é compatível com os trabalhadores daqui.
- **Várias linguagens:** a detecção de linguagem deixa de ser só pela extensão e pode olhar o workspace (por exemplo, um arquivo sem extensão com `#!/usr/bin/env python`), sem executar nada.
- **Ferramentas externas, terminal, Git com *hooks*:** sempre pelo lançador do núcleo, com a raiz de origem e a confiança dela (ADR 0005).
- **Várias raízes visíveis, divisão de editor, `.editorconfig`, outras codificações:** cabem no modelo sem mudar as fronteiras.
- **Índice persistente** (abrir projetos enormes mais rápido): **não recomendado** agora — gravaria nomes de arquivos fora do projeto; se um dia for necessário, precisa de decisão de privacidade própria.

---

## 10. Investigações antes de qualquer implementação

Propostas como uma PoC curta ("PoC-W"), descartável, em `poc/`, sem dependências novas (ou só com as autorizadas para a medição):

1. **Listagem:** `readdir` + `lstat` de 100 mil entradas numa pasta e em 5 mil pastas, no APFS, e numa pasta de rede ou exFAT; ordenação Finder no Rust versus no Swift.
2. **`NSOutlineView`:** expandir e rolar 100 mil linhas; memória; acessibilidade com o VoiceOver numa pasta grande.
3. **FSEvents:** latência, comportamento em rajadas (`git checkout` grande, `npm install`), eventos perdidos, renomeação com inode, raiz movida e desmontada; comparação com o kqueue atual para os arquivos abertos.
4. **Índice e abertura rápida:** montar o índice de 100 mil caminhos com regras de exclusão; latência de uma tecla na correspondência aproximada.
5. **Busca:** 100 mil arquivos (~1 GB), primeira ocorrência e total, com cancelamento; **digitação p99 com índice e busca em segundo plano**, comparada com `main` alternando as medições.
6. **Regras de exclusão:** casos reais de `.gitignore` (negação, `**`, regras aninhadas) contra o `git check-ignore` (só no teste).
7. **Privacidade do sistema:** pedidos de acesso do macOS a pastas protegidas e volumes, para um app sem App Sandbox, ao abrir e ao restaurar.
8. **Abas nativas com barra lateral:** custo de várias janelas com a própria `NSOutlineView` e de trocar de aba.
9. **Auditoria** do `ignore` e das transitivas (versões, licenças, manutenção), se a W5 for nessa direção.
10. **`callback_interface`** do UniFFI no produto: custo e comportamento com Swift 6 estrito.

---

## 11. Critérios de aceitação propostos (para discussão)

Só propostas; nenhum critério existente muda.

| Critério | Verificação proposta |
| --- | --- |
| Abrir uma raiz com 100 mil arquivos não bloqueia a interface | Primeiro nível na tela rapidamente [meta a medir]; nenhum quadro da thread principal acima do orçamento durante o índice |
| Digitação sem regressão | p99 tecla → desenho igual ao de `main` (alternando), com índice e busca em segundo plano |
| Explorador fiel ao disco | Depois de rajadas de criação, renomeação e exclusão externas, a árvore = listagem de referência |
| Exclusões corretas | Igual ao `git check-ignore` nos casos de teste |
| Operações seguras | Nunca sobrescreve; nunca atinge fora da raiz (links, `..`, corridas); excluir só para o Lixo |
| Busca correta | Igual a uma busca de referência; documentos abertos buscados no texto do núcleo |
| Privacidade | Nenhum símbolo de rede; nada do projeto gravado fora dele além de recentes e restauração |
| Acessibilidade | Bateria automática para a barra lateral e os painéis; validação manual com o VoiceOver |

---

## 12. Sequência sugerida (sem compromisso)

1. Discussão deste documento e decisões W1–W15.
2. PoC-W (seção 10), com relatório e medições.
3. Se aprovado, um ADR do workspace (só depois das decisões), e o `RENDERING.md`-equivalente final.
4. Implementação em blocos pequenos, cada um com validação: (a) abrir pasta, explorador sob demanda, observação; (b) abas por workspace e restauração; (c) operações de arquivo; (d) índice e abertura rápida; (e) busca global.
