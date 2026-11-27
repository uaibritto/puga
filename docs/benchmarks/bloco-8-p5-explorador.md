# Bloco 8, P5: explorador de projetos na interface

- **Data:** 2026-11-26
- **Máquina:** Mac mini (Macmini9,1), macOS 26.7.3 (25G342).
- **Base:**
  - [ADR 0006](../decisions/0006-project-explorer.md): seção 2, D1, D4, D7, T2, T5, T6, T7, seção 7, RB2, RB5, RB6, C4, C5;
  - observação em [`bloco-8-p4-observacao.md`](bloco-8-p4-observacao.md).
- **Código:**
  - `app/Sources/ProjectTree.swift`: ordem de exibição, estados com limiar e ritmo das atualizações;
  - `app/Sources/ProjectSidebar.swift`: a barra lateral (`NSOutlineView`);
  - `app/Sources/ProjectWindow.swift`: o projeto aberto;
  - integração em `AppDelegate.swift`, `DocumentWindowController.swift` e `Info.plist`;
  - acréscimos mínimos em `ProjectSession.swift`: avisos de atividade e de conferência demorada, entradas fora da thread principal, gancho de teste;
  - testes em `app/tests/explorer/` e `app/tests/run-explorer-tests.sh`.
- **Fora desta etapa:** abertura rápida, busca global, LSP, operações de arquivo, revelar o arquivo atual na árvore (seção 2, item 8, segunda metade) e restauração de projetos.

## 1. O que foi implementado

| Parte | Como |
| --- | --- |
| **Abrir pasta** (seção 2, item 1) | Pelo painel Abrir (⌘O, que passa a aceitar pastas), pelo Abrir recente, arrastando para a janela e pelo Dock (tipo `public.folder`, papel Viewer, alternativa). A mesma pasta aberta de novo traz a janela dela. O caminho canônico é calculado em bytes (`realpath` sobre a `fileSystemRepresentation`) |
| **Janela de projeto** (item 3, D1) | `NSSplitViewController` com `NSSplitViewItem(sidebarWithViewController:)` ao lado do editor atual. Cada janela-aba tem a própria barra lateral, todas ligadas à mesma árvore. As abas do projeto têm um identificador de agrupamento próprio, que não se mistura com documentos soltos nem com outros projetos (critério 8) |
| **Árvore** | `NSOutlineView` em estilo de lista lateral, baseada em views: só as linhas visíveis têm células (RB2). Ícone e rótulo por tipo (pasta, arquivo, link simbólico, outro) |
| **Ordem** (T2, seção 7, item 4) | Pastas primeiro, cada grupo pela comparação do Finder (`localizedStandardCompare`, por `NSArray.sortedArray`), **numa fila própria**. Empates da comparação (NFC e NFD do mesmo nome) são desfeitos pelos bytes. Mudanças de até 256 itens (ou 1/8 da pasta) entram por busca binária. Acima disso, ou se o resultado não bater com a listagem, a pasta é reordenada inteira |
| **Expandir e recolher** (C5) | Expandir vai ao núcleo (`expand`), e a listagem e a observação seguem o que já existe. Recolher num projeto comum só esconde (o modelo continua, e expandir de novo é imediato). Numa pasta ampla, recolher descarta a pasta e os descendentes, e expandir de novo relê. **⌥-clique numa pasta ampla expande só a pasta.** A expansão vale para todas as abas do projeto |
| **Itens ocultados pelo Puga** (D4, seção 7, item 1) | `.git` e `.DS_Store` fora da navegação. "Visualizar → Mostrar itens ocultados pelo Puga" (⇧⌘.), com marca, por janela, sem persistir. Os outros ocultos (`.env`, por exemplo) aparecem |
| **Abrir arquivo** (item 6) | Clique simples, Return ou ⌘↓ abrem o arquivo. A aba do projeto ainda sem documento é reaproveitada; senão, abre aba nova no grupo do projeto. Um arquivo já aberto traz a aba dele. O caminho é montado em bytes, nunca por `String` (RB4). Arquivos de fora do projeto continuam abrindo como antes |
| **Estados na linha da pasta** | "Verificando…" (releitura passou de 300 ms, RB5), "Possivelmente desatualizada" (pasta ampla além do orçamento), e o erro: "Sem permissão", "Pasta não encontrada", "Volume indisponível", "Não verificada", "Erro de leitura (código)" |
| **Linha de estado dentro da pasta** | Para uma pasta expandida sem conteúdo para mostrar: "Carregando…" (depois de 300 ms, sem piscar antes), "Demorando…" (depois de 5 s, mantendo o carregamento; seção 7, item 6), "Pasta vazia", ou o erro. **Erro e demora nunca aparecem como pasta vazia (RB6)** |
| **Cabeçalho da barra lateral** (T6, C4) | "Abrindo…" (depois de 300 ms), "Verificando…" (conferência da raiz ou releitura total passou de 300 ms), "O volume não responde", "Volume indisponível", "Pasta não encontrada", "A pasta foi substituída". Com a raiz indisponível ou sem resposta, a árvore fica esmaecida, e o modelo não é apagado. "Tentar de novo" só aparece quando não há conferência pendente |
| **Atualizar** (critério 7) | "Atualizar" no menu de contexto e em "Visualizar → Atualizar pasta". Numa pasta ampla, a pasta é relida e volta a ser observada se houver descritor livre |
| **Mostrar no Finder** (item 8) | Menu de contexto, pela URL montada em bytes |
| **Ritmo** (T7) | Ordenações que terminam juntas são aplicadas juntas. A primeira mudança depois de um período quieto é imediata; em sequência, no máximo uma aplicação a cada ~100 ms. **Primeira listagem, remoções, substituições e erros nunca esperam.** Mudanças pequenas entram e saem linha a linha, sem animação; mudanças grandes recarregam a pasta. Seleção, expansão e rolagem são preservadas |
| **Teclado e acessibilidade** (critério 9) | Setas do `NSOutlineView` (→ expande, ← recolhe), Return e ⌘↓ abrem, e a busca por digitação usa o nome exibido. A árvore tem o rótulo "Arquivos do projeto" e o papel de árvore. Cada linha tem rótulo com nome, tipo e estado ("src, pasta, Verificando…") |
| **Fechar** (D7, seção 7, item 3, T5) | Fechar a última aba encerra o projeto. "Arquivo → Fechar projeto" fecha todas as abas, perguntando pelos documentos não salvos ("Cancelar" mantém tudo) |

