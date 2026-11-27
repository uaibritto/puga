# Bloco 8, P6: revelar o arquivo atual e digitação durante enxurrada (RB3)

- **Data:** 2026-11-27
- **Máquina:** Mac mini (Macmini9,1), macOS 26.7.3 (25G342).
- **Base:** [ADR 0006](../decisions/0006-project-explorer.md), seção 2 (item 8), seção 3 (RB3) e T7; explorador em [`bloco-8-p5-explorador.md`](bloco-8-p5-explorador.md).
- **Código:**
  - `app/Sources/ProjectSidebar.swift`: a revelação;
  - `app/Sources/DocumentWindowController.swift` e `AppDelegate.swift`: o comando e o menu;
  - `app/Sources/ProjectTree.swift`: as correções de desempenho;
  - `app/Sources/ProjectSession.swift`: consultas de estado fora da thread principal.
- **Testes:**
  - `app/tests/explorer/main.swift`, ampliado;
  - `app/tests/project-storm/main.swift` e `app/tests/run-project-storm-tests.sh`, novos.

## 1. O que faltava da ADR e o que bloqueia

| Item da ADR | Situação |
| --- | --- |
| Seção 2, item 8: revelar o arquivo atual na árvore | **Feito nesta etapa** |
| RB3: digitação p99 equivalente durante enxurrada de 50 mil arquivos | **Medido nesta etapa.** Achou um problema, corrigido (seção 3) |
| Seção 7, item 6, ponto 2: "Tentar de novo" na listagem demorada | **Bloqueado:** depende da investigação das listagens presas (ADR, ponto (b), sem solução escolhida). A menor investigação está na seção 5 |
| RB2: VoiceOver real numa pasta de 100 mil itens | Validação manual do fundador (ponto de parada) |
| Pedidos de acesso do macOS em pastas protegidas; "Mesclar todas as janelas" | Validação manual (ponto de parada da P3) |
| Registro no `STATE.md` | O arquivo não existe no repositório |

## 2. Revelar o arquivo atual na árvore

"Visualizar → Revelar na barra lateral", com ⇧⌘J (o atalho do Xcode):

1. Mostra a barra lateral, se estiver oculta.
2. Expande as pastas do caminho, uma a uma, esperando a listagem de cada uma.
3. Seleciona o arquivo e rola a lista até ele.

Detalhes:

- **Caminho em bytes:** o caminho real do documento é comparado com o último caminho conferido da raiz. Nada passa pelo nome exibido.
- **Expansão:** cada pasta do caminho é expandida pelo mesmo pedido da expansão normal. Nas pastas amplas, vale o orçamento e a regra C5 de sempre.
- **Itens ocultados pelo Puga:** se o arquivo estiver dentro de um deles (por exemplo `.git`), o pedido explícito liga "Mostrar itens ocultados pelo Puga" naquela janela.
- **Onde para, sem tentar de novo:** num nome que não está na pasta, numa pasta com erro (por exemplo, sem permissão), com a árvore não atual (C4) ou com o projeto encerrado.
- **Documento fora do projeto:** o menu fica desabilitado.

**Testes (dentro da bateria do explorador, agora 126 verificações):**
- caminho de quatro pastas recolhidas, com cada listagem retida por 0,4 s;
- barra lateral oculta;
- arquivo dentro de `.git`;
- nome inexistente;
- pasta sem permissão no caminho;
- documento solto.

## 3. RB3: digitação durante enxurrada

**Método** (`app/tests/run-project-storm-tests.sh`): três rodadas alternadas.

- **Rodada A:** 300 teclas a 60 Hz num documento solto, sem projeto aberto.
- **Rodada B:** 300 teclas num arquivo do projeto, com a barra lateral na tela e uma pasta expandida recebendo 50 mil arquivos novos durante a digitação.
- **Medido por tecla:**
  - a tecla até o desenho (edição, desenho e envio, como no banco E5);
  - também desde o horário previsto da tecla: uma pausa da thread principal atrasa a tecla seguinte.
- **Medido no laço principal:** a maior pausa.
- **Configuração:** a medição usa os valores provisórios do app (`ProjectExplorerProvisional`).

**Primeira medição (código da P5):** o limite de pausa passava (60 ms), mas a digitação **não** era equivalente. A p99 desde o horário previsto foi a **41–47 ms com enxurrada, contra 7–10 ms sem projeto**. Três causas foram medidas e corrigidas:

1. **Mudanças de centenas a milhares de itens recarregavam a pasta inteira** no `NSOutlineView` (~45 ms com 50 mil linhas).
   - Agora uma mudança acima de 256 itens é reordenada inteira **em segundo plano** e comparada com a ordem anterior por intercalação.
   - A thread principal recebe só as posições que saíram e entraram, já com os nós novos criados.
   - Inserir milhares de linhas custa até 6 ms. A recarga inteira ficou para a primeira listagem.
