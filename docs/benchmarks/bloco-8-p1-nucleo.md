# Bloco 8, P1, terceira entrega: o projeto no núcleo

- **Data:** 2026-11-26
- **Máquina:** Mac mini (Macmini9,1), macOS 26.7.3 (25G342).
- **Base:** [ADR 0006](../decisions/0006-project-explorer.md) (seção 10, etapa P1), A2 e C3 aprovados em 2026-11-26, evidências em [`bloco-8-p1-medicoes.md`](bloco-8-p1-medicoes.md) e [`bloco-8-p1-a2-c3.md`](bloco-8-p1-a2-c3.md).
- **Código:** `core/src/project/` (código de produção do núcleo, **ainda sem fronteira nem app**) e os testes `core/tests/project.rs` e `core/tests/project_names.rs`.
- **Situação:** para revisão. Sem commit.

## 1. Escopo desta etapa

| Item do ADR | Onde | Situação |
| --- | --- | --- |
| T1, listagem: `openat` relativo à pai, `O_NOFOLLOW`, nomes em bytes, tipo e identificador; erro nunca vira lista vazia | `listing.rs`, `os.rs` | feito |
| D2 e T4, modelo e reconciliação: criação, remoção, renomeação, movimentação entre pastas conhecidas (o nó e a expansão acompanham), substituição | `mod.rs` | feito |
| §5.2, filtragem em bytes: a pasta que contém o item, depois o próprio caminho; o desconhecido é descartado | `mod.rs` | feito |
| T5, geração e encerramento: resultados de projeto encerrado, de pasta fora do modelo ou mais antigos que o aplicado são descartados | `mod.rs` | feito |
| RB1 e RB5, perda e `MustScanSubDirs`: releitura do que é conhecido; árvore "verificando" até terminar | `mod.rs` | feito |
| D7, C5.1, C5.2, pastas amplas: classificação única; recolher descarta a pasta e os descendentes; expandir de novo exige nova leitura | `broad.rs`, `mod.rs` | feito |
| §6.2, orçamento: `max(0, min(1.024, limite efetivo − reserva))`, "não observada" além dele, "Atualizar" e liberação | `budget.rs`, `mod.rs` | feito, com a **reserva como parâmetro** (os valores continuam provisórios) |
| T6 com A2, raiz com identidade: candidato pelo `F_GETPATH`, conferência pelo descritor `O_EVTONLY` aberto, readoção | `root.rs` | feito |
| Fronteira, app e adaptadores FSEvents e kqueue | P2, P3 e P4 | fora desta etapa (os avisos chegam ao modelo pelas funções de marcação) |

Também ficaram de fora o ritmo das releituras (250 ms, T4) e o limiar do "verificando" (300 ms), que dependem do executor e da interface. A investigação das listagens presas continua separada (seção 7, item 6).

O `unsafe` do módulo fica todo em `core/src/project/os.rs`.

## 2. Testes

| Bateria | Testes | Resultado |
| --- | --- | --- |
| `core/tests/project.rs` | 16 | ok nas 3 execuções |
| `core/tests/project_names.rs` | 3 | ok nas 3 execuções |
| `core/tests/project_volumes.rs` | 1 (6 volumes) | ok nas 3 execuções |
| Workspace inteiro (`cargo test --workspace`) | todos | ok, sem regressão |
| `cargo clippy --workspace --all-targets` | — | sem avisos |
| Símbolos de rede | — | nenhum **no executável final do Puga** (que inclui o núcleo e a fronteira), conferido na P2. **Correção:** o `nm` do Xcode não lê o `liborka_ffi.a`, compilado com LTO em bitcode, então a conferência na biblioteca, registrada antes, não valia |

**Diferencial do RB1** (`diferencial_eventos_perdidos_duplicados_fora_de_ordem`):
- cada passo faz mudanças reais no disco: criar, apagar, renomear, mover entre pastas conhecidas, substituir no mesmo nome (salvamento atômico e pasta recriada) e expandir subpastas;
- os avisos são entregues com 25% de perdas (sempre com o marcador de perda, como o FSEvents garante), 20% de duplicados e em ordem embaralhada;
- a cada passo, **cada pasta do modelo precisa ser igual à listagem completa do disco** (nome em bytes, tipo e identificador).

Execuções:
- 24 sementes × 60 passos (padrão), ok nas 3 execuções;
- 300 sementes × 60 passos: ok, com 14.085 eventos entregues e 3.657 perdas sinalizadas.

**O teste pega defeitos de verdade.** Removi de propósito, uma de cada vez:
- a marcação da pasta que contém o item;
- a releitura depois de uma perda.

Nos dois casos o diferencial falhou. O código foi restaurado depois.

