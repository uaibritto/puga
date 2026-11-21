# ADR 0001 — Armazenamento de texto: rope com `crop`

- **Status:** ACEITA
- **Data:** 2026-11-21
- **Aprovação:** fundador
- **Proposta por:** Engenheiro Principal de Produto, com base na PoC-3 (Engenheiro Rust + Engenheiro de Desempenho)
- **Evidência:** [PoC-3 — relatório](../benchmarks/poc-3-buffer.md), [resultados brutos](../benchmarks/poc-3-buffer-raw-results.md)
- **Substitui:** a decisão em aberto D4 de `docs/engineering/feasibility-review.md`

## Contexto

O núcleo precisa de uma estrutura de texto que:

- edite com latência bem abaixo de um quadro (8,3 ms), inclusive com múltiplos cursores;
- ofereça **snapshots imutáveis baratos**, para que parser, cliente LSP e busca leiam o documento em outras threads sem bloquear a digitação;
- converta posições entre bytes UTF-8 (Rust, Tree-sitter), linhas e UTF-16 (LSP, `NSString`);
- se comporte bem com documentos de 100 MiB num Mac de 8 GB.

A PoC-3 comparou `crop`, `ropey`, um piece table e um gap buffer nesses critérios.

## Decisão

1. O documento é armazenado em uma **rope**.
2. A implementação inicial é o crate **`crop`** (MIT; única dependência obrigatória `str_indices`, MIT OR Apache-2.0).
3. O `crop` fica **encapsulado** em um único módulo do núcleo. O resto do sistema usa apenas o tipo de documento do Orka. Nenhum outro módulo importa `crop`.
4. Snapshots do documento são clones da rope (O(1), estrutura compartilhada) e são o único meio de outras threads lerem o texto.

## Consequências

**Positivas**
- Todas as operações medidas ficaram abaixo de 1 ms em 100 MiB; a maioria, abaixo de 1 µs.
- O snapshot barato viabiliza parsing e LSP em segundo plano sem locks no caminho da digitação.
- A indexação por byte coincide com o Tree-sitter, sem camada de conversão.
- Versões antigas da rope compartilham estrutura, o que deve baratear o histórico de desfazer/refazer (a confirmar no design do núcleo).

**Negativas e riscos**
- O `crop` está na versão 0.x e tem um mantenedor principal. Mitigação: o encapsulamento do item 3. O `ropey` já foi validado pela PoC-3 como substituto.
- A rope tem overhead maior que um gap buffer para arquivos minúsculos. É irrelevante em termos absolutos (nanossegundos).

**Pendências que esta decisão não resolve**
- Leitura concorrente de snapshots sob edição contínua — PoC-4.
- Desenho do histórico de desfazer/refazer e das revisões — design do núcleo.
- Quebras de linha além de `\n` (CRLF, `\r` isolado) e movimento por grafema — design do núcleo.
- Auditoria formal das dependências pelo Engenheiro de Segurança antes do primeiro código de produção.

## Alternativas rejeitadas

| Alternativa | Motivo |
| --- | --- |
| `ropey` | Adequado, mas indexa por caractere, carrega 2× mais devagar e usa mais memória. Fica como substituto. |
| Piece table | Localizar posições é O(peças): 9,9 ms por tecla com 1.000 cursores. Corrigir exige uma árvore própria, equivalente a escrever uma rope. |
| Gap buffer | Snapshot é cópia integral (cerca de 40 ms em 100 MiB) e não há índice UTF-16. |
