# Bloco 8, P1, primeira entrega: descritores do Puga.app e identidade da raiz (A2 × A3)

- **Data:** 2026-11-25
- **Máquina:** Mac mini (Macmini9,1), macOS 26.7.3 (25G342). Uma máquina só; macOS 15 não testado.
- **Base:** [ADR 0006](../decisions/0006-project-explorer.md), seção 6.2 (C3) e T6 (C2).
- **Código:** descartável, em `poc/project-p1/` (nada aqui é código de produção).
- **Resultados brutos:** [`bloco-8-p1-raw/`](bloco-8-p1-raw/). Os caminhos pessoais foram trocados por `~` e `<repo>`.
- **Situação:** resultados para aprovação. **Nada foi decidido:** nenhum limite de descritores foi escolhido, e nem A2 nem A3 foi adotada.

## 1. Como reproduzir

```bash
poc/project-p1/fd/build.sh     # cópia de medição do Puga.app com a sonda (target/p1/fd/Puga.app)
poc/project-p1/fd/run.sh       # abre janelas; usa o Finder e a automação de teclado para salvar
poc/project-p1/root/run.sh     # imagens de disco APFS e exFAT temporárias, sem sudo
```

- **Cópia de medição:** é o Puga.app com as mesmas fontes, opções e assinatura de `scripts/build-app.sh`. Muda só o identificador do pacote (`dev.orka.Orka.p1fdprobe`), para não se confundir com o app de produção no LaunchServices.
- **Sonda (`probe.c`):** um construtor C, ligado só a essa cópia. Registra o `RLIMIT_NOFILE` recebido de quem lançou o app e conta os descritores a cada 2 ms (ou sem pausa, no salvamento). Também executa comandos lidos de um arquivo de controle: listagens, descritores `O_EVTONLY` até `EMFILE`, `setrlimit` e um fluxo FSEvents.
- **Abertura do app:** feita pelo próprio Finder (`tell application "Finder" to open`), sem passar pelo terminal.
- **Repetições:** as medições de descritores rodaram três vezes (o salvamento e o FSEvents, duas) e o A2 × A3 rodou quatro vezes, sempre com os mesmos números.

## 2. Descritores (C3)

### 2.1. Limites recebidos

| Aberto por | Limite flexível | Limite rígido |
| --- | --- | --- |
| **Finder** | **256** | ilimitado |
| `open` (LaunchServices) | 256 | ilimitado |
| Terminal (execução direta) | 1.048.576 (herdado) | ilimitado |

- **Sistema:** `kern.maxfilesperproc` = 10.240 e `kern.maxfiles` = 30.720, com ~4.400 descritores em uso no sistema inteiro.
- **Isto confirma por medição o que a P0 só tinha visto pela configuração:** o Puga.app aberto pelo Finder recebe 256.

### 2.2. Consumo do app (aberto pelo Finder)

A sonda ocupa 1 descritor (o próprio log), que fica de fora dos números abaixo.

| Situação | Descritores do app | Composição |
| --- | --- | --- |
| Aberto, janela sem título | **4** | 3 de entrada e saída padrão (`/dev/null`) + 1 trava da pasta de recuperação |
| 1 documento | 6 | + 2 por documento |
| 10 documentos | 24 | + 2 por documento |
| 50 documentos | 104 | + 2 por documento |
| Pico ao abrir 1 documento | +1 sobre o estável | transitório |
| **Pico ao salvar** (10 salvamentos, amostragem sem pausa) | **+4 sobre o estável** | transitório |

- **Cada documento aberto usa 2 descritores** `O_EVTONLY`: um no arquivo e um na pasta dele (`FileWatcher.swift`). A pasta conta uma vez por documento, mesmo quando vários documentos estão na mesma pasta.
- **AppKit, fontes, XPC e logs não aparecem como descritores numerados.** O `lsof` só mostra `/dev/null`, a trava, os documentos e as pastas deles; o resto do sistema usa memória mapeada e portas Mach, que não contam no `RLIMIT_NOFILE`.

### 2.3. Componentes do projeto (o app ainda não abre projetos)

| Componente | Descritores | Como foi medido |
| --- | --- | --- |
| Listagem no estilo da T1 (pasta pai + pasta) | **2 por listagem em andamento** (1, 8 e 32 simultâneas): **teto da implementação da PoC**, que mantém a pasta pai aberta durante toda a listagem; uma T1 que feche a pai logo depois do `openat` usaria 1 | Dentro do app aberto pelo Finder |
| Fluxo FSEvents na raiz **sem** `WatchRoot` | **0** | Processo à parte e dentro do app |
| Fluxo FSEvents na raiz **com** `WatchRoot` (como a T3 prevê) | **1 kqueue + 1 por componente do caminho até `/`**: 3 em `/`, 6 em `~`, 8 no repositório, 13 numa pasta 8 níveis abaixo | Processo à parte (`fsevents-watchroot.c`) e dentro do app (13) |
| kqueue por pasta expandida (pastas amplas) | 1 por pasta | P0 e o item abaixo |

