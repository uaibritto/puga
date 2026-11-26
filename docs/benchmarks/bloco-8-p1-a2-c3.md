# Bloco 8, P1, segunda entrega: A2 experimental e medições complementares de C3

- **Data:** 2026-11-26
- **Máquina:** Mac mini (Macmini9,1), macOS 26.7.3 (25G342). Uma máquina só.
- **Base:** decisões do fundador de 2026-11-26 sobre C2 (A2 com conferência pelo descritor) e C3 (reserva provisória de 265, candidato 2.048 para experimentar); [ADR 0006](../decisions/0006-project-explorer.md), T6 e seção 6.2.
- **Código:** experimental, em `poc/project-p1/a2/` (Rust, sem dependências) e `poc/project-p1/fd/` (sonda no Puga.app). **Nada foi integrado à produção.**
- **Resultados brutos:** [`p1-a2-testes.txt`](bloco-8-p1-raw/p1-a2-testes.txt) (três execuções completas) e [`p1-c3-complemento.txt`](bloco-8-p1-raw/p1-c3-complemento.txt).
- **Primeira entrega:** [`bloco-8-p1-medicoes.md`](bloco-8-p1-medicoes.md), já com as três correções pedidas.
- **Situação:** evidências para a decisão definitiva de C3 e para a validação do A2. **Nenhum limite foi escolhido.**

## 1. Como reproduzir

```bash
poc/project-p1/a2/run.sh 3     # A2 e orçamento: APFS interno + imagens APFS e exFAT, 3 vezes
poc/project-p1/fd/build.sh     # cópia de medição do Puga.app com a sonda
poc/project-p1/fd/run.sh       # primeira entrega (também cria as fixtures)
poc/project-p1/fd/run-c3.sh    # medições complementares de C3 (abre janelas, usa automação de teclado)
```

O `run-c3.sh` recusa rodar com o Puga.app de produção aberto, porque a pasta de recuperação é compartilhada. Ele confere essa pasta antes e depois (0 arquivos nos dois momentos).

## 2. A2 experimental (C2)

### 2.1. O que foi implementado (`poc/project-p1/a2/src/lib.rs`)

1. **Abertura da raiz:** `RootWatch::open(caminho canônico)` abre um descritor `O_EVTONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC`. A identidade é lida **pelo descritor** (`fgetattrlist`: identificador da pasta, data de criação e UUID do volume) e um kqueue é armado com `DELETE`, `RENAME`, `REVOKE`, `WRITE`, `ATTRIB`, `LINK` e `EXTEND`.
2. **Conferência** (`check`, a cada aviso e periodicamente):
   1. lê os avisos acumulados; `REVOKE` dá "volume indisponível";
   2. o `F_GETPATH` dá **só o caminho candidato** (`EBADF`/`ENXIO` também dão "volume indisponível");
   3. o candidato é aberto com `O_NOFOLLOW | O_DIRECTORY`;
   4. a identidade é conferida **pelo descritor aberto**.
   - Identidade igual: **encontrada**, com o descritor conferido para as operações seguintes.
   - Identidade diferente: **substituída**.
   - Nada no caminho, ou um link: **não encontrada**.
   - Identidade ilegível: **sem conclusão a favor da pasta**.
3. **Readoção** (`reacquire`): depois de "volume indisponível", tenta pelo último caminho conhecido, com a mesma conferência. Só volta a observar se a identidade for a original.
4. **Nenhuma pasta com outra identidade é aceita**, nem na conferência, nem na readoção.

### 2.2. Achado técnico: o descritor conferido precisa ser `O_EVTONLY`

A primeira versão abria o candidato com `O_RDONLY`. Com esse descritor aberto, **o `hdiutil detach` recusou ejetar o volume** ("volume em uso").

Com `O_EVTONLY`:
- a ejeção funciona;
- o descritor continua servindo de base para `openat` e para ler a pasta (`fdopendir`/`readdir`), conferido nos testes do A2.

O controle com `O_RDONLY` (ejeção recusada) e o caso com `O_EVTONLY` (ejeção aceita) estão os dois em `tests/volume.rs`, nas imagens APFS e exFAT, com o mesmo resultado nas três execuções.

O experimento passou a usar `O_EVTONLY` no candidato. **Não muda a direção do A2.** Só fixa como cumprir a condição 2 (operar a partir do descritor) sem prender o volume.

Os descritores `O_RDONLY` das listagens continuam atrasando a ejeção enquanto estão abertos, como a T1 já registra.

### 2.3. Resultados (3 execuções completas, 0 falhas; mesmo resultado nas três)

