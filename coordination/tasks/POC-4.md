# POC-4 — Tree-sitter e parsing incremental

- Status: ACTIVE — aguardando liberação para os benchmarks finais
- Owner: Engenheiro de Linguagem (Agente 4)
- Branch: `claude/poc-4-syntax-3d46c8` (worktree próprio; o plano previa o nome `poc/4-syntax`)
- Base: `cbf60a0`
- Plano: `docs/engineering/plan-poc-4-5.md` v2, seção 2 (critérios C4.1–C4.9)
- Escopo de escrita: `poc/syntax/`, `docs/benchmarks/poc-4-*`, este arquivo
- Date: 2026-11-21
- Last completed step: implementação, testes e medições exploratórias concluídos

## Completed

- Crate `poc/syntax` (`crop` 0.4.3, Tree-sitter 0.27.2; gramáticas Rust, TypeScript + consultas do JavaScript, Markdown bloco + inline, Swift).
- Leitura do snapshot em pedaços (`parse_with_options`), sem cópia; custo igual ao de um `&str` contíguo.
- Destaque limitado ao viewport (`QueryCursor::set_byte_range`), mesma precedência do `tree-sitter-highlight` 0.27.
- Injeções por trecho (uma árvore por bloco), recalculadas só nas regiões alteradas; `Tree::edit` preguiçoso nas árvores injetadas.
- Worker com coalescência, cancelamento com política anti-inanição, resultados versionados por revisão; thread principal só com canal + atômico (sem `Mutex`).
- Estado de estilos da thread principal: spans antigos deslocados pela edição até o resultado novo chegar.
- Testes: diferencial (C4.5, edições aleatórias + digitação realista), sem piscar (C4.6), concorrência e cancelamento (C4.7), nas quatro gramáticas (C4.9).
- Harness de benchmark (`cargo bench`) com C4.1–C4.4, pior caso, rolagem, formato de spans e ritmo de digitação.
- Auditoria das gramáticas levantada (licença, código C, tamanho, `build.rs`).

## Pending

- Benchmarks finais (com a PoC-5 parada), incluindo o documento de 100 MiB.
- Relatório `docs/benchmarks/poc-4-syntax.md` e resultados brutos.

## Modified files

- `poc/syntax/**`
- `coordination/tasks/POC-4.md`

## Validation

- `cargo test` (debug e release): PASS — 19 testes
- `cargo clippy --all-targets` (debug e release): sem avisos
- Benchmarks: exploratórios com documento grande de 10 MiB; finais NOT RUN

## Known issues

- Reparse incremental do Tree-sitter é O(itens no nível superior): ~2,5 ms em 1 MiB, ~45 ms em 10 MiB (Rust).
- Memória da árvore ≈ 37–44× o texto (Markdown com injeções ≈ 114×); 100 MiB de Rust projeta ~4 GB.
- Em código com erro, a árvore incremental pode diferir do parse do zero (recuperação de erro); converge quando o erro é corrigido.
- Abrir string sem par (Rust) e apagar delimitadores geram reparses de 50–300 ms em 1 MiB.
- Compilar a consulta de destaque do Swift custa ~170–200 ms (uma vez por processo).

## Decisions

- `tree-sitter-highlight` não é usado (exige texto contíguo e reparse do zero).
- Trechos inline do Markdown sempre parseados do zero (scanner externo diverge no incremental).
- Política de cancelamento padrão: só cancela após 8 ms de reparse e no máximo 2 vezes seguidas (cancelar sempre causa inanição).

## Next action

Aguardar a liberação do coordenador e rodar `cargo bench` (perfil release, documento grande de 100 MiB) com a PoC-5 parada; escrever o relatório.
