# Provas de conceito

Código **descartável**. Nada aqui é código de produção, e nada daqui vira produção sem revisão (`docs/engineering/feasibility-review.md` §7).

Cada PoC responde a uma pergunta e termina com um relatório em `docs/benchmarks/`.

| Pasta | PoC | Pergunta | Relatório |
| --- | --- | --- | --- |
| `buffer/` | PoC-3 | Qual estrutura de armazenamento de texto usar no núcleo? | `docs/benchmarks/poc-3-buffer.md` |
| `ffi/` | PoC-2 | Como o Swift conversa com o núcleo Rust? | `docs/benchmarks/poc-2-ffi.md` |
| `render/` | PoC-1 | Core Text com viewport próprio ou TextKit 2? | `docs/benchmarks/poc-1-rendering.md` |
| `project/` | Bloco 8, P0 | Listar no Rust ou no Swift? Ordem do Finder, `NSOutlineView` com 100 mil linhas, FSEvents × kqueue por pasta | `docs/benchmarks/bloco-8-p0.md` |

## Executar a PoC-3

```bash
cd poc/buffer
cargo test --release          # testes diferenciais das quatro implementações
cargo bench                   # benchmarks em 1 MiB e 100 MiB
ORKA_BENCH_SIZES_MIB=10 cargo bench
```

## Executar a PoC-2

```bash
poc/ffi/build-and-run.sh
```

## Executar a PoC-1

```bash
poc/render/build.sh --run    # abre janelas na tela durante as medições
```

## Executar a P0 do bloco 8

```bash
poc/project/run.sh /caminho/para/pasta-de-trabalho   # cria ~300 mil arquivos vazios; abre uma janela
```
