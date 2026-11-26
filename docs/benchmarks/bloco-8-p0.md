# Bloco 8, P0 — medições para abrir pasta e explorador

- **Data:** 2026-11-25
- **Branch:** `bloco-8-projeto` (a partir de `main` em `1c99d55`)
- **Máquina:** Mac de referência (Mac mini M1, 8 GB), macOS 26.7.3, APFS sem diferenciar maiúsculas (e, por isso, sem diferenciar normalização Unicode). **macOS 15 não medido.**
- **Código:** `poc/project/` (descartável, sem dependências; `poc/project/run.sh`). Resultados brutos: [`bloco-8-p0-raw/`](bloco-8-p0-raw/).
- **Decisão que esta etapa alimenta:** [ADR 0006 (proposta)](../decisions/0006-project-explorer.md).

## Resumo

| Pergunta | Resposta medida | Consequência (ADR 0006) |
| --- | --- | --- |
| Listar no Rust ou no Swift? | Rust por descritor (`openat` + `fdopendir`/`readdir`): **42 ms** por 100 mil entradas; `FileManager` só nomes: 200 ms; `FileManager` com tipo: **519 ms**. Rust → bytes → `[Entry]` no Swift: **102 ms** | Listagem no núcleo (arranjo H) |
| `getattrlistbulk` compensa? | Não neste caso: 88–100 ms, o dobro do `readdir`, porque também lê atributos que o W1 não usa | `readdir` sobre descritor; data e tamanho só sob pedido |
| Ordem do Finder no Rust? | Não dá: 99.996 de 100 mil posições diferem da ordem por bytes; `localizedStandardCompare` não existe fora do Foundation | **A ordem fica no Swift** (apresentação), fora da thread principal |
| Custo da ordem do Finder | 100 mil nomes: **216 ms** (`NSArray.sortedArray(using:)`) a **915 ms** (`sorted` do Swift com a mesma comparação); 200 nomes: 1,3 ms; 10 mil: incluído no caminho abaixo | Usar o caminho do `NSArray`; nunca na thread principal |
| Expandir uma pasta de 10 mil (meta proposta: < 100 ms) | Listar + decodificar + ordenar: **23 ms** (fundo); `expandItem` + primeiro quadro: **58 ms** (principal). Total ≈ **81 ms** | Meta atingível |
| Pasta de 100 mil | Fundo ≈ 528 ms; principal: `expandItem` 90 ms + quadro 4 ms | Não trava, mas a linha mostra "carregando" por ~0,5 s |
| `NSOutlineView` com 100 mil linhas | Rolagem p50 0,7 ms, p95 1,3 ms; saltos ≤ 6 ms; recolher 52–56 ms; 34 células criadas no total; memória +25 MiB | Adequado |
| Acessibilidade da árvore | `AXVisibleRows` 0,2 ms; contagem 0,01 ms; intervalo de 30 linhas 0,09 ms; **`AXRows` completo: 276–281 ms** com 100 mil linhas | Risco a conferir com o VoiceOver real (P3) |
| FSEvents: latência | Com `NoDefer`, latência 0 ou 0,05 s: p50 **12–13 ms**; latência 0,3 s: 142 ms | Latência 0,05 s |
| FSEvents: enxurrada (50 mil arquivos criados e apagados em ~5 s) | 85–100 mil eventos em ~3.000–3.400 entregas, **com e sem perdas** (`UserDropped`: 0 a 115 por rodada, sem padrão estável), por item **e** por pasta | Perdas são caso normal: releitura de tudo o que é conhecido |
| Por pasta reduz volume? | **Não** neste macOS: por pasta entregou 85–90 mil eventos (3 caminhos distintos), por item 90–100 mil | Por item (O2): mesmo custo e mais informação |
| Marcadores confiáveis? | **Não:** marcadores se acumulam (um "modificar no lugar" chegou como `Renamed,Modified`; um "apagar" como `Removed,Renamed`) | Eventos só marcam pastas sujas; a listagem decide |
| `docID` | **Nunca atribuído** nos cenários (nem com `WithDocID`): o sistema só atribui quando alguém pede rastreamento | Não serve para identidade de documento |
| Salvamento atômico | Puga (temporário + `rename`) e `Data.write(.atomic)`: o arquivo **troca de identificador**; renomeações chegam em par, na mesma entrega, com o mesmo `fileID` | Documentos abertos continuam com kqueue + `DiskStatus` |
| Raiz renomeada | `RootChanged` (número 0) + `Renamed,Dir`; apagar a raiz já movida: **nenhum evento**; recriar no mesmo caminho: `RootChanged` | Conferir a identidade da raiz (volume + identificador + criação) em todo `RootChanged` e periodicamente |
| Raízes amplas ociosas (30 s, sessão de trabalho normal) | Pasta do usuário: 65–87 eventos; `/`: 48–286 eventos; quase tudo em `Library` e `Users` | Custo de observação baixo; a questão é privacidade, pedidos do macOS e trabalho recursivo futuro (D7) |