| Cenário | APFS interno | Imagem APFS | Imagem exFAT | Avisos do kqueue |
| --- | --- | --- | --- | --- |
| Renomeada | encontrada em caminho novo | igual | igual | `RENAME` (exFAT: + `ATTRIB`) |
| Movida + pasta substituta no caminho antigo | encontrada no destino; substituta recusada | igual | igual | `RENAME` |
| Pasta acima renomeada | encontrada em caminho novo | igual | igual | **nenhum** |
| Enviada ao Lixo (`/usr/bin/trash`) | encontrada no Lixo | igual | igual | `RENAME` |
| Excluída | não encontrada | igual | igual | `DELETE`, `WRITE`, `LINK` |
| Excluída + pasta substituta no mesmo caminho | **substituída** (5 conferências seguintes: nunca aceita) | igual | igual | `DELETE`, `WRITE`, `LINK` |
| Troca só de maiúsculas | encontrada em caminho novo | igual | igual | **`DELETE` + `RENAME`** |
| Pasta trocada entre conferir e usar | o descritor conferido lista a pasta original; `openat` funciona | igual | igual | — |
| Abrir a raiz por um link | recusado (`ENOTDIR`) | igual | igual | — |
| Movida + link no caminho antigo | encontrada no caminho real, nunca o link | igual | igual | `RENAME` |
| Movida para outro volume (APFS interno → imagem APFS) | não encontrada; a readoção nunca aceita a cópia | — | — | `DELETE` |
| Excluir e recriar 50 vezes | pasta nova aceita 0/50 | 0/50 | 0/50 | — |
| Volume ejetado | — | volume indisponível; descritor solto | igual | `REVOKE` |
| Readoção com o volume ausente | — | não encontrada | igual | — |
| Readoção depois de remontar | — | encontrada; volta a observar | igual | — |
| Renomeada depois da readoção | — | encontrada em caminho novo | igual | `RENAME` |
| Controle: ejetar com um descritor `O_RDONLY` da pasta aberto | — | **recusado** (volume em uso) | **recusado** | — |
| Ejetar com o descritor conferido (`O_EVTONLY`) aberto | — | ejetado | ejetado | — |
| Remontado com outra pasta no caminho | — | **substituída** | **substituída** | — |
| Conferência periódica (2.000 seguidas) | 24–37 µs cada; sem vazamento | 24–25 µs | 24 µs | — |

Observações:
- **Os avisos não são fatos.** A troca só de maiúsculas chega com `DELETE` + `RENAME`, e a pasta continua lá. Isso confirma que os avisos só disparam a conferência.
- **Pasta acima renomeada: nenhum aviso.** Só a conferência periódica descobre o caminho novo.
- **exFAT:** o macOS cria arquivos AppleDouble (`._main.rs`) ao lado dos arquivos. O teste os desconsidera ao comparar o conteúdo da pasta.

### 2.4. Limites que continuam (não validados)

- **SMB e outros volumes de rede: sem medição e sem garantia de suporte.** Não há servidor nesta máquina.
- **exFAT só em imagem de disco nova e pequena.** Ficaram de fora:
  - o disco USB real;
  - volume modificado em outro sistema;
  - volume grande ou fragmentado;
  - a geração do identificador de pastas (pode depender da posição no disco);
  - a resolução de 10 ms da data de criação.
  - Uma repetição de identidade é improvável, mas não está descartada.
- **A tripla não distingue cópias idênticas de uma imagem de disco** (mesmo UUID, identificadores e datas). É um limite aceito no ADR 0005; não testado aqui.
- **Ciclo de vida numa sessão real:** o A2 não foi integrado ao app. A readoção foi testada com imagens, não com discos externos nem com suspensão do Mac.
- **Pastas protegidas pelo macOS (TCC) e caminhos perto de `MAXPATHLEN`:** não testados.

## 3. Medições complementares de C3

Todas no Puga.app aberto pelo Finder, com a sonda (1 descritor a mais em cada número de "em uso").

### 3.1. Fechar documentos e vazamentos

| Ciclo | 50 abertos | Depois de fechar 49 |
| --- | --- | --- |
| 1 | 105 | 7 |
| 2 | 105 | 7 |
| 3 | 105 | 7 |

7 = base 4 + 1 documento restante (2) + sonda. **Sem vazamento em três ciclos.** Fechar a última janela encerra o app (`applicationShouldTerminateAfterLastWindowClosed`), por isso o ciclo fecha 49.

### 3.2. Painel Abrir

Com o painel aberto por 2 s: **+2 sobre o estável** (7 → 9). Depois de fechar, volta a 7.

### 3.3. Instantâneo de recuperação: não medido, e achado à parte

Com uma alteração não salva e espera de 4 s (e, numa repetição, 10 s), **nenhuma cópia de recuperação apareceu na pasta de recuperação**. Isso aconteceu na cópia de medição e também no **Puga.app de produção**.

Os testes de recuperação do próprio projeto (`app/tests/run-recovery-tests.sh`) passam: **51 ok, 0 falhas**.

Não investiguei a causa, que está fora do escopo da P1. Pode ser a forma de edição por automação de teclado ou um defeito real. **O custo transitório da recuperação continua sem medição (E: 2).** A causa precisa de investigação separada.

### 3.4. Limite de 2.048 no app aberto pelo Finder