**Achado novo:** com `kFSEventStreamCreateFlagWatchRoot`, um projeto comum custa cerca de profundidade + 1 descritores (pelo `lsof`, as pastas do caminho até `/System`). A P0 e o ADR não contavam com esse custo.

### 2.4. Capacidade com o limite recebido do Finder

| Documentos abertos | `O_EVTONLY` abertos até `EMFILE` | Abrir um arquivo com tudo cheio |
| --- | --- | --- |
| 0 | **251** | **falha (`EMFILE`)** |
| 50 | **151** | **falha (`EMFILE`)** |

Esgotado o limite, o app não consegue abrir nem salvar nada. Isso confirma por medição a necessidade da reserva (C3, item 4).

### 2.5. Elevação do limite dentro do app aberto pelo Finder

| Pedido ao `setrlimit` | Resposta | Efeito real |
| --- | --- | --- |
| 1.024, 2.048, 4.096, 10.240 | aceito | o valor pedido |
| 10.241 e 20.000 | **aceito** | **continua 10.240**: 10.235 `O_EVTONLY` e depois `EMFILE` |

- **O `setrlimit` aceita valores acima de `kern.maxfilesperproc` sem dar erro, mas o kernel não passa de 10.240.** O "limite efetivo" da fórmula do ADR é, na prática, o menor entre o limite flexível e `kern.maxfilesperproc`, e não só o que o `getrlimit` devolve.
- Com o limite elevado, **os descritores chegaram ao número 10.239**, muito acima do `FD_SETSIZE` de 1.024. O risco do `select()` registrado no ADR se torna concreto assim que o limite passa de 1.024.

### 2.6. O que estes números permitem calcular (sem escolher limite)

A reserva da seção 6.2 depende de quantos documentos, projetos e listagens simultâneas o app precisa garantir:

- base: 4;
- documentos: 2 cada;
- pico ao salvar: +4;
- projeto comum com FSEvents e `WatchRoot`: profundidade + 1;
- listagem em andamento: 2;
- descritor da raiz (se A2 for aprovada): 1 por projeto comum; nas pastas amplas, ele reutiliza o do kqueue.

Fixar esses máximos é a decisão que falta para propor o limite (C3, item 5).

## 3. Identidade da raiz: A2 × A3 (C2)

Cada cenário cria uma raiz nova, registra a identidade (UUID do volume, identificador da pasta e data de criação, ADR 0005, seção 3.2), arma A2 e A3, faz a ação e pergunta onde a raiz está. "Com conferência" quer dizer que um caminho só é aceito se a identidade nele for a original (regra 1 de C2).

### 3.1. Resultado por volume (8 cenários cada, mesmo resultado nas quatro execuções)

| Volume | `VOL_CAP_FMT_PATH_FROM_ID` | A2 cru (`F_GETPATH`) | **A2 com conferência** | **A3 com conferência** |
| --- | --- | --- | --- | --- |
| APFS interno | sim | 5/8 | **8/8** | **8/8** |
| Imagem APFS | sim | 6/8 | **8/8** | 7/8 (após ejetar: `ENOTSUP`) |
| Imagem exFAT | **não** | 6/8 | **8/8** | **0/8 (`ENOTSUP` em todos)** |
| SMB | — | não medido | não medido | não medido |

Os oito cenários: renomeada; movida; movida com outra pasta criada no caminho antigo; pasta acima renomeada; enviada ao Lixo; excluída; excluída com outra pasta no mesmo caminho; volume ejetado (nas imagens) ou movida para outro volume (no APFS interno). Também foram medidas a identidade depois de remontar o volume e 50 ciclos de excluir e recriar a pasta.

Tabela completa: [`p1-raiz-a2-a3.md`](bloco-8-p1-raw/p1-raiz-a2-a3.md).

### 3.2. Achados

1. **O `F_GETPATH` devolve o caminho antigo depois que a raiz é excluída**, nos três volumes.
   - Se outra pasta for criada nesse caminho, o A2 sem conferência apontaria para a pasta errada. É exatamente o caso que a regra 1 proíbe.
   - **Com a conferência de identidade, o A2 acerta todos os cenários**, inclusive esse.
   - O aviso `DELETE` do kqueue chega nesses casos e serve de sinal adicional.