## 1. Listagem

Cache quente (a primeira execução de cada caso é descartada), mediana de 9.

**Uma pasta com 100 mil entradas** (nomes com números, maiúsculas, acentos NFC e NFD, ocultos):

| Forma | Mediana |
| --- | --- |
| Rust `openat` + `fdopendir`/`readdir` (nome, tipo, identificador) | **42 ms** |
| Rust `std::fs::read_dir` (por caminho) | 48 ms |
| Rust `getattrlistbulk` só nome, tipo e identificador | 91 ms |
| Rust `getattrlistbulk` com data e tamanho (16, 64 ou 256 KiB de buffer: igual) | 99–100 ms |
| Rust `read_dir` + `lstat` por entrada | 198 ms |
| Swift `FileManager.contentsOfDirectory(atPath:)` (só nomes) | 200 ms |
| Swift `FileManager.contentsOfDirectory(at:includingPropertiesForKeys:)` + tipo | 519 ms |
| Rust `getattrlistbulk` → bytes (4,1 MB) → `[Entry]` com `String` no Swift | 102 ms |

**Percurso completo** (não faz parte do W1; registrado para o índice da parte 2):

| Árvore | Rust `read_dir` | Rust `getattrlistbulk` por descritor | Swift `enumerator` |
| --- | --- | --- | --- |
| 100 mil arquivos em 5 mil pastas | 119 ms | 269 ms | 561 ms |
| Repositório do Puga (3 mil pastas, 83 mil entradas) | 88 ms | 262 ms | 456 ms |
| `~/.rustup` (2,5 mil pastas, 72 mil entradas) | 73 ms | 247 ms | 413 ms |

**Correção:** testes em `poc/project/rust/tests/listing.rs` comparam as quatro formas (mesmos nomes, tipos e identificadores; tamanhos iguais aos do `lstat`), confirmam que links aparecem como links e não são seguidos (nem ao abrir uma pasta com `O_NOFOLLOW`, nem num ciclo), e que **uma pasta sem permissão dá erro, nunca lista vazia**. 6 de 6; clippy sem avisos.

**Nomes:** neste volume (APFS padrão), `ação` em NFC e em NFD são o mesmo arquivo, e `Caso`/`caso` também; o nome guardado é o primeiro. Em volumes que diferenciam maiúsculas isso muda. O `String` do Swift trata NFC e NFD como iguais: **as chaves do modelo precisam ser os bytes do nome**, no núcleo.

## 2. Ordem do Finder

`localizedStandardCompare` é a comparação que a documentação do Foundation indica para listas de nomes de arquivo "como no Finder". Não há equivalente no Rust sem uma dependência de colação (e mesmo assim não seria igual). A diferença é total: 99.996 de 100 mil posições mudam em relação à ordem por bytes.

| Ordenar 100 mil nomes (locale `pt_BR`) | Mediana | Resultado |
| --- | --- | --- |
| `[String].sorted { localizedStandardCompare }` | 772–915 ms | referência |
| `[NSString].sorted { localizedStandardCompare }` | 612 ms | igual |
| `CFStringCompareWithOptionsAndLocale` com as opções equivalentes | 513 ms | igual |
| **`NSArray.sortedArray(using: #selector(localizedStandardCompare:))`** | **216 ms** | igual |

Caminho completo para expandir (Rust → bytes → `NSString` → ordem do Finder), fora da thread principal: 20 entradas **0,06 ms**; 10 mil **23 ms**; 100 mil **528 ms**.

## 3. `NSOutlineView`

Janela real, estilo `.sourceList`, baseada em views (ícone do sistema + nome), dados das pastas de medição ordenados como no Finder. Duas rodadas, resultados iguais dentro de 5%.