2. **O estado de cada pasta era consultado na thread principal** logo depois de cada aplicação. A consulta espera a trava do modelo, que a fila de trabalho segura enquanto aplica listagens grandes. É a limitação "consultas na thread principal" registrada na P3, agora medida.
   - Agora os estados são pedidos fora da thread principal, agrupados, e o resultado volta à thread principal.
   - Expandir, recolher e "Atualizar" continuam síncronos, como pedidos do usuário.
3. **A linha de estado era procurada com `row(forItem:)` mesmo quando não existia**, o que percorre todas as linhas. Agora só é procurada quando existe.

**Depois das correções** (3 execuções completas, 9 rodadas de cada tipo):

| Medida | A: sem projeto | B: enxurrada de 50 mil |
| --- | --- | --- |
| Tecla → desenho, p99 | 2,7–7,4 ms | 2,3–3,4 ms |
| Horário previsto → desenho, p99 | 3,3–7,7 ms | 3,4–5,1 ms |
| Maior pausa da thread principal | 13–33 ms | 50–60 ms |
| Maior aplicação na árvore | — | 21–29 ms |

**A digitação p99 durante a enxurrada ficou equivalente à da digitação sem projeto, e nenhuma pausa passou de 100 ms.** A árvore chega aos 50 mil arquivos em todas as rodadas.

## 4. Testes e regressões

| Bateria | Resultado |
| --- | --- |
| Explorador | 126 ok, 0 falhas, em 3 execuções |
| RB3 (enxurrada de 50 mil) | ok, 3 execuções |
| Camada (P3) | 42 ok |
| Observação (P4) | 64 ok |
| Documentos | 40 ok |
| Acessibilidade, conveniências, linhas, recuperação, busca, símbolos, sintaxe, visor | 45, 67, 28, 51, 38, 21, 37 e 42 ok |
| Edição | 129 ok e as mesmas 3 falhas de comparação de pixels anteriores à P5 |

**Explorador nesta máquina hoje** (com carga maior que ontem: carga média de 3,5 logo depois de reiniciar):

- primeira expansão de 10 mil entradas: 84–98 ms. O código do commit da P5, medido agora, dá 86–91 ms, contra 57–60 ms ontem. **A diferença é do ambiente, não desta etapa**, e o critério 3 (< 100 ms) fica sem folga;
- 100 mil: maior pausa de 80–96 ms;
- 100 mil + 1: 6 ms de pausa;
- enxurrada de 5 mil: pausa de 34–37 ms.

**Impedimento de ambiente nesta etapa:** o cache de crates do cargo (`~/.cargo/registry`) foi esvaziado fora desta sessão. Sem ele, nenhuma compilação offline do Rust funciona: `cargo test`, Clippy, `scripts/build-app.sh` e as baterias da fronteira. Esta etapa não muda o Rust. As baterias do app foram compiladas só com o Swift, com a biblioteca `target/release/liborka_ffi.a` e os bindings já gerados, que correspondem ao código Rust atual. Para restaurar o cache, é preciso baixar as crates (`cargo fetch`, com rede), o que pede a sua autorização.

## 5. Menor investigação para desbloquear "Tentar de novo" na listagem

A seção 7, item 6, ponto 2 manda que "Tentar de novo" comece uma listagem nova, numa thread nova, e que o resultado mais recente valha. O que falta saber não é como fazer a nova tentativa: é **quantas chamadas presas o processo aguenta**. Cada tentativa pode deixar uma thread e um descritor presos no sistema até ele responder.

A menor investigação:

1. Num volume que de fato não responde, medir o que acontece com 1, 8 e 32 chamadas presas: threads, descritores e memória. O volume pode ser um servidor NFS ou SMB local derrubado depois de montar, ou um disco de imagem com o processo de serviço suspenso.
2. Medir se a fila de listagens, com o limite atual, fica sem vagas.
3. Propor o limite de tentativas acumuladas por pasta (por exemplo, nenhuma nova enquanto a anterior estiver presa, ou um número pequeno), para aprovação.

Sem isso, implementar a nova tentativa seria escolher um limite sem evidência.

## 6. Limitações que permanecem

- **Valores provisórios:** continuam provisórios e reunidos em `ProjectExplorerProvisional`, sem mudança nesta etapa.
- **Primeira expansão de 10 mil e de 100 mil:** sem folga nesta máquina hoje (até 98 ms e 96 ms). O custo restante é o próprio `NSOutlineView`. Se passar do limite, o caminho previsto na T7 é dividir a aplicação.
- **Pedidos síncronos:** expandir, recolher e "Atualizar" ainda podem esperar a trava do modelo durante uma enxurrada (são pedidos do usuário, raros).
- **Revelação:** só por comando, sem acompanhar a aba ativa automaticamente.
- **Cobertura:** uma máquina só; SMB sem garantia.
