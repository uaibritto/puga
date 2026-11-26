# Bloco 8, P2: fronteira do projeto (UniFFI)

- **Data:** 2026-11-26
- **Máquina:** Mac mini (Macmini9,1), macOS 26.7.3 (25G342).
- **Base:** [ADR 0006](../decisions/0006-project-explorer.md) (seção 10, etapa P2) e [ADR 0002](../decisions/0002-rust-swift-boundary.md) (regras da fronteira); núcleo da P1 em [`bloco-8-p1-nucleo.md`](bloco-8-p1-nucleo.md).
- **Código:** `ffi/src/project.rs`. No núcleo, só `FolderId::from_raw`/`raw` e `Generation::from_raw`/`raw`.
- **Fora desta etapa:** o app. Nenhum arquivo de `app/` mudou; o app só foi montado para confirmar que os bindings novos compilam junto.

## 1. Contrato

| Objeto ou função | Papel |
| --- | --- |
| `ProjectRoot.open(path: Data)` | Abre a raiz pelo caminho **canônico**, em bytes. Um link no último componente é recusado (`RootOpenFailure.NotADirectory`) |
| `ProjectRoot.check()`, `reacquire()`, `volumeRevoked()` | Conferência A2: `Found(path, moved)`, `Replaced`, `NotFound`, `VolumeGone`, `Unverifiable`. Só um `Found` habilita listagens; qualquer outro resultado descarta a pasta conferida |
| `ProjectRoot.list(request:)` | Executa um pedido **numa thread de fundo de quem chama**. A trava da raiz só copia o descritor conferido: listagens rodam em paralelo, e uma chamada presa não trava a raiz |
| `ProjectRoot.broadKind(home:)` | Classificação de raiz ampla (D7), pela pasta conferida |
| `ProjectListing` | Resultado **opaco**: as entradas ficam no Rust até o `apply` e só podem ser aplicadas uma vez. `failure()` informa o erro sem trazer dados |
| `ProjectModel(broad:budget:)` | Modelo (P1): `expand`, `collapse`, `refresh`, `markDirty`, `markDirtyPaths`, `mustScanSubdirs`, `signalLoss`, `takeRequests`, `apply`, `child`, `components`, `entries`, `status`, `close` |
| `ProjectBudget(capacity:)` | Orçamento do kqueue, um no app inteiro |
| `descriptorEffectiveLimit()`, `descriptorKqueueBudget(effectiveLimit:reserve:)` | Fórmula da seção 6.2, com a **reserva como parâmetro** (valores provisórios, C3) |

**Bytes, sem conversão (RB4).** Nomes e caminhos são `Data` nos dois sentidos, nunca `String`. Formatos empacotados (inteiros em little-endian):
- **nomes:** `u32` de tamanho + bytes, repetido;
- **entradas:** `u8` de tipo (0 pasta, 1 arquivo, 2 link, 3 outro) + `u64` de identificador + `u32` de tamanho + nome;
- **renomeações:** nomes em pares (antigo, novo).

**Grão grosso (ADR 0002).** Entradas, nomes das mudanças, componentes e lotes de caminhos de evento atravessam num `Data` só. Pedidos e mudanças por pasta são poucos por lote e atravessam como registros pequenos.

**Erros tipados, sem pânico:**
- `ModelFailure`: `Closed`, `UnknownFolder`, `NoSuchEntry`, `NotExpandable`, `Root`, `Malformed`;
- `ListFailureKind`: `PermissionDenied`, `NotFound`, `NotADirectory`, `VolumeUnavailable`, `Io`, `NotVerified`;
- `RootOpenFailure`.

Dados malformados vindos do Swift viram erro, nunca pânico.

**Ciclo de vida e cancelamento:**
- **Geração (T5):** resultados de projeto encerrado, de pasta que saiu do modelo, mais antigos que o aplicado ou já aplicados são descartados (`ProjectChanges.discarded`).
- **Encerramento:** `close()` devolve os observadores ao orçamento.
- **Sem conferência da raiz:** a listagem não roda (`NotVerified`). O resultado não é aplicável e a pasta continua "verificando", sem conclusão.
- **Raiz perdida:** com o volume fora, a pasta recebe `VolumeUnavailable`; com a raiz substituída ou não encontrada, recebe `NotFound`. Nunca a lista antiga, nunca uma lista vazia.
- **Chamada presa no sistema:** não é interrompida. Ela só ocupa a thread de quem chama, e o resultado atrasado é descartado pela geração. As listagens presas continuam como investigação separada (seção 7, item 6).