**Nenhuma regra do núcleo foi refeita na interface.** O que existe, o que mudou, renomeações, substituições, erros, observação e identidade da raiz vêm da sessão. A interface guarda só a ordem de exibição e o estado visual.

### 1.1. Impedimento: valores provisórios

O app precisa de valores para abrir projetos. Os provisórios (intervalo entre releituras, intervalo e tempo limite da conferência, listagens simultâneas e reserva) **não foram decididos aqui**. A menor alternativa foi reunir valores de desenvolvimento num único lugar, `ProjectExplorerProvisional`, marcados como provisórios. São os valores de referência já registrados:

| Parâmetro | Valor de desenvolvimento | De onde vem |
| --- | --- | --- |
| Intervalo entre releituras | 250 ms | T4: "250 ms, valor a confirmar" |
| Conferência da raiz | a cada 3 s | ADR 0005: "a cada poucos segundos", intervalo exato a definir |
| Tempo limite da conferência | 5 s | Mesmo limite da detecção de lentidão da listagem (seção 7, item 6) |
| Listagens simultâneas | 8 | Valor medido na P1, sem virar regra de produto |
| Reserva de descritores | 265 | C3: reserva provisória aprovada |

Os testes usam valores próprios: 50 ms, 0,3 s, 1 s, 4 listagens e orçamentos de 3 e 64.

## 2. Testes (`app/tests/run-explorer-tests.sh`)

**113 verificações, 0 falhas, em 3 execuções seguidas.** Usam janelas reais e o laço principal real, com o núcleo, a fronteira, a camada e os adaptadores reais.

