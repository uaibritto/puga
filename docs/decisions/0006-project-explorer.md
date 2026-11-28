# ADR 0006 — Projeto: abrir pasta e explorador somente leitura (parte 1 do workspace)

- **Status:** **ACEITO** (fundador, 2026-11-25: texto final confirmado, com as revisões C1–C5).
  - Decisões de produto **D1–D8 aprovadas pelo fundador em 2026-11-25**; D4 e D7 com ajustes do fundador (seção 4).
  - Requisitos obrigatórios RB1–RB6 definidos pelo fundador em 2026-11-25 (seção 3).
  - Decisões técnicas **T1, T2, T4, T5, T6 e T7 aprovadas pelo fundador em 2026-11-25**, T7 com ajuste (seção 6).
  - **T3 decidida pelo fundador em 2026-11-25: kqueue por pasta expandida nas pastas amplas, FSEvents nos projetos comuns**, com teto lógico de até 1.024 descritores no app inteiro, orçamento efetivo definido pelas medições da P1, e as condições da seção 6.2.
  - Detalhes da seção 7 aprovados, menos o tempo limite da listagem, ajustado pelo fundador (item 6).
  - **As decisões do ADR estão tomadas, com quatro pontos para investigação na P1:** (a) como reconhecer a mesma raiz para limitar as conferências pendentes, pelo caminho ou pela identidade (T6); (b) chamadas de listagem presas no sistema (seção 7, item 6); (c) como acompanhar a raiz movida, renomeada, enviada ao Lixo ou removida: comparação de A2 e A3 (T6); (d) limite efetivo de descritores do Puga.app aberto pelo Finder, reserva e orçamento efetivo (seção 6.2). (a) e (b) continuam sem solução escolhida; os resultados voltam ao fundador para aprovação. **Atualização (fundador, 2026-11-26):** (c) A2 aprovado como direção para implementação e validação na P1, com conferência obrigatória de identidade pelo descritor aberto (T6); A3 não é adotado como alternativa automática; SMB sem garantia de suporte. (d) Reserva provisória de planejamento de 265 descritores e 2.048 como candidato para experimentação; nenhum dos dois é decisão definitiva. **Atualização (fundador, 2026-11-27):** (b) resolvido pela investigação P7 e pelas decisões A–E (seção 7, item 6). **Atualização (fundador, 2026-11-28):** (d) limite flexível de 2.048 adotado no lançamento, valor provisório (seção 6.2). Texto final confirmado e commit autorizado pelo fundador em 2026-11-25.
  - **Parte 1 concluída (fundador, 2026-11-28)**, com os registros da validação manual e a aceitação dos riscos de ambiente (seção 13). Dois itens da validação manual ficaram **não validados** (M2 e M6), sem defeito confirmado. Valores provisórios continuam provisórios. A integração em `main` depende de autorização separada.
- **Data:** 2026-11-25
- **Proposta por:** Engenheiro Principal de Produto
- **Aprovação do escopo:** fundador, 2026-11-25 (Bloco 8, diretrizes 1–6)
- **Evidência:** [Bloco 8, P0](../benchmarks/bloco-8-p0.md) (código descartável em `poc/project/`, resultados brutos em `docs/benchmarks/bloco-8-p0-raw/`)
- **Base:**
  - ADRs [0001](0001-text-storage.md), [0002](0002-rust-swift-boundary.md), [0003](0003-rendering.md), [0004](0004-syntax-and-style-contract.md), [0005](0005-workspace-trust.md);
  - análise do workspace: [proposta inicial](../engineering/WORKSPACE.md) e [consolidação](../engineering/WORKSPACE-consolidacao.md) (D-W1 a D-W38), que continuam valendo para o que este ADR não decide (seção 12).

## 1. Contexto

O Puga edita bem um arquivo de cada vez, mas não tem projeto: não abre pasta, não mostra a árvore, e trabalhar num crate exige abrir arquivo por arquivo. A análise do workspace levantou 38 decisões. Esta parte 1 foi recortada para depender de oito (D1–D8). Operações de arquivo, regras de exclusão, índice, abertura rápida, busca global, divisões e várias janelas ficam para partes seguintes. **Adiado não é descartado:** tudo o que fica fora da seção 2 continua no produto, com as decisões da análise consolidada.

## 2. Escopo da parte 1

**Dentro:**
1. Abrir uma pasta como projeto: painel Abrir aceitando pastas, arrastar para o Dock ou para uma janela, Abrir recente.
2. Uma raiz por projeto; o modelo do núcleo guarda uma **lista** de raízes (consolidação, 1.2(c)).
3. Janela de projeto: barra lateral nativa (`NSSplitViewController`, `NSOutlineView` em estilo de lista lateral) ao lado do editor atual.
4. Listagem só das pastas expandidas, em segundo plano, na ordem do Finder.
5. Estados visíveis: carregando, verificando, possivelmente desatualizado, sem permissão, volume indisponível, o volume não responde, pasta não encontrada.
6. Clique num arquivo do projeto: abre como aba do projeto; se já estiver aberto, traz a aba dele para a frente.
7. Observação da árvore com reconciliação no núcleo.
8. Mostrar no Finder; revelar o arquivo atual na árvore.

**Fora (adiado, não descartado):**
- criar, renomear, mover e mandar para o Lixo;
- `.gitignore` e exclusões;
- índice, abertura rápida e busca global;
- várias raízes visíveis;
- divisões dentro da janela;
- várias janelas do mesmo projeto e o modelo de quatro camadas;
- interface de confiança e LSP;
- restauração de projetos ao reabrir o app.

**Inalterado:** arquivos abertos sozinhos (fora de um projeto aberto) se comportam exatamente como hoje.

## 3. Requisitos obrigatórios do bloco (fundador, 2026-11-25)

| ID | Requisito | Como é atendido | Como é verificado |
| --- | --- | --- | --- |
| RB1 | O FSEvents não é fonte da verdade; perdas provocam reconciliação confiável | Avisos (FSEvents nos projetos comuns, kqueue nas pastas amplas) só marcam pastas a reler; a listagem decide; perda, `MustScanSubDirs` e `RootChanged` releem o que é conhecido (T3, T4, T6) | Diferencial no núcleo: sequências aleatórias de mudanças no disco com eventos sintéticos perdidos, duplicados, fora de ordem e com marcadores errados; o modelo tem de ser igual a uma listagem completa a cada passo (P1) |
| RB2 | Acessibilidade validada na P3, especialmente o VoiceOver com pastas muito grandes | Rótulos com estado; nada de trabalho por linha fora das visíveis | Bateria AX automática (P3) e **validação manual com o VoiceOver numa pasta de 100 mil itens**, medindo pausas da thread principal (ponto de parada da P3; P0 mediu ~0,28 s para `AXRows` completo) |
| RB3 | Enxurradas não comprometem digitação nem responsividade | Tratamento dos eventos fora da thread principal e trivial (T3); ritmo limitado da interface (T7); releitura em segundo plano | **Digitação p99 equivalente a `main`** (medida alternadamente) durante enxurrada de 50 mil arquivos; **nenhuma pausa da thread principal acima de 100 ms** durante a enxurrada, medida por observador do laço de eventos (P4) |
| RB4 | Identidade dos nomes preserva os bytes originais, sem colisões por normalização | O núcleo guarda e compara nomes em bytes; o texto exibido é derivado, nunca usado como chave; o Swift nunca procura um item pelo nome exibido | **Nomes em bytes continuam obrigatórios.** Testes (P1): (1) **no modelo**, nomes NFC e NFD do mesmo texto **coexistindo** como entradas distintas, também na expansão e na filtragem, independentemente do sistema de arquivos local; (2) **os bytes efetivamente devolvidos pelo sistema de arquivos** são os que o núcleo guarda e usa: numa imagem APFS que diferencia maiúsculas (criada no teste, sem `sudo`), maiúsculas diferentes coexistem e NFC e NFD de nomes diferentes voltam como foram criados; numa imagem HFS+, valem os nomes gravados (em NFD, e bytes fora de UTF-8 como o sistema os troca). **Pendente:** coexistência de NFC e NFD em volume real, que nenhum sistema de arquivos local do macOS permite (P1: APFS, HFS+, exFAT e FAT32 recusam o segundo nome), a validar em sistema de arquivos de rede. **SMB continua sem garantia de suporte** |
| RB5 | Mudanças na árvore não apresentam informação obsoleta como atual | Pasta marcada para releitura mostra "verificando" se a releitura demorar mais que um limiar curto; depois de perda, a árvore inteira fica "verificando" até reler; volume sem eventos confiáveis fica "possivelmente desatualizado"; projeto encerrado nunca recebe resultados (T5) | Testes de estados com eventos sintéticos e releitura retida artificialmente (P1, P4) |
| RB6 | Falhas de leitura, permissões negadas e volumes indisponíveis nunca aparecem como pastas vazias | O resultado da listagem distingue lista vazia de erro; erro tem estado próprio ("Sem permissão", neutro, sem orientar ações de permissão; "Volume indisponível"; "Pasta não encontrada"); demora vira "Demorando", com o carregamento preservado (seção 7, item 6) | Testes com pasta `0o000`, pasta apagada durante a listagem, volume desmontado e listagem retida (P1, P3); P0 já confirmou erro em vez de lista vazia para `0o000` |