| Operação | Tempo |
| --- | --- |
| Expandir 10 mil filhos: `expandItem` + primeiro quadro | 44–45 + 12–13 = **56–58 ms** |
| Expandir 100 mil filhos | 89–90 + 4 = **93–94 ms** |
| Recolher 10 mil / 100 mil | 16 / 52–56 ms |
| Expandir tudo numa árvore de 5 mil pastas (105 mil linhas) | 90 ms |
| Rolagem, 300 passos de 3 linhas, cada um até o quadro | p50 0,7 ms, p95 1,3 ms, máximo 27 ms (primeiro passo) |
| Saltos (`scrollRowToVisible`) e selecionar a última linha | ≤ 6 ms |
| Células criadas (reaproveitamento) | 34 no total |
| Memória (`phys_footprint`) | 48 MiB com os modelos; +25 MiB com 100 mil linhas expandidas; 105 MiB com 205 mil nós no modelo e 105 mil linhas expandidas |

**Acessibilidade** (AXUIElement no próprio processo, como a bateria do E7; o VoiceOver é atendido na mesma thread principal):

| Consulta | Tempo |
| --- | --- |
| `AXVisibleRows` (25 linhas) | 0,18–0,23 ms |
| Contagem de `AXRows` | 0,01 ms |
| `AXRows` por intervalo (30 linhas a partir da 50.000) | 0,09 ms |
| `AXSelectedRows`, nível e filhos de uma linha | ≤ 0,07 ms |
| **`AXRows` completo** (100 mil / 105 mil linhas) | **276–281 ms** |

**Não medido:** o VoiceOver real (quais consultas ele faz numa árvore grande). Se pedir `AXRows` completo, uma pasta de 100 mil linhas expandida custa ~0,28 s por consulta na thread principal.

## 4. FSEvents

Fluxo com `UseCFTypes`, `UseExtendedData`, `NoDefer`, `WatchRoot`, `WithDocID` e, quando "por item", `FileEvents`; fila própria.

**Cenários** (resultado detalhado em `p0-fsevents.txt`):
- Criar com o `FileManager` aparece como **arquivo temporário + renomeação** (o Foundation grava atomicamente): o explorador verá nomes temporários passando.
- **Marcadores acumulados:** "modificar no lugar" chegou como `Renamed,Modified`; "apagar" como `Removed,Renamed`. Confirma a [Hipótese] da consolidação (seção 5.2): marcadores não são fatos.
- Renomear, mover para subpasta, trocar só maiúsculas e pasta com conteúdo: **dois eventos na mesma entrega, com o mesmo `fileID`**. Apagar pasta com conteúdo: um evento por item, de dentro para fora.
- **Salvamento atômico** (como o Puga e como `Data.write(.atomic)`): o arquivo final passa a ter o identificador do temporário.
- `docID`: ausente em todos os eventos e em `documentIdentifierKey`.
- Link simbólico para fora: `Created,Link`; o destino não é observado.
- **Raiz:** renomear → `RootChanged` (número 0) e `Renamed,Dir`; apagar depois de movida → nada; recriar no caminho → `RootChanged`.

**Enxurrada:** criar e apagar 50 mil arquivos (~5 s de operações):

| Granularidade | Latência | Eventos | Entregas | Perdas (`UserDropped`) |
| --- | --- | --- | --- | --- |
| Por item | 0,05 s | 98.584 / 100.002 | 3.356 / 3.396 | 58 / 0 (duas rodadas) |
| Por item | 0,3 s | 100.003 | 3.398 | 0 |
| Por item | 1 s | 90.084 | 3.125 | 84 |
| Por pasta | 0,05 s | 85.491 | 2.937 | 115 |
| Por pasta | 0,3 s | 87.850 | 3.059 | 96 |
| Por pasta | 1 s | 90.286 | 3.122 | 81 |
| Por item, consumidor parado 5 s | 0,05 s | 626 | 23 | 1 (perdeu quase tudo) |

Tempo até ficar quieto depois da última operação: ~1,1–1,4 s.

**Latência** (20 criações espaçadas): latência 0 → p50 12,3 ms (máx. 13,4); 0,05 s → 12,8 ms (13,6); 0,3 s → 142 ms (151).

**Raízes amplas ociosas** (30 s, com esta sessão de trabalho ativa; só contagens agregadas pelo primeiro componente do caminho, nenhum nome registrado):