| Passo | Resultado |
| --- | --- |
| Limite recebido | flexível 256, rígido ilimitado |
| `setrlimit` para 2.048 | aceito; flexível 2.048 |
| `O_EVTONLY` até `EMFILE` | **2.043** (+ 5 em uso = 2.048) |

**O Puga.app aberto pelo Finder consegue elevar efetivamente o limite para 2.048.**

### 3.5. App com descritores acima de `FD_SETSIZE`

Com 1.500 descritores segurados (números até 1.507), o app:
- abriu um documento;
- editou e salvou (conferido no disco);
- abriu e fechou o painel Abrir;
- continuou em execução.

Ao soltar, voltou a 7.

## 4. Reserva e degradação controlada (teste reproduzível)

`poc/project-p1/a2/tests/budget.rs`, num processo próprio, para cada limite flexível:
1. calcula `orçamento = max(0, min(1.024, limite efetivo − 265))`, com o limite efetivo igual ao menor entre o flexível e `kern.maxfilesperproc`;
2. tenta registrar 1.100 observadores;
3. com eles registrados, executa as operações essenciais do pior caso S3: 50 documentos com 2 descritores cada, 1 salvamento com 4 transitórios e 8 listagens com 2 cada.

| Limite pedido | Limite efetivo | Orçamento | Observadas | Não observadas | Operações essenciais |
| --- | --- | --- | --- | --- | --- |
| 256 | 256 | 0 | 0 | 1.100 | todas ok |
| 300 | 300 | 35 | 35 | 1.065 | todas ok |
| 1.024 | 1.024 | 759 | 759 | 341 | todas ok |
| 1.289 | 1.289 | 1.024 | 1.024 | 76 | todas ok |
| 2.048 | 2.048 | 1.024 | 1.024 | 76 | todas ok |
| 4.096 | 4.096 | 1.024 | 1.024 | 76 | todas ok |
| 20.000 | **10.240** | 1.024 | 1.024 | 76 | todas ok |
| **Controle:** 256 **sem** orçamento | 256 | — | 253 até `EMFILE` | — | **falha no primeiro documento (`EMFILE`)** |

- Ao final, os descritores do processo voltam ao valor inicial (4 = 4).
- Resultado idêntico nas três execuções.
- **A reserva protegeu as operações essenciais em todos os limites; sem ela, a primeira operação essencial falha.**
- As listagens do teste usam o código do teste, não a T1 real. As operações essenciais são simuladas pelo número de descritores que ocupam, não pelo app.

## 5. Auditoria de `select()` e `FD_SETSIZE`

| Onde | Resultado |
| --- | --- |
| Puga.app de produção (`nm -u`, 620 símbolos importados) | **nenhum** `select`, `pselect`, `poll` nem `__darwin_check_fd_set_overflow` |
| `liborka_ffi.a` (núcleo e fronteira) | **não verificável pelo `nm` do Xcode** (a biblioteca é bitcode, por causa do LTO; correção feita na P2). O núcleo e a fronteira estão dentro do executável final, conferido na linha acima |
| Fontes do app, do núcleo e da fronteira | nenhum uso (os `select(...)` em `Search.swift` são um método de seleção de texto) |
| Dependências Rust (`cargo tree`) | `libc` e `rustix` declaram `select`/`poll`, `uniffi_core` usa `poll` de *futures* (não é a chamada do sistema), `getrandom` menciona `poll`; nada disso chega ao binário final (confirmado pelo `nm`) |
| Frameworks do sistema (AppKit, Foundation) | não auditáveis por símbolos; **teste empírico da seção 3.5 sem problemas** com descritores até 1.507 |

**Risco que permanece:**
- Uma dependência futura, ou um caminho do sistema não exercitado, que use `FD_SET` com um descritor acima de 1.024 faria o app **encerrar** (o SDK do macOS confere o limite e aborta), em vez de corromper memória.
- Toda dependência nova deve ser auditada pelos símbolos importados do binário final, como nesta seção.

## 6. Atualização da tabela de reserva (S1–S3)

| Componente | Antes | Agora | Origem |
| --- | --- | --- | --- |
| Painel Abrir | desconhecido | **+2** | **medido** |
| Fechar documentos | não testado | **sem vazamento** (3 ciclos) | **medido** |
| Elevar a 2.048 pelo Finder | não testado | **efetivo** (2.043 + 5) | **medido** |
| Recuperação | E: +2 | **continua E: +2** (não medido, seção 3.3) | estimado |
| Reserva S3 com 25% | 265 | 265; a soma ganha +2 do painel (214), e a margem de 51 ainda o cobre | estimado |

Os parâmetros de concorrência (8 listagens, 8 presas, 4 projetos) continuam **estimativas de experimento**, não regras de produto.

## 7. O que falta para a decisão definitiva de C3

1. Medir o transitório da recuperação, depois que a causa da seção 3.3 for esclarecida.
2. Medir o projeto integrado: FSEvents com `WatchRoot` em volumes externos, listagens reais da T1 e o descritor da raiz do A2 no app.
3. Validar os limites de concorrência das listagens com a investigação das chamadas presas (ADR 0006, seção 7, item 6).