## 4. Decisões de produto aprovadas (fundador, 2026-11-25)

| ID | Decisão aprovada | Consequências registradas |
| --- | --- | --- |
| D1 | Abas nativas agora; divisões de tela numa etapa futura (caminho N+S preservado) | Cada aba é uma `NSWindow` com o próprio controlador; as abas de um projeto se agrupam por `tabbingIdentifier` próprio; cada janela-aba tem a sua barra lateral, ligada ao mesmo modelo. **Ponto de parada na P3:** isolamento de abas entre projetos ("Mesclar todas as janelas") |
| D2 | Núcleo Rust dono do modelo (arranjo H); o Swift ordena conforme o Finder e adapta o sistema | Módulo novo no núcleo e pedidos novos na fronteira (ADR 0002: dados empacotados) |
| D3 | Adiar o modelo de quatro camadas e várias janelas do mesmo projeto, **sem descartar** | "Um documento, uma janela" continua; nenhuma mudança no núcleo de documentos |
| D4 | **Ajustada pelo fundador** (abaixo) | — |
| D5 | Manter o kqueue para documentos abertos | O FSEvents e o kqueue das pastas amplas servem só à árvore; um aviso da árvore nunca gera aviso num documento aberto |
| D6 | Não persistir o número do último evento | Abrir um projeto sempre parte da listagem atual do disco |
| D7 | **Ajustada pelo fundador** (abaixo e seção 5) | — |
| D8 | A P0 é a etapa de medição do próprio Bloco 8 | O que a P0 não mediu vira ponto de parada nas etapas P3–P5 (seção 9) |

### D4 — Arquivos ocultos (aprovada com ajuste)

1. Arquivos e pastas ocultos aparecem por padrão: nome com ponto e itens marcados como ocultos no Finder (como `~/Library`).
2. `.git` e `.DS_Store` ficam fora da navegação normal.
3. O usuário pode ver também esses itens (detalhe da interface na seção 7, item 1).
4. **O Puga nunca modifica nem exclui arquivos ocultos automaticamente.** Esta regra vale para as partes futuras (operações de arquivo, limpeza, regras de exclusão), não só para a parte 1, que é somente leitura.

### D7 — Raízes amplas (aprovada com ajuste)

Raízes amplas são `/`, a pasta do usuário (`~`), a raiz de qualquer volume e pastas contêineres como `~/Developer`. O critério para reconhecê-las é **o mesmo do ADR 0005, seção 3.1, item 3**: uma definição só, no núcleo. Os contêineres além de `~/Developer` são definidos na implementação, sem criar restrições além das aprovadas (ADR 0005, seção 8). Elas **podem ser abertas** e são classificadas como **pastas amplas**, com estas condições:

| Condição do fundador | Como será cumprida |
| --- | --- |
| Abrir não concede confiança | Nada executa nesta parte. Pelo ADR 0005, raízes amplas **nunca** recebem confiança; abrir não muda isso |
| Sem indexação nem busca recursiva automática | Nada recursivo existe na parte 1. A regra passa a valer para o índice, a abertura rápida e a busca global da parte 2 nessas raízes: só por pedido explícito, com aviso. **"Expandir tudo"** (⌥-clique no triângulo, padrão do `NSOutlineView`) **equivale à expansão normal** numa pasta ampla: mostra só os filhos diretos, sem expandir descendentes. É uma restrição intencional de privacidade (não ler nem observar pastas que o usuário não abriu) e de recursos (limitar listagens e descritores) |
| Observação limitada ao necessário para as pastas expandidas | **Nas pastas amplas, kqueue por pasta expandida (T3, decidida):** o processo não recebe caminhos de fora das pastas expandidas, só o aviso "esta pasta observada mudou". Nos projetos comuns, FSEvents com a filtragem da seção 5 |
| Não atravessar links simbólicos automaticamente | A listagem nunca segue links (T1). Um link para pasta aparece como link e **não é expansível** na árvore. Um link para arquivo só é aberto por ação explícita do usuário; se o destino estiver fora da raiz, abre como documento externo (consolidação 2.3). Vale para todos os projetos |
| Respeitar as permissões e os pedidos de acesso do macOS | Só se lista o que o usuário expande; nenhuma pasta protegida é lida por antecipação. O pedido do sistema aparece em nome do Puga e a escolha é do usuário. Recusa vira "Sem permissão" (RB6), sem nova tentativa em laço. O Puga nunca pede nem orienta o usuário a conceder Acesso Total ao Disco; "Sem permissão" é neutro. Como o macOS responde em pastas protegidas (EPERM, EACCES, `O_EVTONLY`) é hipótese a validar na P3 |
| Limites de recursos | Listagem de cada pasta em segundo plano, cancelada ao recolher a pasta ou fechar o projeto; detecção de lentidão sem abandonar a listagem (seção 7, item 6). **Numa pasta ampla, recolher uma pasta descarta todos os descendentes dela do modelo e o estado visual das subpastas expandidas**; o modelo guarda só o caminho até o que está expandido, e expandir de novo exige nova leitura. "Expandir tudo" equivale à expansão normal, sem expansão recursiva |
| Fechar a raiz a qualquer momento | Fechar a última aba do projeto o encerra (T5: observação parada, trabalho cancelado, modelo liberado; uma conferência da raiz presa no sistema tem o resultado descartado e só é liberada quando a chamada voltar). Um item "Fechar projeto" fecha todas as abas dele de uma vez, perguntando pelos documentos não salvos (seção 7, item 3) |
| A filtragem não é garantia absoluta de privacidade | Seção 5.4 |

## 5. Filtragem de eventos fora das pastas expandidas (D7)

Vale para todo projeto. É exigida pelo fundador para as raízes amplas, onde a diferença entre o que chega e o que interessa é maior.

### 5.0. Qual mecanismo vale em cada caso (T3, decidida)

| Projeto | Mecanismo | O que chega ao processo |
| --- | --- | --- |
| **Pasta ampla** | kqueue, um descritor `O_EVTONLY` por pasta expandida | Só "esta pasta observada mudou" (ou foi renomeada, apagada, ejetada), **sem caminho nem nome de item**. Nada sobre pastas não expandidas |
| **Projeto comum** | FSEvents na raiz | O descrito nas seções 5.1 a 5.3 |

As seções 5.1 a 5.3 descrevem o FSEvents, ou seja, os projetos comuns. Nas pastas amplas, o tratamento recebe o descritor que avisou, marca a pasta correspondente para reler e não há nada a descartar. A memória é a mesma da seção 5.3, sem o lote em trânsito.

### 5.1. O que o processo recebe nos projetos comuns (FSEvents na raiz do projeto)

O FSEvents é recursivo: um fluxo sobre a raiz entrega **toda alteração em qualquer ponto abaixo dela**, não só nas pastas expandidas. Para cada alteração, em lotes, chegam:
- o **caminho completo** do item (texto);
- os **marcadores** (criado, removido, renomeado, modificado, tipo);
- o **número do evento**;
- o **identificador do arquivo** (com dados estendidos).

O `docID` não chega (P0). O conteúdo dos arquivos nunca chega.

O sistema entrega isso a qualquer processo do usuário, sem pedido de acesso. A P0 recebeu eventos de `/Users` e de `/private` observando `/`, e de `Library` observando `~`. Mesmo numa pasta ampla ociosa são dezenas a centenas de caminhos por minuto: 48–286 eventos em 30 s.

### 5.2. O que é feito e o que é descartado

No tratamento do evento, na fila própria do FSEvents (nunca na thread principal), para cada evento do lote:
1. Os marcadores de perda, `MustScanSubDirs` e `RootChanged` são anotados como **sinais de controle**, sem o caminho.
2. O caminho é comparado, **em bytes**, com o conjunto de pastas conhecidas (as expandidas e o caminho até elas): primeiro o caminho da pasta que contém o item, depois o próprio caminho (para o caso de a mudança ser numa pasta conhecida, como renomear ou apagar uma pasta expandida).
3. Se uma das duas for conhecida, **só o identificador interno dessa pasta** entra no conjunto de pastas a reler. O caminho do evento não é copiado.
4. Se nenhuma for conhecida, o evento é **descartado** inteiro: caminho, marcadores, número e identificador. Nada vai para o modelo, para log, para contagem por caminho ou para disco.

