# Bloco 8, P8: vagas reais para chamadas que podem ficar presas

- **Data:** 2026-11-27
- **Máquina:** Mac mini (Macmini9,1), macOS 26.7.3 (25G342).
- **Base:**
  - [ADR 0006](../decisions/0006-project-explorer.md), seção 7, item 6, com a atualização de 2026-11-27 (A–E);
  - investigação em [`bloco-8-p7-listagens-presas.md`](bloco-8-p7-listagens-presas.md);
  - limites e contabilidade aprovados pelo fundador em 2026-11-27.
- **Código:**
  - `core/src/project/mod.rs`: regra A, `stale_seq`, pastas órfãs, devolução sem resultado;
  - `core/src/project/listing.rs`: volume que morre no meio da listagem;
  - `ffi/src/project.rs`: o resultado "volume indisponível" sem tocar no volume, e a devolução do pedido sem resultado aplicável;
  - `app/Sources/ProjectBlocking.swift`: o registro de vagas (novo);
  - `app/Sources/ProjectSession.swift`: o motor passa a usar o registro, e a batida ganha fila própria;
  - `app/Sources/ProjectTree.swift` e `ProjectSidebar.swift`: estados e "Atualizar".
- **Testes:**
  - `app/tests/project-stuck/` e `app/tests/run-project-stuck-tests.sh` (novos);
  - `core/tests/project.rs`, ampliado.

## 1. O que foi implementado

| Decisão | Como |
| --- | --- |
| **A.** Uma listagem pendente por pasta | **No núcleo:** pasta com pedido pendente não gera outro; avisos, "Atualizar" e perda só a deixam marcada, e ela é relida quando a pendente volta. **Na interface:** "Atualizar" desabilitado enquanto a listagem da pasta está pendente |
| **B.** Isolamento | Listagem, abertura do descritor kqueue de uma pasta, criação do fluxo FSEvents e a conferência da raiz (inclusive a da abertura) rodam em **threads de vaga**, nunca na fila de trabalho. A batida da conferência tem uma fila só de agendamento |
| **C.** Vagas reais | Registro global (`ProjectBlockingRegistry`). Vaga e descritores temporários são reservados antes de começar e só voltam quando a chamada termina. Limites provisórios: **8 por montagem, 32 no total, folga de 8, 8 conferências; descritores 96 + 16**. A primeira vaga de uma montagem é sempre concedida enquanto o total estiver abaixo de 32; as seguintes, só se restarem 8 livres. Na liberação, montagens sem vaga em uso vêm primeiro. Pedir vaga nunca espera |
| **Contabilidade** | Reserva por operação: listagem 3, kqueue 1, FSEvents componentes do caminho + 4, conferência 2. Depois do sucesso, o fluxo FSEvents passa os descritores dele para uma conta permanente, solta ao parar o fluxo; o observador kqueue fica no orçamento do kqueue (§6.2) |
| **Montagens** | Chave pela tabela de montagens (`getfsstat` com `MNT_NOWAIT`, sem tocar no volume): `f_fsid` + ponto de montagem. A entrada é **lacrada** pelo `REVOKE` da raiz, por "volume indisponível", pela notificação de desmontagem ou pela montagem sumir da tabela. Lacrada, continua contando até as chamadas dela terminarem; uma montagem nova recebe entrada nova |
| **D.** C4 independente | O tempo limite conta do **início da execução** da conferência. Esperando vaga, ela mostra "Aguardando para verificar este volume" e não é C4 |
| **Interface** | "Aguardando outras leituras deste volume" (pasta sem vaga); "Demorando…" sem "Atualizar"; aviso neutro no cabeçalho "Algumas pastas deste volume estão demorando para responder."; "Aguardando para verificar este volume" |
| **E.** Limitação do macOS | Registrada na ADR 0006 |

## 2. Problemas encontrados na implementação e corrigidos

1. **Movimentações entre pastas e a regra A.** A T4 só reconhecia uma movimentação quando origem e destino voltavam no mesmo lote. Com a regra A, a releitura de uma pasta pendente espera, e as duas podem voltar em lotes diferentes. A P4 acusou isso em 2 de 5 execuções: a pasta movida perdia o nó e a expansão.
   - **Primeira tentativa** (guardar o resultado da origem e segurar a rodada no motor): dependia de ordem de chegada e piorou a P4.
   - **Correção final, sem depender de tempo:** a pasta conhecida que some sem destino fica **órfã**, com o mesmo nó e a expansão. Ela procura o destino nas pastas já listadas e nos lotes seguintes, e só sai do modelo quando não há nada pendente.
   - Testes novos no núcleo: destino antes da origem, origem antes do destino, e pasta apagada de verdade. Depois da correção, a P4 passou em 6 de 6.
2. **Pedido pelo caminho antigo** (pasta renomeada com listagem em andamento): continua pendente até voltar (`stale_seq`). O resultado é descartado, sem um segundo pedido simultâneo.
3. **Pedido "não aplicável"** (raiz ainda não conferida): a fronteira descartava o resultado sem avisar o núcleo, e com a regra A a pasta ficaria pendente para sempre. Agora o núcleo registra a devolução, e a pasta continua marcada. Achado pela bateria Rust da fronteira.
4. **Volume que morre no meio da listagem:** devolvia "Pasta não encontrada" ou "Não é uma pasta" (o caminho passa a cair no ponto de montagem vazio). Agora, com o volume do descritor de partida fora, o erro é **"Volume indisponível"**. Isso também corrige o defeito de "pastas sem listagem e sem erro" da P7.
5. **Limitação E vista ao vivo:** numa execução interrompida da bateria, o processo de teste ficou quase 10 minutos em estado de saída, com um volume suspenso. O roteiro da bateria agora tem um vigia que retoma os volumes nesse caso.