**Privacidade (§5.2):**
- os caminhos de `markDirtyPaths` só são comparados e descartados;
- nada é guardado, registrado ou contado por caminho;
- o executável final do Puga continua **sem nenhum símbolo de rede**.

**Ordem das travas:** modelo, depois orçamento; o orçamento nunca trava o modelo. Os objetos gerados são `@unchecked Sendable` no Swift, e a segurança entre threads é garantida pelas travas do Rust (ADR 0002).

## 2. Testes

| Bateria | Testes | Resultado |
| --- | --- | --- |
| `ffi/tests/project.rs` (Rust, as mesmas funções exportadas) | 6 | ok |
| `ffi/tests/run-project-boundary-tests.sh` (Swift → Rust → Swift, bindings gerados) | 30 verificações | ok nas 3 execuções |
| `ffi/tests/run-boundary-tests.sh` (fronteira anterior, B5.13) | 116 | ok, sem regressão |
| `scripts/build-app.sh` | — | o app compila com os bindings novos |
| `cargo test --workspace` | 20 baterias | ok (ver limitação 1) |
| `cargo clippy --workspace --all-targets` | — | sem avisos |
| Executável final do Puga | — | 0 símbolos de rede; 0 de `select`/`poll` |

O teste Swift confere:
- **bytes iguais aos do `readdir` do próprio Swift** (NFC, NFD de outro nome, emoji, CJK), sem passar por `String`;
- raiz recusada quando aberta por link;
- nada listado antes da conferência;
- raiz movida e acompanhada pela identidade, com a releitura partindo do descritor conferido;
- pasta substituída nunca aceita, e nada listado da pasta nova;
- erro de permissão com estado próprio;
- lote de eventos com o caminho de fora descartado;
- lote malformado dando erro tipado;
- pasta ampla além do orçamento ficando "não observada";
- recolher e encerrar devolvendo os observadores ao orçamento;
- resultados atrasados descartados;
- **listagens em threads de fundo** (`concurrentPerform`).

O teste Rust também cobre listagens em paralelo (16 pastas × 20 rodadas) enquanto a thread principal marca pastas.

**Tempos** (3 execuções; pasta com 10 mil arquivos):

| Operação | Tempo |
| --- | --- |
| Listar (thread de fundo) | 3,8–4,2 ms |
| Aplicar no modelo | 2,2–2,3 ms |
| Entradas empacotadas (279 KB) + decodificação no Swift | 1,2–1,4 ms |
| Lote de 5 mil caminhos de evento (metade de fora da raiz) | 1,45–1,52 ms |

O "aplicar" e o "entradas" são o custo de quem chama, fora da listagem. A thread em que o app vai chamá-los fica para a P3, sob o limite de 100 ms do RB3.

## 3. Correção feita nesta etapa

A conferência de "nenhum símbolo de rede no `liborka_ffi.a`", registrada em [`bloco-8-p1-a2-c3.md`](bloco-8-p1-a2-c3.md) e [`bloco-8-p1-nucleo.md`](bloco-8-p1-nucleo.md), **não valia**: o `nm` do Xcode não lê a biblioteca, compilada com LTO em bitcode, e o erro ficava escondido. A conferência válida é no executável final do Puga, que inclui o núcleo e a fronteira: 0 símbolos de rede e 0 de `select`/`poll`. Os dois relatórios foram corrigidos.

## 4. Limitações que permanecem

1. **Teste intermitente anterior a esta etapa:** `deteccao_so_olha_o_comeco` (bloco 4, `core/tests/indent.rs:47`) exige menos de 50 ms numa compilação de testes sem otimização e falhou 1 vez em 11 execuções do workspace, com a máquina carregada pelas baterias em paralelo. Não mexi nesse teste.
2. **Sem `callback_interface`:** o contrato é por chamadas de quem usa. Os avisos chegam pelos adaptadores (P4) e a interface consulta o modelo (P3). Se a P3 precisar que o núcleo avise a interface, o contrato ganha um callback, como a ADR 0002 prevê.
3. **Os tipos gerados ainda não têm a camada Swift fina** que a ADR 0002 exige: ela é da P3.
4. **Uma máquina**, macOS 26.7.3; macOS 15 não testado.
5. **Continuam de etapas anteriores:** SMB sem garantia; reserva de 265 e limite de 2.048 provisórios; investigação das listagens presas e da recuperação.
