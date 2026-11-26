# Bloco 8, P3 (primeira parte): camada Swift fina do projeto

- **Data:** 2026-11-26
- **Máquina:** Mac mini (Macmini9,1), macOS 26.7.3 (25G342).
- **Base:** [ADR 0006](../decisions/0006-project-explorer.md) e [ADR 0002](../decisions/0002-rust-swift-boundary.md); fronteira em [`bloco-8-p2-fronteira.md`](bloco-8-p2-fronteira.md).
- **Código:** `app/Sources/ProjectSession.swift`, compilado no app, mas **ainda sem nenhuma interface** (o explorador visual é etapa seguinte); `app/tests/project/main.swift` e `app/tests/run-project-tests.sh`. No núcleo, uma correção (seção 3).

## 1. O que a camada faz

- **É o único arquivo do app que usa os tipos gerados do projeto** (ADR 0002). O resto do app passa a usar:
  - `ProjectSession`, `ProjectEntry` (nome em `Data`; `displayName` só para exibir), `ProjectFolderID`;
  - `ProjectFolderState`, `ProjectChangeSet`, `ProjectRootState`;
  - os erros `ProjectSessionError` e `ProjectOpenError`;
  - `ProjectDescriptorBudget`.
- **Nenhuma regra do núcleo é refeita em Swift.** Reconciliação, geração, orçamento, identidade da raiz e descarte de resultados obsoletos continuam no Rust. A camada agenda o trabalho, converte tipos e entrega à thread principal.
- **Fora da thread principal:**
  - abrir e conferir a raiz (fila de trabalho serial): um volume que não responde pode prender essas chamadas;
  - listar (fila de listagens, com **limite de concorrência dado por quem cria a sessão**, sem valor fixado);
  - aplicar os resultados (fila de trabalho).
- **Na thread principal:** a interface recebe os lotes de mudanças já convertidos (`onChange`), a abertura (`onOpened`) e as conferências da raiz (`onRootState`). As consultas (`entries`, `state`, `child`) são feitas diretamente.
- **Resultados que chegam juntos viram um lote só.** É o que permite reconhecer movimentações entre pastas (T4). Uma listagem presa não segura as outras.
- **Encerrar:** depois de `close()`, nada mais chega à interface. As listagens que ainda não começaram são canceladas, as em andamento terminam e o núcleo as descarta, e o orçamento volta inteiro.
- **Sem callback do Rust para o Swift.** Quem conduz as listagens é a camada, e a entrega passa pela fila principal, como a ADR 0002 manda para eventos. Não houve necessidade demonstrada de `callback_interface`.
- **Sem números de produto.** A reserva do orçamento e o limite de listagens simultâneas são parâmetros de quem cria (C3).

## 2. Testes (`app/tests/run-project-tests.sh`, laço principal real, sem janela)

**42 verificações, 0 falhas, em 5 execuções seguidas.** Elas cobrem:

| Assunto | O que é conferido |
| --- | --- |
| Abertura | criar a sessão não bloqueia (menos de 5 ms); abertura e primeira listagem chegam à thread principal; aberturas que falham (link, inexistente) também chegam, com erro tipado |
| Bytes (RB4) | entradas iguais aos bytes do `readdir` (NFC, NFD, emoji); nome exibido derivado dos bytes |
| Erros | `notOpen` antes de abrir, `notExpandable`, `unknownFolder`, `closed` depois de encerrar |
| Eventos | lote de caminhos: os de dentro marcam, o de fora é descartado; pasta renomeada mantém o nó e é relida pelo caminho novo |
| Concorrência | 24 pastas com limite de 2 listagens simultâneas: pico de 2 em execução; tudo entregue na thread principal |
| Thread principal (RB3) | durante a listagem e a aplicação de 50 mil entradas, **maior pausa de 1,2–1,3 ms**. Entregar as 50 mil entradas à interface, na thread principal: 4,7–8,0 ms |
| Encerramento | pasta ampla (raiz de volume, imagem de disco): encerrar com 12 listagens em andamento ou na fila não entrega mais nada; orçamento volta a 0; recolher durante a listagem devolve o observador |
| Orçamento | capacidade 8: raiz + 7 observadas e as demais "não observadas" |
| Raiz | movida: acompanhada pela identidade; perda: tudo relido; substituída: nunca aceita, e a releitura dá "não encontrada", sem listar a pasta nova |

**Regressões:**

| Bateria | Resultado |
| --- | --- |
| `cargo test --workspace` | 20 baterias ok |
| Clippy | sem avisos |
| Fronteira do projeto (P2) | 30 ok |
| Fronteira anterior (B5.13) | 116 ok |
| `scripts/build-app.sh` | ok |
| Executável final | 0 símbolos de rede, 0 de `select`/`poll` |

## 3. Problemas encontrados e corrigidos

1. **Núcleo: uma pasta ficava presa num erro que não era dela.** O caso: o "não encontrada" de uma subpasta, listada pelo caminho antigo, chega num lote **anterior** ao lote em que a pasta pai é vista renomeada. A correção da P1 só cobria o mesmo lote. Agora, quando o caminho de uma pasta muda, as pastas da subárvore em erro também são relidas.
   - **Teste novo:** `erro_pelo_caminho_antigo_em_lote_anterior_e_relido_depois_da_renomeacao`. Ele **falha sem a correção** (conferido).
   - O teste da camada achou o defeito com listagens reais em paralelo.
2. **Instrumentação:** o pico de listagens contava as que esperavam na fila. Agora conta só as em execução e mostra a fila à parte.
3. **Teste dependente de tempo:** a verificação de listagens em andamento no encerramento agora espera haver trabalho pendente antes de encerrar.

**Observação para a interface:** o `FileManager` grava nomes passados como `String` em NFD (pela `fileSystemRepresentation`). Qualquer código que monte caminhos a partir de nomes de entradas precisa usar os bytes (`Data`), nunca `String`. É o que esta camada faz.

## 4. Limitações que permanecem

- **Explorador visual:** a janela de projeto, a barra lateral, a ordem do Finder (T2), o ritmo das atualizações (T7), o limiar do "verificando", a acessibilidade e a abertura de pastas ficam para as próximas partes desta etapa.
- **Adaptadores e agendamento (P4):** os adaptadores FSEvents e kqueue e o agendamento periódico da conferência da raiz. A camada já recebe os avisos (`markDirty`, `markDirty(paths:)`, `mustScanSubdirs`, `signalLoss`) e expõe `checkRoot()`.
- **Consultas na thread principal:** `entries` e `state` usam a trava do modelo. Se uma aplicação grande estiver em andamento, a thread principal espera por ela. Na medição, com 50 mil entradas, a maior pausa foi de 1,3 ms. Com 100 mil entradas ou mais, isso precisa ser medido na interface (RB3, P4).
- **Listagens presas:** uma chamada presa ocupa uma vaga da fila de listagens até o sistema responder. Com um limite pequeno, as outras pastas esperam. É a mesma investigação separada de antes (seção 7, item 6).
- **Teste intermitente anterior a esta etapa:** `deteccao_so_olha_o_comeco` (bloco 4) continua dependente de tempo; não apareceu nas execuções desta etapa.
- **Uma máquina**, macOS 26.7.3. SMB sem garantia; reserva e limites de concorrência provisórios.