## 3. Achado técnico: o teste do RB4 previsto no ADR não é possível em disco local

O ADR previa testar nomes NFC e NFD **coexistindo** numa imagem APFS que diferencia maiúsculas. Nenhum sistema de arquivos local do macOS permite isso:

| Sistema de arquivos (imagem `hdiutil`) | NFD de um nome que já existe em NFC | Forma gravada | `Foo` e `foo` | Bytes fora de UTF-8 |
| --- | --- | --- | --- | --- |
| APFS que diferencia maiúsculas | recusado ("File exists") | a da criação | coexistem | recusados |
| APFS | recusado | a da criação | colidem | recusados |
| HFS+ que diferencia maiúsculas | recusado | NFD | coexistem | aceitos, trocados por `%FF` |
| HFS+ | recusado | NFD | colidem | aceitos, trocados por `%FF` |
| exFAT | recusado | NFD | colidem | recusados |
| FAT32 | recusado | NFD | colidem | aceitos |

A coexistência real só pode vir de volumes de rede (SMB/NFS de outros sistemas), que não foram medidos. O teste foi feito em três partes:
1. **Disco real APFS que diferencia maiúsculas:** "Foo" e "foo" coexistem como pastas diferentes no modelo; NFC e NFD de nomes diferentes voltam com os bytes originais; o nome equivalente na outra forma não acha a pasta.
2. **Disco real HFS+:** o modelo usa os bytes que o `readdir` devolve (NFD, ou `%FF` no lugar de bytes fora de UTF-8). Cada nome devolvido serve como componente de caminho.
3. **Modelo com NFC e NFD coexistindo**, com entradas como as que um volume de rede entregaria: chaves, expansão e filtragem continuam separadas.

**Ajustado no ADR (RB4, 2026-11-26), sem enfraquecer a regra de nomes em bytes:** coexistência de NFC e NFD verificada no modelo; os bytes efetivamente devolvidos pelo sistema de arquivos, verificados em disco real; coexistência em volume real como pendência para sistema de arquivos de rede; SMB sem garantia de suporte.

## 4. Problemas encontrados na revisão final e corrigidos

1. **Pasta apagada depois de aberta é lida como vazia, sem erro.** Isso acontece em APFS, HFS+ e FAT32 (0 entradas); no exFAT, a leitura devolve só `.` e `..`. Uma listagem que coincidisse com uma exclusão viraria uma "pasta vazia" válida, o que viola o RB6.
   - **Correção:** depois da leitura, `listing::read_verified` reabre o caminho atual do descritor e exige a mesma identidade (identificador e data de criação). Se não for a mesma, o resultado é "não encontrada".
   - **Teste:** `core/tests/project_volumes.rs`, nos casos de pasta apagada e de outra pasta no mesmo caminho, em seis volumes: APFS interno, imagem APFS, imagem APFS que diferencia maiúsculas, HFS+, exFAT e FAT32.
2. **Uma listagem atrasada pelo caminho antigo derrubava a pasta renomeada.** Se uma pasta conhecida era renomeada ou movida enquanto uma listagem dela estava em andamento, o "não encontrada" que voltava apagava as subpastas expandidas.
   - **Correção:** os resultados de um lote são aplicados das pastas mais rasas para as mais fundas. A renomeação e a movimentação invalidam as listagens em andamento da pasta e das subpastas, que são relidas pelo caminho novo. Um resultado só vale se for mais novo que o último aplicado.
   - **Teste:** `listagem_atrasada_pelo_caminho_antigo_nao_derruba_a_pasta_renomeada`. Ele **falha sem a correção** (conferido).

## 5. Decisões de implementação (dentro do que já foi aprovado)

- **Raiz ampla de volume:** é reconhecida quando a pasta é o próprio ponto de montagem. Comparar o dispositivo com o da pasta pai marcaria `/Users` (outro volume, por causa dos firmlinks), o que criaria uma restrição não aprovada.
- **Pastas contêineres:** só `~/Developer`, pela mesma regra de não criar restrições além das aprovadas.
- **Listagem:** segura no máximo dois descritores (a pasta atual e a próxima) e fecha a pai assim que abre a filha. O custo medido na P1 (2 por listagem) é o teto.
- **Movimentação entre pastas conhecidas:** só é reconhecida quando as duas pastas são relidas no mesmo lote, o que acontece com os avisos de uma mesma entrega. Fora disso, aparece como remoção e criação, como a T4 já previa.

## 6. Pendências que continuam

- SMB e volumes de rede: sem medição.
- Reserva de 265 e limite de 2.048: provisórios.
- Investigação das listagens presas e da recuperação: separadas.
- **Próximas etapas:** fronteira (P2), app (P3) e observação com estados visíveis (P4).