| Assunto | O que é conferido |
| --- | --- |
| Abrir pasta | Janela de projeto com barra lateral nativa; título com o nome da pasta; agrupamento de abas próprio; recentes; a mesma pasta aberta de novo não cria segundo projeto |
| Ordem (T2) | Raiz e subpasta iguais à comparação do sistema calculada à parte (pastas primeiro; "arquivo 2" antes de "arquivo 10"; maiúsculas e acentos); **100 mil itens conferidos inteiros** |
| Nomes em bytes (RB4) | NFC e NFD do mesmo nome: dois itens, com os bytes do disco; o arquivo NFC aberto pelos bytes, sem virar NFD |
| D4 | `.git` e `.DS_Store` fora; `.env` aparece; o menu mostra e oculta, com marca |
| Links | Link para pasta aparece como link e não é expansível |
| Expandir e recolher | Listagem, recolher, expandir de novo sem nova leitura (projeto comum) e com a subpasta ainda expandida |
| RB6 | "Pasta vazia" e "Sem permissão" (pasta `0o000`) distintos |
| Abrir arquivo | Return abre na aba sem documento; aba nova no grupo; já aberto vem para a frente; arquivo de fora do projeto abre solto |
| Abas | Cada aba tem a própria barra lateral; expandir e recolher numa vale para a outra; aba nova mostra a expansão existente |
| Teclado | → expande, ← recolhe, ↓ desce, Return abre, busca por digitação |
| Acessibilidade | Rótulo da árvore, papel de árvore, rótulos com nome, tipo e estado ("fechada, pasta, Sem permissão"; "p3, pasta, Possivelmente desatualizada") |
| Mudanças externas | Criar aparece em 13–14 ms; renomear mantém o item e a seleção; pasta expandida renomeada continua expandida com os filhos; salvamento atômico mantém o item; apagar tira a linha |
| T7 | 20 arquivos novos acima da área visível: a mesma linha continua no topo e a seleção continua |
| RB5 e seção 7 (listagem retida por gancho) | Nada antes de 300 ms; "Carregando…" depois; mais de 5 s, "Demorando…", nunca "Pasta vazia"; a listagem lenta termina e é usada; perda de eventos: "Verificando…" no cabeçalho e na linha, que somem ao terminar |
| C4 (conferência retida por gancho) | "Verificando…" antes do tempo limite; "O volume não responde" depois; árvore esmaecida; sem "Tentar de novo" com a conferência pendente; modelo mantido; estado normal quando a raiz responde |
| Pasta ampla (imagem APFS, orçamento 3) | ⌥-clique não expande descendentes; a terceira pasta fica "Possivelmente desatualizada"; "Atualizar" com descritor livre relê e passa a observar; kqueue mostra a mudança; recolher descarta pasta e descendentes; expandir de novo relê |
| Encerramento | Fechar todas as abas encerra o projeto e nada mais é entregue; "Fechar projeto" pergunta pelo não salvo, "Cancelar" mantém e "Não salvar" fecha tudo; orçamento em 0; descritores do processo de volta ao início |

**Regressões:**

| Bateria | Resultado |
| --- | --- |
| Observação (P4) | 64 ok |
| Camada (P3) | 42 ok |
| Fronteira do projeto (P2) | 30 ok |
| Fronteira anterior (B5.13) | 116 ok |
| Documentos (D1) | 40 ok (a entrada de pasta no `Info.plist` foi para o fim da lista, onde a verificação do tipo de texto não a confunde) |
| Recuperação (D2), busca (D3), conveniências (D4), acessibilidade (E7), linhas, visor (E4), sintaxe (B6), símbolos (B7) | 51, 38, 67, 45, 28, 42, 37 e 21 ok |
| Edição (E3–E6) | 129 ok e 3 falhas de comparação de pixels (diferença máxima de 3–4 em 255). **As mesmas 3 falham no commit anterior (`51e7efe`)**, sem as mudanças desta etapa |
| `cargo test --workspace` | 20 baterias ok |
| Clippy | sem avisos |
| App | compila |
| Executável final | 0 símbolos de rede, 0 de `select`/`poll` |

## 3. Desempenho