O caminho é lido do objeto entregue pelo FSEvents sem montar `String` do Swift (comparação em bytes). O sistema libera o lote quando o tratamento termina.

### 5.3. O que permanece na memória

| Dado | Onde | Quanto tempo |
| --- | --- | --- |
| Modelo das pastas conhecidas: nomes (bytes), tipo e identificador das entradas das pastas expandidas e do caminho até elas | Núcleo | Enquanto a pasta estiver expandida. Numa pasta ampla, recolher descarta os descendentes; num projeto comum, enquanto o projeto estiver aberto (detalhe em T4) |
| Conjunto de pastas a reler (identificadores internos) | Núcleo | Até a releitura |
| Sinais de controle (houve perda, reler subárvore, raiz mudou) | Núcleo | Até a reconciliação |
| Estado visual (expandidas, seleção, rolagem) | Swift, por janela | Enquanto a janela existir. Numa pasta ampla, recolher uma pasta descarta o estado visual das subpastas expandidas dela |
| Lote do FSEvents em trânsito | Memória do sistema e do processo | Só durante o tratamento |

**Nada disso é persistido** (D6). Não há contagem de eventos descartados por caminho; contagens agregadas, se existirem, servem só a testes.

### 5.4. Limites desta garantia

- **É minimização de dados, não isolamento.** O processo recebe os caminhos antes de descartá-los. A memória liberada não é apagada e pode ficar no heap até ser reaproveitada ou ir para a memória de troca (criptografada pelo sistema).
- Um depurador, um despejo de memória ou outro programa com os privilégios do usuário pode ver o que o processo vê. Qualquer processo do usuário pode assinar o mesmo FSEvents.
- O conjunto de pastas conhecidas reflete o que o usuário expandiu. Numa pasta ampla, isso também é informação pessoal; ela fica na memória do processo enquanto estiver expandida.
- A filtragem depende da comparação em bytes estar correta. Ela é coberta por testes (eventos sintéticos de dentro e de fora das pastas conhecidas; nada de fora pode alterar o modelo).
- Nos projetos comuns, o processo recebe todos os caminhos abaixo da raiz; são caminhos do próprio projeto que o usuário abriu. Nas pastas amplas, onde a exposição seria a atividade de toda a pasta do usuário ou do disco, a T3 usa o kqueue, que não entrega caminhos (seção 5.0). Mesmo assim, o conjunto de pastas expandidas fica na memória, com os limites acima.

## 6. Decisões técnicas (T1–T7)

**Situação (fundador, 2026-11-25):** T1, T2, T4, T5 e T6 aprovadas; T7 aprovada com ajuste; **T3 decidida** depois da comparação da seção 6.1, com as condições da seção 6.2. O texto de cada uma é o que foi avaliado, com os ajustes incorporados. Cada uma traz a proposta, a evidência da P0, as alternativas, os benefícios, as consequências e os riscos.

### T1 — Como listar uma pasta (aprovada)

- **Proposta:** no núcleo, `openat` relativo à pasta pai (`O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC`) e `fdopendir`/`readdir`. Lê nome (bytes), tipo e identificador sem `stat`. Data e tamanho só sob pedido (`fstatat` sem seguir links). Links aparecem como links e nunca são seguidos.
- **Evidência:** 100 mil entradas em **42 ms** (o mais rápido medido); resultados iguais às outras três formas em testes (nomes, tipos, identificadores); pasta sem permissão dá erro, nunca lista vazia; `O_NOFOLLOW` recusa abrir um link como pasta; um ciclo de links não é seguido.
- **Alternativas:**

  | Alternativa | 100 mil entradas | Por que não |
  | --- | --- | --- |
  | `std::fs::read_dir` | 48 ms | Por caminho, não por descritor: sujeito a troca de pasta entre conferir e listar |
  | `getattrlistbulk` | 88–100 ms | 2× mais lento para o que a parte 1 usa; útil se um dia a árvore precisar de data e tamanho de todas as entradas |
  | `read_dir` + `lstat` | 198 ms | Um `stat` por entrada |
  | `FileManager` (Swift) | 200–519 ms | 5–12× mais lento; contraria D2 |

- **Benefícios:** desempenho; contenção (sempre relativo à pasta pai, sem seguir links, sem vazar descritores para processos filhos); sem dependência.
- **Consequências:** declarações diretas de funções do sistema no núcleo, com `unsafe` concentrado num módulo, como `core/src/sys.rs`; a mesma descida por descritores serve às operações de arquivo da parte 2.
- **Riscos:**
  - volumes que devolvem tipo "desconhecido" (`DT_UNKNOWN`, comum em rede e exFAT) exigem um `fstatat` por entrada; não medido;
  - um `readdir` num volume de rede que não responde pode bloquear a thread de listagem (não dá para interromper a chamada): a listagem roda numa thread própria, com detecção de lentidão (seção 7, item 6), e nunca bloqueia a thread principal;
  - o descritor aberto durante a listagem atrasa brevemente a ejeção do volume.

### T2 — Ordem do Finder (aprovada)

- **Proposta:** ordenar no Swift, por pasta, fora da thread principal, com `NSArray.sortedArray(using: localizedStandardCompare:)`. O núcleo entrega os filhos em bytes, sem ordem de exibição; o Swift guarda a ordem de cada pasta expandida. Mudanças numa pasta já ordenada são inseridas por busca binária com a mesma comparação. Pastas antes dos arquivos (seção 7, item 4), cada grupo na ordem do Finder.
- **Evidência:** 99.996 de 100 mil posições diferem da ordem por bytes. A comparação do Finder é do Foundation e varia com o idioma e a versão do sistema, segundo a documentação do SDK. 100 mil nomes: **216 ms** pelo `NSArray`, 513 ms pelo `CFStringCompareWithOptionsAndLocale`, 612 ms com `[NSString]`, 772–915 ms com `sorted` do Swift; resultados idênticos. Caminho completo de expandir: 20 entradas 0,06 ms, 10 mil 23 ms, 100 mil 528 ms.
- **Alternativas:** ordem por bytes no núcleo (não é a do Finder); colação no Rust (dependência nova, ainda diferente do Finder); `sorted` do Swift (4× mais lento).
- **Benefícios:** ordem idêntica à do Finder no idioma do usuário; nenhuma dependência.
- **Consequências:** a ordem de exibição não existe no núcleo. Os testes comparam com a própria comparação do sistema, nunca com uma lista fixa. A busca e a abertura rápida da parte 2 terão ordem própria.
- **Riscos:** pastas enormes levam ~0,5 s até aparecer (fica "carregando"); a ordem pode mudar entre versões do macOS (a documentação avisa).

### T3 — Mecanismo e granularidade da observação (decidida: FSEvents nos projetos comuns, kqueue nas pastas amplas)

O texto abaixo é a proposta original, que vale para os **projetos comuns**. Nas pastas amplas vale o kqueue por pasta expandida (seções 6.1 e 6.2).


- **Proposta:** FSEvents sobre a raiz do projeto, **por item** (O2, `FileEvents`), com dados estendidos, `NoDefer`, `WatchRoot` e latência de 0,05 s, numa fila própria. O tratamento só faz o descrito na seção 5.2. Um fluxo por projeto, parado no encerramento (T5).
- **Evidência:**
  - latência p50 de 12–13 ms (contra 142 ms com 0,3 s);
  - **por pasta não reduziu o volume** numa enxurrada (85–90 mil eventos contra 90–100 mil por item) e perdeu eventos igualmente (81–115);
  - por item traz o identificador e entrega renomeações em par, na mesma entrega, com o mesmo identificador;
  - enxurrada de 50 mil arquivos: ~20 mil eventos/s, em ~3.400 entregas.
- **Alternativas:**
  - O1, por pasta: mesmo custo, menos informação;
  - O3, híbrido adaptativo: complexidade que o fundador não assumiu como compensada;
  - O4, releitura periódica: plano B para volumes sem eventos confiáveis;
  - latência 0 (igual a 0,05 s na medição) ou 0,3 s (agrupa mais, mas 10× mais lento para refletir);
  - exclusões nativas do fluxo (até 8 pastas): ficam para a parte 2, com as regras de exclusão;
  - **T3-K, kqueue por pasta expandida** (seção 6.1).
