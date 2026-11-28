# Bloco 8, P9: limite de descritores no app aberto pelo Finder

- **Data:** 2026-11-27
- **Máquina:** Mac mini (Macmini9,1), macOS 26.7.3 (25G342); `launchctl limit maxfiles` 256/ilimitado; `kern.maxfilesperproc` 10.240.
- **Base:** [ADR 0006](../decisions/0006-project-explorer.md), seção 6.2 (2.048 como candidato para experimento; reserva provisória de 265); [P1](bloco-8-p1-medicoes.md) (o Finder dá 256); [P8](bloco-8-p8-vagas.md).
- **Decisão (fundador, 2026-11-28):** 2.048 adotado como limite flexível no lançamento, valor provisório (seção 7). As seções 1 a 5 são o experimento que levou à decisão.
- **Código definitivo:** `app/Sources/ProjectDescriptorLimit.swift`, chamado no início do lançamento (`AppDelegate`); valor em `ProjectExplorerProvisional.descriptorSoftLimit`.
- **Medição:** `poc/project-p9/` (`main.swift`, `run.sh`, `pin.c`).

## 1. Método

- **Abertura pelo Finder:** cada bateria virou um `.app` de medição, aberto pelo Finder (`tell application "Finder" to open`). Um roteiro interno registra os limites recebidos e grava a saída.
- **Duas variantes:** 256 (o que o Finder dá) e 2.048 (limite flexível elevado; o rígido intocado).
  - A bateria do experimento eleva **dentro do processo**, pelo lançamento real do app.
  - As outras, que não passam pelo lançamento, recebem `ulimit -Sn 2048` antes de começar. O efeito no processo é o mesmo.
- **Achado de método:** o `Process` do Foundation, que as baterias usam para `hdiutil` e `pgrep` e o Puga não usa, chama `setrlimit` e **eleva o limite flexível do processo em 2.304** (256 → 2.560). Sem tratar isso, as baterias nunca rodariam com 256; as anteriores, do terminal, já tinham limite de 1.048.576.
  - Uma biblioteca de medição (`pin.c`), carregada só nos pacotes de teste, registra a tentativa e mantém o limite do lançamento.
  - Ela atuou uma vez em cada bateria.

## 2. Limites e orçamento

| | Variante 256 | Variante 2.048 |
| --- | --- | --- |
| Limite recebido do Finder (flexível / rígido) | 256 / ilimitado | 256 / ilimitado |
| Pedido de elevação no lançamento | — | 2.048: **aceito, sem erro** |
| Limite final (flexível / rígido) | 256 / ilimitado | **2.048** / ilimitado (rígido inalterado) |
| Limite efetivo (com `kern.maxfilesperproc`) | 256 | 2.048 |
| Orçamento do kqueue (`max(0, min(1.024, efetivo − 265))`) | **0** | **1.024** |
| Descritores do app depois do lançamento | 4 | 4 |
| Pior caso das vagas da P8 (temporários) | 112 | 112 |
| Sobra com o kqueue inteiro ocupado e o pior caso da P8 | 140 | 908 |

**Descritores permanentes medidos:**
- raiz do projeto: 2 (A2 + pasta conferida);
- projeto comum: o fluxo FSEvents com `WatchRoot`, cerca de 13 num caminho de 9 componentes;
- pasta ampla: 1 por pasta observada.

Pasta ampla com 40 pastas expandidas: +5 com 256 (nenhum observador) e +45 com 2.048. As duas pastas abertas: +19 e +59.

## 3. Resultados

**Bateria do experimento** (lançamento real e orçamento real; 18 verificações, 0 falhas nas duas variantes):

| Cenário | 256 | 2.048 |
| --- | --- | --- |
| Pasta ampla, 40 pastas expandidas | **0 observadas; 40 "Possivelmente desatualizada"** | **40 observadas** |
| Mudança numa pasta expandida da pasta ampla | não aparece sem "Atualizar" | aparece sozinha (kqueue) |
| Pasta comum (FSEvents) | mudança aparece sozinha | mudança aparece sozinha |
| Volume parado, 60 pastas pedidas | 8 vagas presas; 41 descritores de 256 | 8 vagas presas; 35 de 2.048 |
| Documento de outro volume com o volume parado | abre | abre |
| Remontagem | projeto reaberto e listado | projeto reaberto e listado |
| Falta de descritores (2 livres) | as 30 pastas com erro "Erro de leitura (24)", nunca vazias; "Atualizar" lista depois | igual; só 2 observadores abertos |
| Encerramento | orçamento em 0 | orçamento em 0 |

**Baterias existentes, abertas pelo Finder:**

| Bateria | 256 | 2.048 |
| --- | --- | --- |
| Camada (P3) | 42 ok | 42 ok |
| Observação (P4) | 64 ok | 64 ok |
| Explorador | 126 ok (10 mil: 76 ms; 100 mil: pausa 80 ms) | 126 ok (10 mil: 77 ms; 100 mil: pausa 79 ms) |
| Volume parado (P8) | **51 ok, 4 falhas** | **49 ok, 3 falhas** |

**Falhas:**
- **256, volume parado, G3:** com 12 projetos abertos ao mesmo tempo, os descritores **acabam**: cada projeto comum mantém o FSEvents (cerca de 13) e os 2 da raiz. As listagens falham com `EMFILE` em vez de ficar presas, 11 montagens ficam sem chamada em andamento, e reabrir projetos falha 3 vezes. Os erros aparecem como erro, nunca como pasta vazia (RB6). **É o limite real de 256, não um defeito da P8.**
- **2.048, volume parado, G5:** o teste não encontrou um projeto com a conferência esperando vaga dentro do prazo e caiu na escolha padrão. A mesma verificação passou na variante 256 e nas 3 execuções anteriores pelo terminal. É uma corrida do próprio teste, sem relação com o limite; precisa de investigação à parte.

