# Estado do projeto

Fotografia curta do que está decidido, do que está em andamento e do que bloqueia o próximo passo. Detalhes ficam nos documentos referenciados.

- **Atualizado em:** 2026-11-22
- **Responsável pela atualização:** Engenheiro Principal de Produto (mudanças sujeitas à aprovação do fundador, conforme `AGENT_COORDINATION.md` §9)
- **Fase:** 1 — Esqueleto. **Bloco 1 concluído na branch `bloco-1-esqueleto`, ainda não integrado em `main`:** núcleo (`core/`), fronteira (`ffi/`) e app (`app/`) que abre e salva arquivos sem exibir o texto. O código em `poc/` continua descartável.

## Decisões aprovadas

| Decisão | Registro |
| --- | --- |
| Armazenamento de texto: rope com `crop`, encapsulada (D4) | [ADR 0001](docs/decisions/0001-text-storage.md) |
| Núcleo Rust no mesmo processo; fronteira UniFFI com dados empacotados; MPL-2.0 aceita só para o UniFFI sem modificações (D2, D6, D19) | [ADR 0002](docs/decisions/0002-rust-swift-boundary.md) |
| Renderização: Core Text com viewport próprio, **com requisitos obrigatórios R1–R6 e critérios de conclusão** (D5) | [ADR 0003](docs/decisions/0003-rendering.md) |
| Sintaxe: Tree-sitter incremental em segundo plano, bytes no núcleo, UTF-16 por linha visível, modos completo/janela/desligado e proteções de destaque (D7) | [ADR 0004](docs/decisions/0004-syntax-and-style-contract.md) |
| Confiança de workspace: raiz exata sem herança, identidade por volume + pasta + criação, modo restrito, permissão única "Permitir execução", expiração em 90 dias, confiança não é sandbox (D8) | [ADR 0005](docs/decisions/0005-workspace-trust.md) |
| Produto: diferencial e ordem de desempate (Privacidade > Desempenho > Nativo > Navegação), distribuição fora da Mac App Store, macOS 15+, escopo em marcos, servidores LSP só os já instalados, só licenças permissivas (D11–D15, D18) | [Avaliação de viabilidade, §5.1](docs/engineering/feasibility-review.md) |
| Base técnica da Fase 1 (Passo 4 compacto): ADRs 0001–0005 e a sequência de fases da avaliação | [foundation.md](docs/engineering/foundation.md) |
| Plano de PoCs (D20) | [Avaliação de viabilidade, §7](docs/engineering/feasibility-review.md) |

Tabela completa de decisões (D1–D20): [avaliação de viabilidade, §4](docs/engineering/feasibility-review.md).

## Provas de conceito

| PoC | Pergunta | Estado |
| --- | --- | --- |
| PoC-3 | Estrutura de texto | Concluída → ADR 0001 |
| PoC-2 | Fronteira Rust/Swift | Concluída → ADR 0002 |
| PoC-1 | Renderização, método de entrada, acessibilidade | Concluída → ADR 0003 |
| PoC-4 | Tree-sitter incremental sobre snapshots | Concluída, integrada (`8f49d70`) e documentada → ADR 0004 |
| PoC-5 | Cliente LSP mínimo e confiança de workspace | **Em andamento, pausada** pelo fundador (branch `claude/poc-5-lsp-b07850`). Manifesto não executado |

## Requisitos obrigatórios em aberto (ADR 0003)

Nenhum deles é implementado na fase de descoberta. Todos são condição para concluir a superfície de texto na implementação.

| ID | Requisito | Critério |
| --- | --- | --- |
| R1 | Segmentação de linhas muito longas | Linha de 100 mil caracteres dentro do orçamento de R3 |
| R2 | Rolagem horizontal ou quebra visual de linha | Cursor e janela de candidatos sempre junto ao cursor visível |
| R3 | Renderização incremental | Tecla abaixo de 2 ms (p99) |
| R4 | Destaque preservado durante a composição | Sem perda de cor nem "piscar" |
| R5 | Segmentos e sublinhados do método de entrada | Conforme os atributos de `setMarkedText` |
| R6 | Acessibilidade preservada e validada | Bateria automática passando a cada mudança |

Critérios de conclusão adicionais: verificação no macOS 15, validação manual do VoiceOver, "pressione e segure" e conversão japonesa com teclado real.

## Pendências que bloqueiam etapas seguintes

| Pendência | Bloqueia | Responsável |
| --- | --- | --- |
| `RENDERING.md` (desenho de R1–R5 e escolha de R2) | Implementação da superfície de texto | Engenheiro de Renderização → aprovação do fundador |
| Revisão de segurança das gramáticas do ADR 0004 (fuzzing dos scanners, licenças). Fronteira e dependências do bloco 1: [auditadas](docs/engineering/bloco-1-auditoria.md) | Uso do Tree-sitter no produto | Engenheiro de Segurança |
| Ratificar os orçamentos de desempenho (D16) | Critérios de aceitação das fases | Engenheiro de Desempenho |
| Repetir as medições das PoCs no macOS 15 | Conclusão do ADR 0003 | Engenheiro de Desempenho |

## Próximo passo recomendado

Integração do bloco 1 em `main` (depende de autorização) e o bloco 2: `RENDERING.md` com o desenho de R1–R5 e a escolha de R2, antes de exibir o texto. A PoC-5 continua pausada. Nenhuma etapa posterior começa sem respeitar as dependências e os critérios acima.