| Raiz | Por pasta | Por item |
| --- | --- | --- |
| Pasta do usuário | 87 eventos (86 em `Library`) | 65 (todos em `Library`) |
| `/` | 286 (241 em `Users`, 42 em `private`) | 48 |

## 5. Riscos e gargalos encontrados

1. **Perdas no FSEvents em enxurradas, mesmo com consumidor rápido** e em qualquer granularidade. Compilar (`target/`), `git checkout` e `npm install` produzem isso. A releitura de "tudo o que é conhecido" precisa ser barata: no W1 só as pastas expandidas são conhecidas (20 entradas: 0,04 ms cada).
2. **Volume de eventos de pastas pesadas** (~20 mil por segundo): o tratamento na fila do FSEvents tem de ser trivial (marcar a pasta suja). Sem as regras de exclusão (parte 2), `target/` e `node_modules/` geram esse volume. O FSEvents aceita até 8 pastas excluídas; fica para a parte 2.
3. **Marcadores acumulados e `docID` ausente:** nada pode ser concluído só pelo evento.
4. **Ordem do Finder custa caro em pastas enormes** (216 ms a 915 ms por 100 mil, conforme a API). Precisa do caminho `NSArray` e de fila de fundo.
5. **`AXRows` completo em 100 mil linhas: ~0,28 s** na thread principal. Depende do comportamento do VoiceOver; conferir na P3.
6. **`expandItem` de 100 mil filhos: ~90 ms na thread principal.** Aceitável; nenhuma mitigação proposta agora.
7. **Raiz apagada depois de movida não gera evento.** A identidade da raiz precisa de conferência própria (ADR 0005, seção 3.2, já prevê checagem periódica).
8. **Nomes:** igualdade do `String` do Swift junta NFC e NFD; chaves em bytes no núcleo.

## 6. O que não foi medido

- Cache frio (exige `sudo purge`).
- Volumes exFAT, SMB, NFS e imagens de disco; volume que não responde.
- macOS 15.
- VoiceOver real na árvore.
- Pedidos de acesso do macOS (Mesa, Documentos, Transferências, volumes removíveis e de rede) para o Puga.app assinado ad hoc.
- Abas nativas com barra lateral (`tabbingIdentifier`, "Mesclar todas as janelas").
- Digitação p99 durante enxurrada com o app integrado (P4/P5).

Esses itens entram nas etapas P3–P5 como pontos de parada, conforme a ADR 0006, seção 10.

## 7. Complemento: T3-K, kqueue por pasta expandida (2026-11-25)

Pedido pelo fundador antes de decidir a T3. **Resultado:** a T3 foi decidida com kqueue nas pastas amplas e FSEvents nos projetos comuns, com teto lógico de até 1.024 descritores e orçamento efetivo a definir pelas medições da P1 ([ADR 0006, seção 6.2](../decisions/0006-project-explorer.md)). Código em `poc/project/swift/kqueue.swift`:
- um `kqueue` com um descritor `O_EVTONLY | O_CLOEXEC` por pasta observada;
- `EVFILT_VNODE` com `EV_CLEAR` e `NOTE_WRITE | DELETE | RENAME | REVOKE | ATTRIB | LINK | EXTEND`;
- uma thread esperando.

Resultados brutos: `bloco-8-p0-raw/p0-kqueue*.txt`, `p0-fsevents-exfat.txt`, `p0-volume-eject.txt`.

### 7.1. Detecção (pastas `root` e `root/sub` observadas; `root/fechada` não)

| Cenário | kqueue | FSEvents (seção 4) |
| --- | --- | --- |
| Criar, salvar atomicamente, renomear, mover, trocar maiúsculas, nome NFD, apagar, criar pasta, link | Aviso `WRITE` na(s) pasta(s) observada(s) envolvida(s), sem nome do item | Caminho de cada item, marcadores acumulados |
| Modificar o conteúdo de um arquivo no lugar | **Nenhum aviso** (a pasta não muda) | `Modified` |
| `chmod` de arquivo | **Nenhum aviso** | `InodeMeta` |
| `chmod` de pasta observada | `ATTRIB` na própria pasta | `InodeMeta` |
| Mudança dentro de pasta não observada | **Nenhum aviso** (é o objetivo) | Caminho completo recebido e descartado |
| Renomear ou apagar pasta observada | `RENAME` ou `DELETE` nela + `WRITE` na pai | Caminhos |
| Renomear a raiz | `RENAME` (o descritor acompanha a pasta) | `RootChanged` |
| **Apagar a raiz depois de movida** | **`DELETE`** | **Nenhum evento** |
| Recriar pasta no caminho original da raiz | Nenhum aviso (a pasta nova não é observada) | `RootChanged` |
| Volume ejetado | `REVOKE`; **`O_EVTONLY` não impede ejetar** (com `O_RDONLY` aberto, a ejeção falha: "Recurso ocupado") | Não medido |
| exFAT (imagem de 64 MB) | Mesmos avisos, às vezes duplicados | Funciona; identificadores sintéticos e instáveis (por exemplo `18446744073709551575`) e eventos extras de metadados |