- **Benefícios:** latência baixa; dados suficientes para a reconciliação; API nativa no Swift, sem `unsafe` novo (D2).
- **Consequências:** o processo recebe todos os caminhos abaixo da raiz (seção 5); pastas de compilação (`target/`) geram enxurradas enquanto não houver exclusões (parte 2).
- **Riscos:**
  - o volume de eventos exige tratamento barato; o custo real com o app integrado não foi medido (P4);
  - em compartilhamentos de rede, o FSEvents só vê mudanças feitas pela própria máquina: o estado mostrado é "possivelmente desatualizado", com releitura ao voltar ao app (O4);
  - exFAT medido só em cenários básicos (funciona, com identificadores sintéticos e instáveis e eventos extras de metadados); rede não medida.

### 6.1. T3 × T3-K: comparação que levou à decisão da T3

**T3-K:** um `kqueue` com um descritor `O_EVTONLY | O_CLOEXEC` por pasta expandida, `EVFILT_VNODE` com `EV_CLEAR`, numa thread própria lida em intervalos curtos. O aviso só diz "esta pasta mudou"; quem decide continua sendo a releitura (T4). Medições: [relatório da P0, seção 7](../benchmarks/bloco-8-p0.md).

| Critério | T3 (FSEvents na raiz) | T3-K (kqueue por pasta expandida) |
| --- | --- | --- |
| **Privacidade e exposição de caminhos** | Recebe o caminho de **toda** alteração abaixo da raiz e descarta o que não interessa (seção 5). Pasta do usuário ociosa: 65–87 caminhos em 30 s; `/`: 48–286 | **Não recebe caminhos.** Só avisos das pastas expandidas. Pasta do usuário e `/` ociosas, primeiro nível expandido: **0 avisos** em 30 s; enxurrada numa subpasta não expandida: **0 avisos** |
| **Confiabilidade da detecção** (o que o explorador mostra: nomes e tipos) | Detecta tudo, com marcadores não confiáveis; **não detectou a raiz apagada depois de movida** | Detecta criar, apagar, renomear, mover, maiúsculas, NFD, pasta e link nas pastas expandidas; **detecta a raiz apagada depois de movida** (`DELETE`) e o volume ejetado (`REVOKE`). Não vê conteúdo nem `chmod` de arquivos, que o explorador não mostra. Pasta recriada no caminho da raiz: sem aviso (a T6 cobre) |
| **Perda de eventos e recuperação** | Perdas reais: 0 a 115 `UserDropped` por enxurrada, mesmo com consumidor rápido. Recuperação: reler tudo o que é conhecido (T4) | **Sem perdas por construção:** um registro por descritor, cujos marcadores se acumulam no kernel até a leitura; um consumidor parado 5 s recebeu o aviso acumulado. Recuperação: não precisa; a releitura da pasta avisada basta |
| **Memória, descritores e recursos** | Nenhum descritor por pasta; um fluxo por projeto; trabalho do `fseventsd` com ~20 mil eventos/s em enxurradas | **Um descritor por pasta expandida.** O limite de um app aberto pelo Finder costuma ser 256 (`launchctl limit maxfiles`); o limite efetivo do Puga.app aberto pelo Finder não foi medido (seção 6.2); a tabela do sistema tem 30.720 descritores para **todos** os apps (5 mil pastas = 16%). Memória do processo desprezível (+0,27 MiB para 5 mil); registrar 12–16 µs por pasta. `O_EVTONLY` não impede ejetar volumes |
| **Desempenho em pastas grandes e enxurradas** | ~3.400 entregas e ~100 mil caminhos numa enxurrada de 50 mil arquivos | Lido a cada 50 ms: **70 despertares** na mesma enxurrada; latência p50 0,33 ms (FSEvents: 12–13 ms) |
| **Desempenho em raízes amplas** | O fluxo cobre a árvore inteira, inclusive o que nunca será expandido | Proporcional ao que o usuário expandiu |
| **Complexidade** | Um fluxo por projeto; filtragem em bytes; tratamento de perdas | Ciclo de vida de um descritor por pasta (abrir ao expandir, fechar ao recolher, encerrar o projeto); pasta movida para fora da raiz precisa ter o descritor fechado; elevar o limite de descritores; orçamento com teto |
| **Futuro (parte 2)** | O índice e a busca precisam de observação recursiva: o FSEvents continua necessário | Não serve para observação recursiva (seria um descritor por pasta do projeto) |

**Variantes:**
- **F:** FSEvents em todos os projetos (T3 como está).
- **K-amplas:** T3-K nas pastas amplas, FSEvents nos projetos comuns. Os dois entregam o mesmo sinal ao núcleo ("pasta suja", sinais de controle), então a reconciliação (T4) é uma só.
- **K-todas:** T3-K em todos os projetos na parte 1. Exigiria um teto de descritores também nos projetos comuns, onde "expandir tudo" pode abrir milhares de pastas, e uma troca de mecanismo na parte 2.

**Recomendação: K-amplas** (aceita pelo fundador, seção 6.2):
- **Por quê:** nas pastas amplas, a exposição cai de "toda a atividade da pasta do usuário ou do disco" para zero caminhos, e a confiabilidade melhora (sem perdas; raiz apagada detectada). O desempenho também melhora. O custo de descritores fica limitado, porque nessas raízes "expandir tudo" equivale à expansão normal (D7). Nos projetos comuns, os caminhos recebidos são do próprio projeto, e o FSEvents será necessário na parte 2 de qualquer jeito.
- **Orçamento considerado na comparação (alternativa anterior, não é decisão nem orçamento aprovado; a definição atual é a da seção 6.2):** elevar o limite do processo a 4.096 na abertura do app, dentro do máximo do sistema, e reservar **no máximo 1.024 descritores** para o T3-K no app inteiro. Uma pasta expandida além do orçamento é listada normalmente, mas fica marcada como "possivelmente desatualizada", com a ação "Atualizar" (RB5). Ela nunca passa a ser observada de outro jeito sem aviso.
- **Riscos:**
  - dois mecanismos para testar: o núcleo é o mesmo, mas há dois adaptadores no Swift;
  - pasta movida para fora da raiz (o descritor tem de ser fechado);
  - compartilhamentos de rede não medidos em nenhum dos dois.
- **Complemento em investigação (candidata A2 da T6):** um descritor `O_EVTONLY` na raiz dá à T6 os avisos `DELETE`, `RENAME` e `REVOKE`, inclusive no caso que o FSEvents não viu. Aprovado pelo fundador em 2026-11-26 como direção para implementação e validação (T6).

**Se preferir não ter dois mecanismos:** F, com a filtragem da seção 5 e os limites da seção 5.4. K-todas não é recomendada.

### 6.2. Decisão da T3 (fundador, 2026-11-25)

**K-amplas:** kqueue por pasta expandida nas pastas amplas (D7); FSEvents na raiz nos projetos comuns (T3 original).

**Orçamento:**
- **Teto lógico de até 1.024 descritores para o kqueue no app inteiro**, somando todas as pastas amplas abertas. O teto é lógico: não é uma reserva independente do sistema operacional. Pode ser revisto com medições; não é um valor fixo do produto.
- **Nenhum limite novo de descritores do processo está aprovado, nem 4.096.**
  - A P0 rodou pelo terminal, que herda limite flexível de 1.048.576.
  - O limite de 256 foi simulado com `setrlimit` e chegou a ~252 pastas observadas antes de `EMFILE`.
  - Um app aberto pelo Finder costuma ter limite flexível de 256 (`launchctl limit maxfiles`). Com ele, o teto de 1.024 não é viável.
  - O limite efetivo do Puga.app aberto pelo Finder ainda não foi medido.
- **Medições obrigatórias na P1, antes de propor um limite:**
  1. limites flexível e rígido do Puga.app aberto diretamente pelo Finder;
  2. descritores em uso ao abrir o app, com 1, 10 e 50 documentos, com um projeto comum e durante listagens;
  3. consumo de base do AppKit, de fontes, XPC, logs e demais componentes;
  4. uma reserva explícita para operações normais e transitórias, sobretudo abrir e salvar documentos.
- Só depois disso se propõe um limite (2.048, 4.096 ou outro), justificado pelas medições.
- **Orçamento efetivo do kqueue:** `max(0, min(1.024, limite efetivo − reserva))`.
- **Se o sistema não permitir o limite necessário:** degradação controlada. As pastas afetadas ficam "possivelmente desatualizadas" (condições abaixo), sem comprometer documentos, salvamentos e operações essenciais, que a reserva protege contra `EMFILE`.
- O limite não é elevado a 10.240 para esconder vazamentos. O 256 também não fica como decisão definitiva sem avaliar a capacidade necessária.