2. **O A3 não funciona em exFAT:** o volume não declara `VOL_CAP_FMT_PATH_FROM_ID`, e o `fsgetpath` devolve `ENOTSUP`. Em APFS, o A3 acerta todos os cenários com a raiz presente. Depois de ejetar, o `ENOTSUP` não distingue "volume saiu" de "volume sem suporte".
3. **Quando a pasta acima da raiz é renomeada, a raiz não recebe aviso nenhum do kqueue.** A2 e A3 encontram o caminho novo quando consultados. Esse caso depende da conferência periódica (regra 6).
4. **Avisos do kqueue (A2):**
   - `RENAME` ao renomear, mover e enviar ao Lixo (em exFAT, também `ATTRIB`);
   - `DELETE` ao excluir e ao mover para outro volume;
   - `REVOKE` ao ejetar, quando o `F_GETPATH` passa a devolver `EBADF`.
   - O descritor `O_EVTONLY` não impediu a ejeção nem a exclusão.
5. **No exFAT, a identidade lida pelo descritor continua "conferindo" depois que a pasta foi excluída**, ao contrário do APFS, onde ela some. Lá, a exclusão só se revela pelo `DELETE` e pela conferência no caminho.
6. **Lixo:** o caminho devolvido foi `~/.Trash/projeto` no APFS interno e `.Trashes/501/projeto` nas imagens. A conferência de identidade nesses caminhos funcionou sem pedido de acesso nesta máquina.
7. **Movida para outro volume:** a pasta copiada tem outra identidade. As duas alternativas dão "não encontrada", que é o esperado (ADR 0005, seção 3.2, item 3).
8. **Identidade estável nesta amostra:**
   - 0 repetições de identidade em 50 ciclos de excluir e recriar, em cada volume;
   - ao remontar a imagem, a identidade se manteve, inclusive em exFAT. É uma amostra pequena e não contradiz a cautela do ADR 0005, seção 3.7.
   - **Não generalizar para o exFAT:** o que se mediu aqui é o identificador de **pastas** lido pelo `getattrlist`, numa imagem nova e pequena. Os identificadores "sintéticos e instáveis" da P0 eram de **arquivos**, vindos do FSEvents. São coisas diferentes; disco USB real, volume modificado em outro sistema e volume grande não foram testados.
9. **Custo por consulta:** `F_GETPATH` de 7 a 21 µs; `fsgetpath` de 4 a 58 µs (167 µs uma vez, em exFAT). As duas cabem na conferência periódica.

## 4. Limitações

- **SMB e outros volumes de rede:** não medidos. Não há servidor nem volume de rede nesta máquina.
- **exFAT:** só em imagem de disco, sem disco USB real.
- **Projeto:** o app ainda não abre projetos. O custo do projeto (FSEvents, listagens, kqueue) foi medido por componente, parte dentro do app aberto pelo Finder e parte em processo à parte, e não como uma integração.
- **Pico ao salvar:** a amostragem sem pausa ainda pode perder descritores que vivem menos que o intervalo entre duas amostras. O pico real pode ser um pouco maior.
- **Pasta de recuperação compartilhada:** a cópia de medição usa a mesma pasta de recuperação do Puga.app (`dev.orka.Orka/Recovery.noindex`). Conferi que ela ficou limpa, e o app de produção não estava aberto durante as medições.
- **Não testado:** pastas protegidas pelo macOS (TCC), caminhos perto de `MAXPATHLEN`, A2 com o app integrado e o ciclo de vida do descritor da raiz ao longo de uma sessão real. Também não testei o comportamento de `select()` (só registrei os números de descritor).
- **Também não testado nesta entrega:** fechar documentos (vazamento), raiz aberta por um link simbólico (o `open` com `O_EVTONLY` desta PoC segue links), troca só de maiúsculas e readoção da raiz depois de remontar o volume. Os quatro foram cobertos na segunda entrega ([`bloco-8-p1-a2-c3.md`](bloco-8-p1-a2-c3.md)).
- **Uma máquina e uma versão do macOS.**

## 5. Para aprovação do fundador

**C2 (identidade da raiz):**
- Pela regra 2, apresento os resultados.
- O A2 só foi confiável nos cenários medidos **junto com a conferência de identidade** no caminho devolvido. Sozinho, o `F_GETPATH` devolve o caminho antigo depois de uma exclusão.
- O A3 não é universal: falha em exFAT.
- SMB continua sem medição.

**C3 (descritores):**
- A tabela da seção 2.6 dá os números para dimensionar a reserva.
- O limite efetivo precisa considerar `kern.maxfilesperproc`.
- O FSEvents com `WatchRoot` acrescenta cerca de profundidade + 1 descritores por projeto comum.
- Nenhum limite foi proposto.