Medido nos testes, com um observador do laço principal (batida de 1 ms; a maior distância entre batidas é a maior pausa).

| Cenário | Resultado | Critério |
| --- | --- | --- |
| Mudança externa numa pasta expandida | **13–14 ms** até a árvore | Critério 5: até ~1 s |
| Expandir 10 mil entradas, primeira vez | primeiras linhas na tela em **57–60 ms**; maior pausa 33–37 ms | Critério 3: < 100 ms |
| Expandir 10 mil de novo (projeto comum, já no modelo) | 25–28 ms, sem nova leitura | — |
| Expandir 100 mil entradas | linhas na tela em 324–375 ms (listagem e ordenação fora da thread principal); **maior pausa 80–87 ms**; aplicação na thread principal 67–73 ms (63 ms dela no `reloadItem` do `NSOutlineView`) | Critério 4: < 100 ms |
| 100 mil + 1 arquivo | busca binária, sem reordenar; na árvore em 103–107 ms; **maior pausa 8–9 ms** | — |
| Recolher 100 mil | 28–33 ms | — |
| Enxurrada de 5 mil arquivos, árvore na tela | árvore igual ao disco em 0,39–0,43 s; 6–7 aplicações; **maior pausa 50–51 ms** | RB3: < 100 ms |
| Linhas com célula numa pasta de 100 mil | menos de 200 views | RB2 |

**Problema encontrado e corrigido na medição:** inserir um arquivo numa pasta de 100 mil itens pausava a thread principal por 41 ms. A barra lateral percorria as 100 mil entradas três vezes para achar as linhas que mudaram. Agora a árvore entrega as posições, e a barra lateral só as converte: a pausa caiu para 9 ms.

## 4. Outros problemas encontrados e corrigidos

1. **Aba nova do projeto** não mostrava as pastas já expandidas nas outras abas. Agora mostra.
2. **Pasta ampla:** a barra lateral criada antes da abertura terminar não sabia que a raiz era ampla, e o ⌥-clique expandia descendentes. Agora a abertura avisa as barras laterais.
3. **Captura da janela:** o `cacheDisplay` não desenha a barra lateral de vidro do macOS 26. A conferência visual usa o `screencapture` da janela (opcional, por `ORKA_SNAPSHOT`).

## 5. Limitações que permanecem

- **Valores provisórios** (seção 1.1): continuam abertos para decisão.
- **100 mil entradas:** a maior pausa (80–87 ms) fica perto do limite de 100 ms. O custo é do próprio `NSOutlineView`. Se uma máquina mais lenta passar do limite, o caminho previsto na T7 é dividir a aplicação.
- **VoiceOver real numa pasta de 100 mil itens (RB2):** não feito. A bateria confere rótulos, papel e células só das linhas visíveis. A validação manual com o VoiceOver continua pendente, para o fundador.
- **Digitação p99 durante enxurrada (RB3):** não medida nesta etapa. A bateria mede as pausas da thread principal (51 ms na enxurrada com a árvore na tela).
- **"Tentar de novo" na listagem demorada** (seção 7, item 6, ponto 2): não implementado. A tentativa nova depende da investigação separada das listagens presas. "Demorando…" aparece, e a listagem continua. "Tentar de novo" na raiz (C4) está implementado.
- **Revelar o arquivo atual na árvore** (seção 2, item 8): não implementado. "Mostrar no Finder" está.
- **Arquivos com nome fora de UTF-8:** aparecem na árvore (nome exibido derivado, chave em bytes). Abrir um deles depende da abertura de documentos, que recebe o caminho como `String` (anterior a este bloco).
- **Clique com o mouse:** a ação é a do `NSOutlineView`; os testes abrem por Return e pela mesma função que o clique chama, sem eventos de mouse sintéticos.
- **Pedidos de acesso do macOS em pastas protegidas** (ponto de parada da P3) e **isolamento de abas com "Mesclar todas as janelas":** não validados manualmente.
- **Uma máquina**, macOS 26.7.3; macOS 15 não testado. SMB sem garantia; exFAT não testado nesta etapa.
