# Ownership Registry

Reservas ativas de escrita (`AGENT_COORDINATION.md` §16). Só reservas ativas; o histórico fica nos registros de cada tarefa. Atualizado pelo Engenheiro de Produto.

- **Protocolo ativado em:** 2026-11-21, para a execução paralela das PoCs 4 e 5 (D17; [plano v2](../docs/engineering/plan-poc-4-5.md), aprovado pelo fundador).
- **Base das branches:** `main` em `cbf60a0`.

| Escopo | Tarefa | Responsável | Branch / worktree | Estado | Adquirida em | Última confirmação |
| --- | --- | --- | --- | --- | --- | --- |
| `poc/lsp/`, `docs/benchmarks/poc-5-*`, `coordination/tasks/POC-5.md` (na branch) | POC-5 | Engenheiro de Linguagem (Agente 4); revisão: Engenheiro de Segurança (Agente 8) | `claude/poc-5-lsp-b07850`, worktree próprio | ACTIVE — pausada pelo fundador; manifesto não executado | 2026-11-21 | 2026-11-21 |
| `STATE.md`, `docs/engineering/`, `docs/decisions/`, `poc/README.md`, `.gitignore`, `coordination/ownership.md`, `coordination/events/` | Coordenação e integração | Engenheiro de Produto (Agente 1) | `main` (este checkout) | ACTIVE | 2026-11-21 | 2026-11-21 |

## Regras em vigor

- Leitura não exige reserva. Escrita só dentro do escopo reservado.
- As PoCs **não editam** `STATE.md`, ADRs, a avaliação de viabilidade, `poc/README.md` nem `.gitignore`. Necessidade disso → `SCOPE_CHANGE_REQUEST`.
- `poc/buffer/`, `poc/ffi/`, `poc/render/`: somente leitura (copiar trechos é permitido; editar, não).
- **Sem integração entre branches, sem alteração de ADR e sem consolidação de decisões** sem autorização explícita do fundador.
- **Sem instalar ferramentas** (incluindo `rust-analyzer`) sem autorização do fundador.
- Ao concluir, cada reserva passa a `READY_FOR_INTEGRATION`; a liberação acontece só depois da integração autorizada.