**Atualização (fundador, 2026-11-28): limite flexível de 2.048 no lançamento** (evidência em [`bloco-8-p9-limite-descritores.md`](../benchmarks/bloco-8-p9-limite-descritores.md)).
- **Medido pelo Finder:** o Puga.app recebe 256/ilimitado. Com 256, o orçamento do kqueue é **0**: nas pastas amplas, nada abaixo da raiz é observado. Além disso, uma dúzia de projetos comuns abertos esgota o processo, porque cada um mantém o fluxo FSEvents (cerca de 13 descritores num caminho de 9 componentes) e os 2 da raiz.
- **Decidido:** no início do lançamento, o app eleva **só o limite flexível** para 2.048, valor **provisório** em `ProjectExplorerProvisional.descriptorSoftLimit`.
  - O limite rígido nunca é alterado, e um limite flexível já maior nunca é reduzido.
  - Se o rígido for menor que o pedido, ou o sistema recusar, nada é contornado: o app segue com o limite recebido, o orçamento do kqueue é calculado sobre o limite efetivo real (com a degradação controlada acima), e o resultado fica registrado no log do sistema, sem dados de projeto.
- **Com 2.048** (medido pelo Finder): elevação aceita sem erro; orçamento do kqueue de 1.024; sobra de cerca de 900 descritores no pior caso combinado (kqueue cheio e as vagas da P8).
- **Limitações:**
  - acima de 1.024 descritores, nenhum código pode usar `select()` (o executável atual não usa);
  - processos filhos herdam o limite elevado;
  - medido numa máquina só; volumes de rede não medidos.

**Condições do fundador e como serão cumpridas:**

| Condição | Como |
| --- | --- |
| Ao atingir o orçamento efetivo, não abrir novos observadores silenciosamente | Ao expandir uma pasta ampla sem descritor disponível, o núcleo **não registra** o observador e devolve o estado "não observada". Nenhum mecanismo alternativo passa a observá-la sem aviso: nem FSEvents, nem releitura periódica |
| Identificar a pasta afetada como possivelmente desatualizada | A pasta é listada normalmente e fica marcada como **"possivelmente desatualizada"**, na própria linha e no rótulo de acessibilidade |
| Ação "Atualizar" | Disponível na linha marcada (e no menu de contexto): relê a pasta pelo núcleo. Se houver descritor livre nesse momento, ela passa a ser observada e a marca sai |
| Não apresentar dados desatualizados como atuais | A marca fica enquanto a pasta não estiver observada. Ela só sai por uma releitura que termina com a pasta observada; uma releitura sem descritor livre atualiza o conteúdo e mantém a marca. Liberar descritores (recolher outras pastas) não tira a marca sozinho: é preciso reler, porque a pasta pode ter mudado enquanto não era observada |
| Encerramento correto e liberação dos descritores | Recolher uma pasta fecha o descritor dela; numa pasta ampla, recolher também descarta os descendentes e os descritores deles. Pasta observada que some (`DELETE`), sai da raiz (`RENAME` + releitura da pai) ou cujo volume é ejetado (`REVOKE`) tem o descritor fechado. Fechar o projeto fecha todos os descritores dele na ordem da T5 (parar a observação → marcar encerrado → cancelar → liberar). A contagem do orçamento é verificada por teste: depois de fechar todos os projetos, volta a zero |
| Reconciliação centralizada no núcleo | Os dois adaptadores (kqueue e FSEvents, no Swift) só entregam ao núcleo "pasta X suja" e sinais de controle; a releitura, a comparação (T4), os estados e o orçamento de descritores ficam no núcleo. O Swift não decide nada sobre o conteúdo da árvore |

**Testes previstos (P1 e P4):**
- teto artificialmente baixo (por exemplo, 4 descritores): a quinta pasta fica "possivelmente desatualizada" e nada a observa;
- "Atualizar" com e sem descritor livre;
- liberação completa ao recolher, apagar, mover para fora, ejetar (imagem de disco temporária) e fechar;
- os mesmos testes de reconciliação (T4) alimentados pelos dois adaptadores, com o mesmo resultado;
- limite do processo artificialmente baixo: o orçamento efetivo cai, as pastas excedentes ficam "possivelmente desatualizadas", abrir e salvar documentos continuam funcionando, e não há vazamento de descritores.

**Riscos que permanecem documentados:**
- `select()` tem risco ligado ao `FD_SETSIZE` de 1.024 no macOS, sobretudo quando os descritores recebem números acima desse valor.
- O Rust padrão e o Dispatch não foram identificados como dependentes de `select()` neste projeto. Bibliotecas de terceiros futuras devem ser auditadas.
- Processos filhos podem herdar o limite elevado. A questão importa para uma parte futura.
- Se A2 for aprovada (T6), o descritor adicional da raiz entra na reserva ou recebe justificativa orçamentária própria. Nas pastas amplas, ele reutiliza o descritor do kqueue.

### T4 — Reconciliação (aprovada)

- **Proposta:**
  - O núcleo relê cada pasta marcada e compara com o modelo por **nome (bytes), tipo e identificador**:
    - nome novo: criação;
    - nome que sumiu: remoção;
    - mesmo identificador em outro nome ou pasta conhecida: renomeação ou movimentação;
    - mesmo nome com identificador novo: **substituição** (não é remoção).
  - `MustScanSubDirs` relê a subárvore conhecida; **perda relê tudo o que é conhecido**; nenhum marcador é tratado como fato.
  - Releituras da mesma pasta são agrupadas, no máximo uma a cada 250 ms (valor a confirmar na P4), com estado "verificando" se demorar.
  - Num projeto comum, o modelo mantém as pastas já listadas enquanto o projeto está aberto; numa pasta ampla, só as expandidas (D7).
- **Evidência:**
  - marcadores acumulados: um "modificar" chegou como `Renamed,Modified`, um "apagar" como `Removed,Renamed`;
  - perdas de 0 a 115 por enxurrada, mesmo com consumidor rápido; com consumidor lento, quase tudo perdido (626 de ~100 mil);
  - salvamento atômico troca o identificador do arquivo (Puga e `Data.write(.atomic)`);
  - `docID` nunca atribuído;
  - pasta de 20 entradas relida em 0,04 ms.
- **Alternativas:** aplicar os eventos diretamente (rejeitada pelos marcadores acumulados e pelas perdas); releitura periódica de tudo (cara; só como O4); renomeação só pelo identificador (falha em salvamentos atômicos e hard links; a orientação do fundador é não depender só dele).
- **Benefícios:** cumpre RB1 e RB5; correção testável por diferencial com eventos sintéticos; a mesma lógica serve depois de uma perda e na abertura.
- **Consequências:** custo de releitura proporcional às pastas conhecidas e alteradas; renomeação vista como remoção + criação quando o par cai em pastas não conhecidas (estado visual daquele item se perde).
- **Riscos:** em exFAT, os identificadores são sintéticos e podem mudar (complemento da P0), então renomeações aparecem como remoção + criação (o estado visual do item se perde, nenhum dado errado); uma pasta enorme mudando sem parar (por exemplo, `target/debug/deps` durante a compilação) relida repetidamente, limitada pelo agrupamento; a releitura de tudo depois de uma perda cresce com o número de pastas expandidas.

### T5 — Geração do projeto e encerramento (aprovada)

- **Proposta:**
  - Cada projeto aberto recebe uma **geração** que nunca se repete. Todo lote, pedido de listagem e resultado carrega projeto e geração, e um resultado de geração encerrada é descartado.
  - Ordem de encerramento: parar e invalidar o fluxo → marcar o projeto encerrado → cancelar listagens → liberar o modelo.
  - Uma conferência da raiz (T6) presa no sistema não é liberada no encerramento: o resultado é descartado pela geração, e a pendência continua contando para a raiz até a chamada original voltar.
  - A interface ignora avisos de projetos ou janelas que não existem mais.
- **Evidência:** a documentação do FSEvents garante que, depois de `FSEventStreamStop`, o tratamento não é mais chamado (consolidação 5.1). As listagens em andamento não têm essa garantia. A P0 não mediu o encerramento.
- **Alternativas:** confiar só no `Stop` (não cobre listagens em voo); referências fracas no Swift (não protegem o núcleo).
- **Benefícios:** eventos atrasados nunca modificam projeto encerrado (princípio 5 da consolidação); fechar a raiz a qualquer momento (D7) fica seguro.
- **Consequências:** um campo a mais em cada mensagem da fronteira.
- **Riscos:** baixos; a ordem de encerramento precisa de teste com listagem retida artificialmente.

