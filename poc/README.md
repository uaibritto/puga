# Provas de conceito

Código **descartável**. Nada aqui é código de produção, e nada daqui vira produção sem revisão (`docs/engineering/feasibility-review.md` §7).

Cada PoC responde a uma pergunta e termina com um relatório em `docs/benchmarks/`.

| Pasta | PoC | Pergunta | Relatório |
| --- | --- | --- | --- |
| `buffer/` | PoC-3 | Qual estrutura de armazenamento de texto usar no núcleo? | `docs/benchmarks/poc-3-buffer.md` |
| `ffi/` | PoC-2 | Como o Swift conversa com o núcleo Rust? | `docs/benchmarks/poc-2-ffi.md` |
| `render/` | PoC-1 | Core Text com viewport próprio ou TextKit 2? | `docs/benchmarks/poc-1-rendering.md` |
| `project/` | Bloco 8, P0 | Listar no Rust ou no Swift? Ordem do Finder, `NSOutlineView` com 100 mil linhas, FSEvents × kqueue por pasta | `docs/benchmarks/bloco-8-p0.md` |
| `project-p1/` | Bloco 8, P1 | Limites e consumo de descritores do Puga.app aberto pelo Finder; A2 × A3 para acompanhar a raiz | `docs/benchmarks/bloco-8-p1-medicoes.md` |
| `project-p7/` | Bloco 8, P7 | O que acontece com listagens presas num volume que de fato não responde; o que "Tentar de novo" precisa | `docs/benchmarks/bloco-8-p7-listagens-presas.md` |
| `project-p9/` | Bloco 8, P9 | O limite de descritores do app aberto pelo Finder: 256 recebido × 2.048 elevado no lançamento | `docs/benchmarks/bloco-8-p9-limite-descritores.md` |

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

## Executar a P1 do bloco 8 (primeira entrega)

```bash
poc/project-p1/fd/build.sh     # cópia de medição do Puga.app com a sonda de descritores
poc/project-p1/fd/run.sh       # abre o app pelo Finder e janelas; usa automação de teclado para salvar
poc/project-p1/root/run.sh     # A2 × A3 no APFS interno e em imagens APFS e exFAT temporárias
```

## Executar a P1 do bloco 8 (segunda entrega)

```bash
poc/project-p1/a2/run.sh 3     # A2 experimental e orçamento de descritores, 3 execuções
poc/project-p1/fd/run-c3.sh    # recuperação, painel Abrir, fechar documentos, 2.048, descritores altos
poc/project-p7/run.sh          # listagens presas: imagem com o diskimages-helper suspenso (SIGSTOP), ~2 min
poc/project-p9/run.sh          # baterias do projeto abertas pelo Finder (limite recebido e elevado), ~25 min
poc/project-p9/verificar-app.sh # o Puga.app final aberto pelo Finder: limite no log, projeto aberto, encerramento
```
