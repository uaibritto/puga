# POC-4 — Tree-sitter e parsing incremental

- Status: ACTIVE
- Owner: Engenheiro de Linguagem (Agente 4)
- Branch: `claude/poc-4-syntax-3d46c8` (worktree próprio; o plano previa o nome `poc/4-syntax`)
- Base: `cbf60a0`
- Plano: `docs/engineering/plan-poc-4-5.md` v2, seção 2 (critérios C4.1–C4.9)
- Escopo de escrita: `poc/syntax/`, `docs/benchmarks/poc-4-*`, este arquivo
- Date: 2026-11-21
- Last completed step: estrutura do crate e primeira versão de parsing/destaque

## Completed

- Crate `poc/syntax` com `crop` 0.4.3 e Tree-sitter 0.27.2; gramáticas Rust, TypeScript (+ consultas do JavaScript), Markdown (bloco + inline) e Swift.
- Leitura do snapshot em pedaços (`parse_with_options`), sem cópia.
- Destaque limitado ao viewport (`QueryCursor::set_byte_range`), injeções combinadas (Rust/Swift/TS e inline dentro de Markdown).
- Worker em segundo plano com coalescência e cancelamento; estado de estilos da thread principal com deslocamento por edição.

## Pending

- Testes diferenciais (C4.5), sem "piscar" (C4.6), concorrência (C4.7).
- Harness de benchmark (C4.1–C4.4, C4.9).
- Auditoria das gramáticas (C4.8) e relatório.

## Modified files

- `poc/syntax/**`
- `coordination/tasks/POC-4.md`

## Validation

- Unit tests: NOT RUN
- Benchmarks: NOT RUN

## Known issues

- Compilar a consulta de destaque do Swift leva ~167 ms (uma vez por processo).

## Decisions

- `tree-sitter-highlight` não é usado: exige o texto inteiro contíguo (`&[u8]`) e faz parse do zero. O destaque usa `QueryCursor` direto sobre a árvore incremental, com a mesma regra de precedência.

## Next action

Escrever os testes diferenciais e de concorrência.