O que o kqueue não vê nada muda no que o explorador da parte 1 mostra: nomes e tipos, sem tamanho, data ou permissão de arquivos.

### 7.2. Enxurrada, perdas e latência

| Medição | kqueue | FSEvents |
| --- | --- | --- |
| 50 mil arquivos criados e apagados **na pasta observada**, leitura contínua | 84.092 avisos em 84.092 despertares | 85–100 mil eventos em ~3.000–3.400 entregas |
| Mesma enxurrada, **leitura a cada 50 ms** | **70 despertares** | — |
| Enxurrada **numa subpasta não observada** | **0 avisos** | ~100 mil caminhos recebidos e descartados |
| Consumidor parado 5 s durante 50 mil criações | 1 aviso `WRITE` acumulado: **nada perdido** (os marcadores se acumulam no registro do kernel até a leitura; `kqueue(2)`, `EV_CLEAR`) | Perdeu quase tudo (626 eventos, 1 `UserDropped`) |
| Perdas observadas | **Nenhuma** (por construção, há um registro por descritor, sem fila que transborde) | 0 a 115 `UserDropped` por enxurrada |
| Latência (20 criações espaçadas) | p50 **0,33 ms**, máx. 0,79 ms | p50 12–13 ms |

O aviso não diz o que mudou. Nos dois mecanismos, quem decide é a releitura (T4).

### 7.3. Recursos

| Medição | Resultado |
| --- | --- |
| Limite de descritores de um app aberto pelo Finder | **Não medido no app.** A configuração de `launchctl limit maxfiles` indica limite flexível de 256. A medição rodou pelo terminal, que herda limite flexível de 1.048.576; com 256 simulado por `setrlimit`, 252 pastas observadas e depois `EMFILE`. O limite efetivo do Puga.app aberto pelo Finder fica para medir na P1 ([ADR 0006, seção 6.2](../decisions/0006-project-explorer.md)) |
| Máximo por processo / do sistema inteiro | 10.240 / **30.720**, a tabela do sistema compartilhada por todos os apps |
| Registrar 100 / 1.000 / 5.000 pastas (limite elevado) | 1,2 / 16 / 81 ms (12–16 µs cada) |
| Memória do processo | +0,05 / +0,08 / +0,27 MiB (a memória do kernel não aparece aqui) |
| Fechar todas | ≤ 3,2 ms |
| FSEvents | Nenhum descritor por pasta; um fluxo por projeto |

5 mil pastas observadas ocupariam **16% da tabela de arquivos do sistema**.

### 7.4. Raízes amplas ociosas (30 s, mesma sessão de trabalho)

| Raiz expandida no primeiro nível | kqueue | FSEvents (seção 4) |
| --- | --- | --- |
| Pasta do usuário | **0 avisos, nenhum caminho** | 65–87 caminhos |
| `/` | **0 avisos** | 48–286 caminhos |

### 7.5. Riscos encontrados

1. **Orçamento de descritores:** se o limite efetivo do app aberto pelo Finder for 256, como indica o `launchctl`, ele não comporta o teto de 1.024; o limite efetivo ainda precisa ser medido (ADR 0006, seção 6.2). A tabela do sistema é compartilhada, então "expandir tudo" num projeto comum (milhares de pastas) não pode ter um descritor por pasta sem um teto.
2. **Pasta movida para fora da raiz** continua observada pelo descritor: o `RENAME` tem de fechar o descritor depois da releitura da pai.
3. **Pasta recriada no caminho da raiz** não gera aviso: a conferência periódica da T6 cobre.
4. **Pastas recolhidas não são observadas:** ao expandir de novo, é preciso reler.
5. **Compartilhamentos de rede:** não medido (o kqueue, como o FSEvents, provavelmente só vê mudanças feitas pela própria máquina).