### T6 — Identidade da raiz (aprovada)

- **Proposta:** identidade da raiz pela tripla do ADR 0005 (volume, identificador da pasta, data de criação), conferida na abertura, em todo `RootChanged` e periodicamente (a cada poucos segundos, fora da thread principal, com tempo limite). Na parte 1:
  - mesma identidade em caminho novo: o projeto **acompanha** a pasta e atualiza o caminho exibido;
  - identidade diferente no caminho: "A pasta foi substituída", e o projeto deixa de listar até ser reaberto;
  - pasta sumida: "Pasta não encontrada";
  - volume desmontado: "Volume indisponível";
  - conferência em andamento: "Verificando…", sem concluir nada;
  - conferência que passa do tempo limite: "O volume não responde". Aplica-se o efeito de segurança da desconexão, sem atribuir causa: o Puga não afirma que o volume foi desmontado nem que a pasta sumiu.
  - **Efeito de segurança da desconexão** ("Volume indisponível" e "O volume não responde"): a árvore deixa de ser apresentada como atual e não fornece dados como válidos. O modelo não é apagado silenciosamente. A situação nunca é tratada como exclusão da pasta ("Pasta não encontrada").
  - No máximo uma conferência pendente por raiz, inclusive entre fechar e reabrir o projeto. "Tentar de novo" só aparece quando não há chamada pendente. Como reconhecer a mesma raiz para essa regra, pelo caminho ou pela identidade, fica em aberto para investigação na P1.
- **Como acompanhar a raiz (investigação obrigatória na P1, sem solução escolhida).** O problema é reconhecer a mesma raiz quando ela é renomeada, movida, enviada ao Lixo ou removida, sem confundi-la com outra pasta que apareça no caminho antigo.
  - **A2 (aprovada em 2026-11-26 como direção para implementação e validação):** descritor `O_EVTONLY` na raiz, com kqueue, e o `F_GETPATH` para obter o caminho atual. Condições: o `F_GETPATH` dá só um caminho candidato, nunca prova de identidade; o candidato é aberto com `O_NOFOLLOW | O_DIRECTORY` e a identidade é conferida pelo descritor aberto (`O_EVTONLY`, que não impede ejetar o volume, ao contrário de um descritor comum), e as operações seguintes partem dele; a conferência periódica continua obrigatória; a identidade original nunca é reassociada a outra pasta.
  - **A3 (em avaliação):** `fsgetpath` a partir do identificador da raiz. Ainda não está demonstrado que funcione em todos os volumes.
  - **Descartadas:**
    - A4, observar a pasta pai: expõe nomes e caminhos de itens irmãos;
    - A5, kqueue na pasta pai: só avisa que ela mudou, sem dar o caminho novo da raiz.
  - **Cenários da comparação, um a um:** raiz movida, renomeada, enviada ao Lixo ou excluída; outra pasta criada no caminho antigo; volume ejetado; volumes APFS e exFAT; volume de rede, se possível.
  - **Também se examina:** o ciclo de vida do descritor da raiz, o comportamento no Lixo, a identidade instável em exFAT, o SMB (ainda não medido) e as falhas do `F_GETPATH`. A3 é avaliada sem presumir que funcione em todos os volumes.
  - **Pastas amplas:** o descritor da raiz reutiliza o descritor kqueue que a raiz já tem, sem contar duas vezes no orçamento (seção 6.2).
  - **Regras de segurança:**
    1. O projeto nunca é associado automaticamente a outra pasta só porque ela apareceu no caminho antigo.
    2. Se A2 for confiável nos cenários relevantes, os resultados vão ao fundador para aprovação.
    3. Se o `F_GETPATH` falhar, avalia-se A3.
    4. Se nenhuma alternativa preservar a identidade com segurança, a P1 para e apresenta outras opções.
    5. Nenhum mecanismo alternativo automático é adotado sem demonstrar que a identidade e os estados são preservados.
    6. A conferência periódica continua obrigatória (ADR 0005, seção 3.2, item 5), qualquer que seja a alternativa.
- **Evidência:** renomear a raiz gera `RootChanged` (número 0); **apagar a raiz depois de movida não gera evento nenhum**; recriar uma pasta no mesmo caminho gera `RootChanged`.
- **Alternativas:**
  - só o caminho: rejeitada no ADR 0005;
  - só o `RootChanged`: perde a raiz apagada depois de movida;
  - manter um descritor da raiz aberto com `O_EVTONLY` e consultar o caminho atual por `F_GETPATH`: é a candidata A2 (acima), em investigação na P1; mantém um descritor por projeto e **não dispensa** a conferência periódica. Medido no complemento da P0: o descritor recebe `RENAME`, `DELETE` (inclusive da raiz apagada depois de movida) e `REVOKE`; ver seção 6.1.
- **Benefícios:** coerente com o ADR 0005 (a confiança futura usa a mesma identidade); cobre o caso medido sem evento.
- **Consequências:** uma conferência periódica por projeto aberto.
- **Riscos:** o intervalo entre conferências deixa uma janela; volumes sem identificador estável (exFAT, rede, imagens) tratam a raiz como nova a cada abertura (ADR 0005, seção 3.7); em compartilhamentos SMB, o comportamento não foi medido.

### T7 — Ritmo das atualizações na interface (aprovada com ajuste)

- **Proposta:**
  - O núcleo publica mudanças por pasta, em lotes.
  - **Ajuste do fundador:** ~10 atualizações por segundo é uma **referência de agrupamento, não um limite rígido**. O agrupamento não pode prejudicar a responsividade nem esconder alterações importantes:
    - a primeira mudança depois de um período quieto é aplicada **na hora**; o agrupamento só atua quando as mudanças chegam em sequência;
    - são aplicadas sem esperar o agrupamento: erro e mudança de estado (sem permissão, indisponível, o volume não responde, demorando, pasta não encontrada), mudança na raiz, remoção ou substituição do item selecionado ou de um arquivo aberto numa aba, e o fim de uma releitura depois de perda;
    - enquanto há mudanças agrupadas ainda não aplicadas, a pasta mostra "verificando" pelo limiar de 300 ms (RB5): o agrupamento nunca deixa uma informação antiga parecer atual.
  - A interface atualiza só as pastas expandidas, sem animação durante enxurradas, preservando seleção, expansão e rolagem.
  - Uma mudança grande numa pasta enorme é aplicada como recarga daquela pasta, não item a item.
- **Evidência:**
  - ~3.400 entregas em 5 s numa enxurrada;
  - no `NSOutlineView`, expandir 100 mil linhas custa ~90 ms e recolher 52–56 ms na thread principal;
  - rolagem p95 de 1,3 ms (sobra tempo para atualizações pequenas).
- **Alternativas:** aplicar cada entrega (milhares de passagens pela thread principal); recarregar a árvore inteira (perde estado e custa caro); limitar por tempo sem limite de tamanho.
- **Benefícios:** cumpre RB3; a interface reflete mudanças em até ~100 ms mais o tempo de releitura.
- **Consequências:** nas enxurradas, uma mudança comum pode esperar até ~100 ms (referência) para aparecer; as importantes não esperam.
- **Riscos:** a substituição de uma pasta de 100 mil itens ainda custa ~90 ms na thread principal (no limite do RB3); medir na P4 e, se passar do limite, dividir a aplicação.

## 7. Detalhes de implementação

Surgiram dos ajustes de D4 e D7 e da P0. **Aprovados pelo fundador em 2026-11-25**, com o item 6 ajustado por ele; o item 5 virou a seção 6.1.

| # | Ponto | Decisão |
| --- | --- | --- |
| 1 | Ver `.git` e `.DS_Store` (D4, item 3) | **Aprovado:** "Mostrar itens ocultados pelo Puga" no menu Visualizar, com marca de seleção e ⇧⌘. (o atalho do Finder), por janela, **sem persistir** a escolha |
| 2 | Abrir pasta pelo menu | **Aprovado:** o painel Abrir (⌘O) passa a aceitar pastas, sem item novo |
| 3 | Fechar a raiz (D7) | **Aprovado:** item "Fechar projeto" no menu Arquivo, que fecha todas as abas do projeto e pergunta pelos documentos não salvos |
| 4 | Pastas e arquivos | **Aprovado:** pastas primeiro, cada grupo na ordem do Finder |
| 5 | T3-K | Passou para as seções 6.1 e 6.2: adotada nas pastas amplas |
| 6 | Listagem demorada | **Ajustado pelo fundador** (abaixo) |
| 7 | Limiar do "verificando" (RB5) | **Aprovado:** o estado aparece se a releitura passar de 300 ms |