## 4. Conclusões

1. **Com 256, o explorador não cumpre a T3-K no app real:** nas pastas amplas, nada abaixo da raiz é observado, porque o orçamento é 0.
2. **Com 256, uma dúzia de projetos comuns abertos esgota o processo.** O registro da P8 reserva até 112 descritores, mas não conhece o limite real; com 256, o que falha primeiro é o sistema (`EMFILE`). O Puga mostra erro, não pasta vazia.
3. **Com 2.048, tudo o que foi medido funciona** e sobram cerca de 900 descritores no pior caso combinado. O sistema aceita a elevação sem erro, e o limite rígido continua ilimitado.
4. **Risco do `select` (FD_SETSIZE de 1.024):** o executável final não tem símbolos de `select` ou `poll` (P8), mas descritores acima de 1.024 passam a existir; qualquer código futuro que use `select` quebraria.

## 5. Limites do experimento

- Uma máquina só, macOS 26.7.3; o `launchctl` desta máquina dá 256 (é o padrão do sistema).
- A cópia de medição não é o `Puga.app` assinado com o runtime endurecido. A elevação foi exercida pelo lançamento real do app (`AppDelegate`) dentro do pacote de medição.
- Volumes de rede não medidos.

## 6. Corrida do G5 (bateria do volume parado): diagnóstico e correção

O G5 falhava às vezes. Reproduzido com `ORKA_STUCK_ONLY=G5 ORKA_STUCK_REPEAT=n app/tests/run-project-stuck-tests.sh`: 2 a 3 falhas em 8 rodadas. O diagnóstico, impresso na falha, separou duas causas:

1. **Defeito na interface:**
   - **"Aguardando para verificar este volume"** dependia do resumo de estados da última consulta, que fica velho num projeto sem listagens em andamento; o aviso não aparecia. Agora o aviso vale até a conferência começar ou terminar.
   - **"Verificando…" depois de uma espera:** o limiar de 300 ms era contado desde o pedido, não desde o início da execução, então não disparava depois da espera. Agora conta do início da execução.
2. **Corrida do próprio teste:** uma conferência iniciada antes dos ganchos de teste ainda terminava e liberava a vaga, e o projeto "em espera" escolhido mudava. Agora a escolha só é feita quando as 8 conferências em execução estão comprovadamente presas (já viraram C4).

**Teste novo:** "Verificando…" aparece depois da espera, contado do início da execução.

**Resultado:** G5 em **10 de 10 rodadas** (71 verificações, 0 falhas), e a bateria completa passa pelo terminal e pelo Finder.

## 7. Implementação definitiva e validação

**Comportamento no lançamento:**
- eleva só o limite flexível para 2.048;
- nunca reduz um limite já maior, nunca toca no rígido;
- se o rígido for menor que o pedido, ou o sistema recusar, não contorna: segue com o limite recebido e registra o resultado (`ProjectDescriptorLimit.record` e log do sistema, sem dados de projeto);
- o orçamento do kqueue usa o limite efetivo real.

**Teste da falha:** a variante "rígido" reduz o limite rígido para 1.024 antes do lançamento, e o app segue com 256 (`hardLimitTooLow`).

A biblioteca de medição só deixa passar a elevação do próprio app (pedido de exatamente 2.048); a do Foundation é barrada nas duas variantes.

**Pelo Finder:**

| Bateria | Abertura normal (2.048) | Rígido de 1.024 (falha da elevação) |
| --- | --- | --- |
| Experimento (20 verificações) | 20 ok: recebido 256/ilimitado; **elevado para 2.048**; orçamento do kqueue 1.024; 40 pastas amplas observadas; mudanças aparecem sozinhas | 20 ok: **não tentado** (rígido menor); segue com **256**; orçamento 0; 40 "Possivelmente desatualizada"; o app inicia e funciona |
| Volume parado (60 pastas) | 8 vagas presas; 37 descritores de 2.048 | 8 vagas presas; 41 de 256 |
| Faltando descritores (2 livres) | 30 pastas com "Erro de leitura (24)", nunca vazias; documento abre | igual |
| Camada (P3) | 42 ok | — |
| Observação (P4) | 64 ok | — |
| Explorador | 126 ok | — |
| Volume parado (P8) | **53 ok, 0 falhas** | — |

**Pelo terminal:**
- `cargo test --workspace`: 20 baterias ok; diferencial do RB1 com 300 sementes ok; Clippy sem avisos;
- fronteira: P2 30 ok, B5.13 116 ok;
- P3 42, P4 64, explorador 126, volume parado 53, RB3 (p99 de 3,1 ms com enxurrada × 3,4 ms sem projeto);
- documentos, recuperação, busca, conveniências, linhas, visor, sintaxe, símbolos: ok;
- edição: as mesmas 3 falhas de pixels anteriores à P5;
- executável final com 0 símbolos de rede.

**Acessibilidade (E7):** na primeira validação, a sessão do Mac estava com a tela bloqueada, e as consultas de acessibilidade do sistema falham nesse estado. Repetida com a sessão desbloqueada (2026-11-28): **45 ok, 0 falhas, em 2 execuções**.