## 3. Bateria do volume parado (`app/tests/run-project-stuck-tests.sh`)

**52 verificações, 0 falhas, nas 3 execuções seguidas da versão final**, com volumes realmente parados (`diskimages-helper` suspenso) e os limites provisórios do app.

Duas correções do próprio teste antes disso:
- **G5:** a batida de cada sessão tem o próprio ritmo, então o projeto que fica sem vaga é identificado pelo estado, não pela ordem de criação.
- **G8:** com 12 processos de imagem disputando a máquina, o tempo de relógio sob a trava chegou uma vez a 1,035 ms, porque inclui a thread suspensa pelo sistema enquanto a segura. O critério passou a medir o **trabalho** sob a trava (tempo de CPU da thread), e o tempo de relógio continua informado.

| # | Resultado |
| --- | --- |
| G1 | 1 volume parado, 40 pastas: **8 vagas em uso**, 31 aguardando; 8 threads de operação; **16 descritores a mais** (limite 26) |
| T5 | "Aguardando outras leituras deste volume" na pasta sem vaga; depois de 5 s, aviso neutro no cabeçalho; **nunca C4** (a raiz responde pelo cache) |
| T2 | "Demorando…" e "Atualizar" desabilitado; 20× "Atualizar" e avisos em pastas pendentes: pedidos, threads e descritores inalterados |
| T1 | Fechar e reabrir 3× com o volume parado: a raiz do projeto reaberto espera vaga, sem thread nova; threads e descritores **constantes** (8 → 8; +7 → +7) |
| T6 | Volume de volta: 40 pastas completas em 7–8 ms; vagas e threads a zero; descritores de volta à base |
| G2 | Distribuição **8/8/8/1**; o volume saudável lista 10 pastas em **6–7 ms**; uso global no pico: **26** |
| G3 | 12 volumes parados: uso total ≤ 32 (29–32); nenhuma montagem passa de 8; nenhuma fica sem vaga com o teto livre; **maior pausa da thread principal 9–19 ms** |
| G4 | Com as vagas de operação presas, as conferências continuam nos 12 projetos |
| G6 | Threads ≤ 32 de operação e 0 de conferência; **descritores 64–68 a mais (limite 112)**; constantes com "Atualizar" e 3 reaberturas |
| G5, T4 | Vagas de conferência esgotadas (8). As 8 conferências em execução viram C4 em 1,1 s (tempo limite de 1 s + batida). A que espera vaga mostra "Aguardando para verificar este volume" e, depois de 3 × o tempo limite, **não é C4**. Ao ganhar vaga, vira C4 1,0–1,1 s depois de começar |
| T3 | Pasta ampla com a abertura kqueue presa: recolher em 0,0 ms; a fila de trabalho entrega a releitura de outra pasta; as conferências continuam |
| T7 | Volume morto com 19 e 20 pastas pendentes (projeto comum e pasta ampla): **todas terminam em "Volume indisponível"**; nenhuma leitura parcial aceita |
| G7 | A entrada da montagem antiga é lacrada; a montagem nova (APFS e exFAT) recebe entrada nova, sem herdar contagem, e lista normalmente |
| G8 | Trabalho sob a trava do registro: no máximo **0,02–0,04 ms de CPU** (< 1 ms); tempo de relógio 0,02–0,07 ms nas 3 execuções finais |

## 4. Regressões

| Bateria | Resultado |
| --- | --- |
| `cargo test --workspace` | 20 baterias ok; núcleo do projeto com 22 testes |
| Diferencial do RB1 com 300 sementes | ok |
| Clippy | sem avisos |
| Fronteira do projeto (P2) | 30 ok |
| Fronteira anterior (B5.13) | 116 ok |
| Camada (P3) | 42 ok |
| Observação (P4) | 64 ok, em 6 execuções |
| Explorador | 126 ok |
| RB3 (enxurrada de 50 mil) | p99 desde o horário previsto: 3,3 ms com enxurrada × 6,0 ms sem projeto; maior pausa 63,9 ms |
| Documentos, recuperação, busca, conveniências, acessibilidade, linhas, visor, sintaxe, símbolos | 40, 51, 38, 67, 45, 28, 42, 37 e 21 ok |
| Edição | 129 ok e as mesmas 3 falhas de pixels anteriores à P5 |
| Executável final | 0 símbolos de rede |

**Desempenho do explorador, sem piora:**
- 10 mil entradas, primeira expansão: 82 ms;
- 100 mil: maior pausa 80,5 ms;
- 100 mil + 1: pausa de 5,5 ms.

## 5. Limitações que permanecem

- **Valores provisórios:** todos os números (8, 32, folga 8, 8 conferências, 96, 16) estão em `ProjectExplorerProvisional`, sem decisão de produto.
- **Limitação E:** com uma chamada presa no kernel, o processo não sai e o volume não ejeta até o sistema responder.
- **Uma conferência por montagem:** projetos diferentes no mesmo volume dividem essa vaga. Se a conferência de um estiver presa, a do outro mostra "Aguardando para verificar este volume".
- **Classificação de mudanças simultâneas a uma leitura:** com uma listagem pendente por pasta, a listagem em andamento durante uma mudança é aplicada (antes, podia ser trocada por uma mais nova). O modelo termina igual ao disco. As movimentações são reconhecidas pelas órfãs; uma renomeação vista pela metade pode aparecer como remoção e criação.
- **Volumes de rede (NFS, SMB):** não medidos; só a imagem de disco foi usada.
- **Cobertura:** uma máquina só, macOS 26.7.3.