**Item 6, listagem demorada (ajuste do fundador).** Os 5 s são um **limite de detecção de lentidão, não de abandono**. Uma listagem legítima nunca é descartada por demorar. Passado o limite:
1. A pasta mostra que está demorando ("Demorando…"), **mantendo o estado de carregamento**. A listagem continua.
2. O usuário pode **tentar de novo**. A nova tentativa começa uma listagem nova, numa thread nova (uma chamada presa no sistema não pode ser interrompida), e vale o resultado mais recente que terminar. A anterior, se terminar depois, é descartada pela geração (T5).
3. **Nenhum resultado parcial** é mostrado como listagem completa: a pasta só mostra conteúdo quando a listagem terminou; um erro no meio vira estado de erro, nunca a parte já lida.
4. Demora e falha **nunca** são interpretadas como pasta vazia (RB6). "Volume indisponível" só aparece quando o sistema informa isso (volume desmontado ou erro do sistema), nunca só por demora.
5. Recolher a pasta ou fechar o projeto cancela a espera; a thread presa, se houver, é liberada quando o sistema responder, e o resultado é descartado.

As chamadas de listagem presas no sistema (inclusive o acúmulo de tentativas do item 2) serão investigadas separadamente na P1, com proposta própria. A regra de conferência pendente da T6 não se estende automaticamente às listagens.

**Atualização (fundador, 2026-11-27, depois da investigação P7):** a P7 mediu chamadas realmente presas no kernel ([`bloco-8-p7-listagens-presas.md`](../benchmarks/bloco-8-p7-listagens-presas.md)): elas não podem ser interrompidas, e uma tentativa nova na mesma pasta fica presa do mesmo jeito. Decidido (implementação e evidência em [`bloco-8-p8-vagas.md`](../benchmarks/bloco-8-p8-vagas.md)):
- **A.** No máximo uma listagem pendente por pasta, também no núcleo. **Substitui o ponto 2 acima:** enquanto a anterior não volta, a pasta mostra "Demorando…" sem "Tentar de novo" nem "Atualizar"; depois que ela volta com erro, "Atualizar" relê.
- **B.** As operações que podem ficar presas (listagem, abertura do descritor kqueue de uma pasta, criação do fluxo FSEvents, conferência da raiz) nunca rodam numa fila que outras operações esperam. A batida da conferência só agenda.
- **C.** Vagas reais: a vaga e os descritores temporários só voltam quando a chamada termina; tempo limite não é cancelamento. Dois níveis de limite, por montagem e no app inteiro, com folga para montagens sem vaga em uso. As conferências têm vagas próprias. Sem vaga, a pasta mostra "Aguardando outras leituras deste volume". Valores **provisórios** em `ProjectExplorerProvisional`.
- **D.** A conferência da raiz é independente das listagens. Uma pasta demorada não é "O volume não responde": com leituras presas e a raiz respondendo, o cabeçalho mostra um aviso neutro. O tempo limite do C4 conta do início da execução da conferência; uma conferência esperando vaga mostra "Aguardando para verificar este volume" e não é C4.
- **E. Limitação do macOS:** com uma chamada em espera não interrompível no kernel, o processo não termina (nem por `SIGKILL`) e o volume não é ejetado até o sistema responder. O Puga não promete encerrar nem ejetar nesse caso e não acumula tentativas que piorem a situação.

## 8. Privacidade e segurança

- Nenhum acesso de rede; nenhum processo executado.
- Nesta parte, nada do projeto é persistido além dos recentes do sistema: a raiz entra nos recentes como qualquer arquivo.
- Nada da árvore é registrado em log.
- Eventos fora das pastas conhecidas são descartados no tratamento (seção 5), com os limites da seção 5.4.
- Descritores com `O_CLOEXEC`; nenhum link seguido na listagem nem expandido na árvore.
- **Estado restrito nesta parte (interpretação adotada para a parte 1 em relação ao ADR 0005, seção 3.4):** todos os projetos são restritos por construção, porque nenhum processo, tarefa, servidor ou código é executado. Como não há decisão de confiança acionável, esta parte não tem faixa explicativa, indicador permanente de estado nem folha de confiança. O ADR 0005 não traz essa condição; ela é uma interpretação desta parte. O núcleo não guarda um estado explícito de "restrito": ele só será introduzido quando algum recurso depender de confiança.
- Nenhum recurso que execute código ou processos é integrado sem que o fluxo completo de confiança do ADR 0005 esteja definido e implementado: faixa explicativa, indicador permanente, folha de confiança, "Continuar restrito", persistência aplicável e gerenciamento em Ajustes. O desenho desse fluxo passa pela etapa de design do ADR 0005 (seção 8) antes de qualquer implementação que dependa dele.
- Nenhum texto ou elemento visual sugere que abrir um projeto significa que ele foi verificado, é confiável ou está seguro.
- Raízes amplas nunca recebem confiança.

## 9. Critérios de aceitação

1. Abrir pasta pelo painel, pelo Dock, arrastando para a janela e pelo Abrir recente.
2. Ordem da árvore igual à da comparação do Finder (comparação automática).
3. Expandir uma pasta de 10 mil entradas: primeiras linhas na tela em **menos de 100 ms** (P0: ~81 ms).
4. Pasta de 100 mil entradas: a thread principal nunca fica parada mais de 100 ms (P0: 94 ms no `expandItem`).
5. Mudança externa numa pasta expandida aparece em até cerca de 1 s.
6. RB1–RB6 verificados como na seção 3.
7. Pastas amplas: observadas por kqueue, sem receber caminhos de pastas não expandidas; orçamento efetivo do kqueue respeitado (`max(0, min(1.024, limite efetivo − reserva))`, seção 6.2), com "possivelmente desatualizada" e "Atualizar" além dele; contagem de descritores de volta a zero depois de fechar os projetos; reconhecidas pelo critério do ADR 0005; "Expandir tudo" equivale à expansão normal, sem expansão recursiva; descendentes e estado visual das subpastas descartados ao recolher, com nova leitura ao expandir de novo; nenhuma leitura de pasta não expandida (verificada por contagem de listagens em teste).
8. Abas de projetos diferentes não se misturam sozinhas; arquivos fora de projetos abertos se comportam como hoje.
9. VoiceOver percorre a árvore com o estado no rótulo.
10. Nenhum símbolo de rede, nenhum processo executado, nenhum dado do projeto persistido nesta parte.
11. Todas as baterias existentes sem regressão.

## 10. Etapas e pontos de parada

| Etapa | Conteúdo | Ponto de parada |
| --- | --- | --- |
| P0 | Medições (inclusive T3-K) e este ADR | Concluída: texto final confirmado e commit autorizado (2026-11-25) |
| P1 | Núcleo: projeto, raiz com identidade, pasta ampla, listagem, reconciliação, filtragem e orçamento de descritores, com testes diferenciais e de nomes em bytes; medições de limite e reserva de descritores (seção 6.2); comparação de A2 e A3 (T6) | Resultados de A2 e A3 e proposta de limite de descritores, para aprovação do fundador |
| P2 | Fronteira (pedidos e mudanças em bytes) | — |
| P3 | App: abrir pasta, janela de projeto, barra lateral, abrir arquivo como aba, itens ocultados pelo Puga, "Fechar projeto" | Isolamento de abas entre projetos; **VoiceOver real numa pasta de 100 mil itens (RB2)**; pedidos de acesso do macOS, com validação das hipóteses sobre EPERM, EACCES e `O_EVTONLY` em pastas protegidas |
| P4 | Observação (FSEvents nos projetos comuns, kqueue nas pastas amplas, teto de descritores) e estados visíveis | **Digitação p99 e pausas da thread principal durante enxurrada (RB3)** |
| P5 | Medições, regressões, macOS 15 se houver máquina, registro no `STATE.md` | Validação manual do fundador |

Na execução, as etapas foram desdobradas em P1–P9 e nos passos de conclusão 1–7. O resultado está na seção 13.

## 11. Consequências

**Positivas:** o Puga passa a servir num projeto real; a base (raiz com identidade, modelo no núcleo, observação reconciliada) é a mesma que a parte 2, o LSP e a confiança vão usar; nenhuma dependência nova.

**Negativas:** um bloco grande (cinco etapas); o explorador sem abertura rápida ajuda menos até a parte 2; dois observadores (kqueue para documentos, FSEvents para a árvore); uma barra lateral por janela-aba; dois mecanismos de observação para manter (kqueue nas pastas amplas, FSEvents nos projetos comuns), além do kqueue dos documentos abertos; um orçamento de descritores a respeitar.

