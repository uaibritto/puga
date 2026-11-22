# Estado do projeto

Fotografia curta do que está decidido, do que está em andamento e do que bloqueia o próximo passo. Detalhes ficam nos documentos referenciados.

- **Atualizado em:** 2026-11-22
- **Responsável pela atualização:** Engenheiro Principal de Produto (mudanças sujeitas à aprovação do fundador, conforme `AGENT_COORDINATION.md` §9)
- **Fase:** 1 — Esqueleto. **Bloco 1 integrado em `main` (`cb4d4fc`). Bloco 2 concluído na branch `bloco-2-renderizacao`, ainda não integrado:** o app exibe o texto somente para leitura, em Core Text, com rolagem vertical e horizontal. O código em `poc/` continua descartável.

## Decisões aprovadas

| Decisão | Registro |
| --- | --- |
| Armazenamento de texto: rope com `crop`, encapsulada (D4) | [ADR 0001](docs/decisions/0001-text-storage.md) |
| Núcleo Rust no mesmo processo; fronteira UniFFI com dados empacotados; MPL-2.0 aceita só para o UniFFI sem modificações (D2, D6, D19) | [ADR 0002](docs/decisions/0002-rust-swift-boundary.md) |
| Renderização: Core Text com viewport próprio, **com requisitos obrigatórios R1–R6 e critérios de conclusão** (D5) | [ADR 0003](docs/decisions/0003-rendering.md) |
| Sintaxe: Tree-sitter incremental em segundo plano, bytes no núcleo, UTF-16 por linha visível, modos completo/janela/desligado e proteções de destaque (D7) | [ADR 0004](docs/decisions/0004-syntax-and-style-contract.md) |
| Confiança de workspace: raiz exata sem herança, identidade por volume + pasta + criação, modo restrito, permissão única "Permitir execução", expiração em 90 dias, confiança não é sandbox (D8) | [ADR 0005](docs/decisions/0005-workspace-trust.md) |
| Produto: diferencial e ordem de desempate (Privacidade > Desempenho > Nativo > Navegação), distribuição fora da Mac App Store, macOS 15+, escopo em marcos, servidores LSP só os já instalados, só licenças permissivas (D11–D15, D18) | [Avaliação de viabilidade, §5.1](docs/engineering/feasibility-review.md) |
| Desenho da renderização (R1–R5); R2: rolagem horizontal, sem quebra visual até a Fase 2 | [RENDERING.md](docs/engineering/RENDERING.md) |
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
| PoC-5 | Cliente LSP mínimo e confiança de workspace | P6 aprovada e consolidada na branch `claude/poc-5-lsp-b07850`, **não integrada**; D8 → ADR 0005; modelo de concorrência do cliente LSP pendente |

## Blocos de implementação

| Bloco | Conteúdo | Estado |
| --- | --- | --- |
| 1 | Núcleo de documento, fronteira UniFFI, app que abre e salva | Integrado em `main` (`cb4d4fc`) |
| 2 | Exibição somente leitura em Core Text (viewport, rolagem vertical e horizontal, linhas longas, acessibilidade básica) | **Concluído na branch `bloco-2-renderizacao`, não integrado.** Commits `4db8804` (RENDERING.md), `f544f23` e `641c26e` (E2, núcleo), `0684f1d` (E3, fronteira), `9094210` (E4, app). Testes: núcleo 3 + 14 + 7, fronteira 58 de 58, superfície de texto 42 de 42 em janela real; quadros a 60 Hz com p95 abaixo de 7 ms em 100 MiB e na linha de 100 mil caracteres; clippy sem avisos; nenhum símbolo de rede. **Verificação manual aprovada pelo fundador em 2026-11-22** |

## Requisitos obrigatórios em aberto (ADR 0003)

Situação depois do bloco 2: R1 e R2 estão implementados na exibição somente leitura (segmentação de linhas longas e rolagem horizontal). Os critérios que dependem de cursor, tecla e método de entrada, e R3 a R6, ficam para o bloco de edição. Todos são condição para concluir a superfície de texto.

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
| Revisão de segurança das gramáticas do ADR 0004 (fuzzing dos scanners, licenças). Fronteira e dependências do bloco 1: [auditadas](docs/engineering/bloco-1-auditoria.md) | Uso do Tree-sitter no produto | Engenheiro de Segurança |
| Ratificar os orçamentos de desempenho (D16) | Critérios de aceitação das fases | Engenheiro de Desempenho |
| Repetir as medições das PoCs no macOS 15 | Conclusão do ADR 0003 | Engenheiro de Desempenho |

## Próximo passo recomendado

Integrar o bloco 2 em `main` (depende de autorização) e, depois, o bloco de edição: cursor, seleção, digitação, desfazer e método de entrada, com R3–R6. A PoC-5 continua sem integração, e o modelo de concorrência do cliente LSP continua pendente. Nenhuma etapa posterior começa sem respeitar as dependências e os critérios acima.