## 12. Relação com outros documentos

- **ADR 0005:** sem alteração.
  - A ausência de faixa, indicador e folha de confiança na parte 1 é uma interpretação da seção 3.4 adotada para esta parte (seção 8), não uma condição prevista no ADR 0005.
  - A lista de raízes recusadas (3.1, item 3) continua valendo para a **confiança**; este ADR decide só que elas podem ser **abertas para ler**, como pastas amplas. Era a leitura (i) do `WORKSPACE.md`, seção 6.2, e a recomendação da D-W35.
  - A identidade da raiz (3.2) é a mesma.
- **Análise consolidada (decisões D-W):**
  - decididas por este ADR: D-W3 (como D1), D-W4 (como D2), D-W1 e D-W2 (adiadas, D3), D-W6 (D5), D-W7 (D6), D-W23 (D4, com ajuste) e D-W35 (D7, com ajuste);
  - D-W5 (granularidade): decidida pela T3: por item (O2) nos projetos comuns; nas pastas amplas, kqueue por pasta expandida (seções 6.1 e 6.2);
  - as demais continuam abertas para as partes seguintes.
  - A "PoC-W" da consolidação (seção 13) foi substituída, **para a parte 1**, pela P0 (D8). As investigações que a P0 não fez continuam valendo para as partes seguintes.
- **`WORKSPACE.md` (proposta inicial), superado em:**
  - ordenar no núcleo (seção 2.2): agora no Swift, D2 e T2;
  - FSEvents por FFI no núcleo (W4): agora no Swift, D2 e T3, e kqueue por pasta nas pastas amplas;
  - a lista "sempre escondida" (seção 2.4): agora só `.git` e `.DS_Store`, visíveis sob pedido, D4.
- **ADR do workspace completo:** este ADR cobre só a parte 1. As partes seguintes terão ADR próprio ou emendas a este, conforme o fundador decidir.

## 13. Fechamento da parte 1 (fundador, 2026-11-28)

**Branch:** `bloco-8-projeto`, de `c2f69c7` (P0) a `431fcaf` (passo 4), mais o commit deste fechamento. Não integrada em `main`.

### 13.1. O que foi entregue

| Etapa | Commit | Relatório |
| --- | --- | --- |
| P0: medições e este ADR | `c2f69c7`, `d72d6cb` | [bloco-8-p0](../benchmarks/bloco-8-p0.md) |
| P1: núcleo (listagem, modelo, reconciliação, raiz A2) e medições de descritores | `ad28400`, `600afc4` | [medições](../benchmarks/bloco-8-p1-medicoes.md), [A2](../benchmarks/bloco-8-p1-a2-c3.md), [núcleo](../benchmarks/bloco-8-p1-nucleo.md) |
| P2: fronteira UniFFI, em bytes | `fe6e039` | [bloco-8-p2](../benchmarks/bloco-8-p2-fronteira.md) |
| P3: camada Swift (`ProjectSession`) | `b55164a` | [bloco-8-p3](../benchmarks/bloco-8-p3-camada-swift.md) |
| P4: observação (FSEvents, kqueue) e conferência da raiz | `51e7efe` | [bloco-8-p4](../benchmarks/bloco-8-p4-observacao.md) |
| P5: explorador na interface | `44fdf62` | [bloco-8-p5](../benchmarks/bloco-8-p5-explorador.md) |
| P6: revelar o arquivo atual; digitação durante enxurrada (RB3) | `c23de83` | [bloco-8-p6](../benchmarks/bloco-8-p6-revelar-e-rb3.md) |
| P7: investigação das listagens presas | `e12b5c9` | [bloco-8-p7](../benchmarks/bloco-8-p7-listagens-presas.md) |
| P8: vagas reais (decisões A–E, seção 7, item 6) | `6c41b75` | [bloco-8-p8](../benchmarks/bloco-8-p8-vagas.md) |
| P9: limite flexível de 2.048 no lançamento; correção do G5 | `ec10b04` | [bloco-8-p9](../benchmarks/bloco-8-p9-limite-descritores.md) |
| Passos 1–4: lista de raízes no núcleo; raiz com volume morto (defeito não confirmado); `Puga.app` final pelo Finder; regressão completa | `114325f`, `68d374d`, `d817bf1`, `431fcaf` | [passos 1 a 4](../benchmarks/bloco-8-passos-1-a-4.md) |

### 13.2. Validação manual (passo 5)

Registros definitivos do fundador, pelo [roteiro](../benchmarks/bloco-8-roteiro-validacao-manual.md):

| Item | Registro |
| --- | --- |
| M1. VoiceOver numa pasta de 100 mil itens (RB2, critério 9) | **Aprovado** |
| M2. Isolamento de abas entre projetos, com "Combinar todas as janelas" (critério 8) | **Não validado**: não foi possível reproduzir o teste no ambiente do fundador. Não é reprovação nem defeito confirmado |
| M3. Abrir pasta pelo Dock, arrastando e pelo Abrir recente (critério 1) | **Aprovado** |
| M4. Pastas protegidas pelo macOS (D7) | **Aprovado** |
| M5. Uso geral do explorador | **Aprovado** |
| M6. Desempenho percebido (critérios 3 e 4) | **Não validado**: não foi possível reproduzir o teste para um parecer confiável. Não é reprovação nem defeito confirmado |

### 13.3. Limitações de ambiente (passo 6): riscos aceitos

| # | Limitação | Decisão do fundador |
| --- | --- | --- |
| A1 | Tudo foi medido no macOS 26.7.3; o mínimo do app é o macOS 15 | **Risco aceito.** A parte 1 **não foi validada no macOS 15**; nenhuma compatibilidade com ele é afirmada por este bloco |
| A2 | Volumes de rede (NFS, SMB) não medidos | **SMB continua sem garantia de suporte**; a coexistência de NFC e NFD em volume real (RB4 em rede) **continua pendente** |
| A3 | Medições numa máquina só (Mac mini, Macmini9,1) | **Risco aceito**: valem as margens medidas nessa máquina |

### 13.4. Critérios de aceitação (seção 9)

| # | Situação |
| --- | --- |
| 1 | Atendido: painel Abrir, Dock, arrastar e Abrir recente (bateria do explorador; M3) |
| 2 | Atendido: comparação automática com a ordem do Finder (bateria do explorador) |
| 3 | Atendido pela medição automática (10 mil entradas: 57–98 ms nas execuções da P5 ao passo 4). Percepção manual (M6) não validada |
| 4 | Atendido pela medição automática (100 mil entradas: maior pausa de 79–96 ms). Percepção manual (M6) não validada |
| 5 | Atendido: 13–14 ms até a árvore (P5); M5 aprovado |
| 6 | RB1, RB3, RB5 e RB6 atendidos pelas baterias; RB2 atendido (M1); RB4 atendido nos volumes locais, **pendente em rede** (A2) |
| 7 | Atendido pelas baterias (P4, P5, P8, P9), com o orçamento calculado sobre o limite efetivo real; M4 aprovado |
| 8 | Implementado e coberto pela bateria do explorador (agrupamento de abas próprio por projeto). **Validação manual (M2) não feita** |
| 9 | Atendido: bateria de acessibilidade e M1 |
| 10 | Executável final com 0 símbolos de rede; nenhum processo executado pelo app; o Abrir recente usa a lista do sistema, como já fazia com documentos |
| 11 | Atendido (passo 4), com as 3 falhas de pixels da bateria de edição anteriores à P5 |

### 13.5. O que continua aberto depois da parte 1

- **Valores provisórios**, sem decisão definitiva: os limites das vagas (`ProjectBlockingRegistry`: 8 por montagem, 32 no app, folga 8, 8 conferências, 96 e 16 descritores temporários), a reserva de 265 descritores e o limite flexível de 2.048 (`ProjectExplorerProvisional`).
- **Limitação do macOS** (seção 7, item 6, E): com uma chamada presa no kernel, o processo não termina e o volume não é ejetado até o sistema responder.
- **Classificação durante leitura** (P8): uma mudança vista no meio de uma leitura pode ser classificada como remoção mais criação; o modelo termina igual ao disco. Observada uma vez na bateria P4 durante os passos 1–4.
- **Não validados:** macOS 15 (A1), volumes de rede (A2), M2 e M6.
- **Riscos da seção 6.2** (`select()` acima de 1.024 descritores, herança do limite pelos processos filhos) continuam documentados.
- O `F_GETPATH` continua sendo só um caminho candidato da raiz (T6).
