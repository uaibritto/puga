# PoC-4 — Implementação pós-validação

Processo: seção 23 de `AGENT_COORDINATION.md`. Ponto de partida: `fe816ce`. Não integrado em `main`.

## Ficha

- **Objetivo:** implementar e fazer funcionar juntos, no código da PoC:
  1. orçamento de memória com degradação progressiva;
  2. conversão UTF-16 na thread principal, linha a linha;
  3. proteções contra gramáticas com muitos erros e atualizações destrutivas.
- **Arquivos:** `poc/syntax/` (`src/policy.rs` novo; `worker.rs`, `styles.rs`, `syntax.rs`, `text.rs`; `tests/protections.rs` novo; `examples/error_fraction.rs` novo), este documento e `coordination/tasks/POC-4.md`.
- **Critérios de aceitação:**
  - os três itens implementados e cobertos por testes direcionados;
  - a suíte existente passa sem alteração de comportamento;
  - clippy limpo;
  - nenhuma mudança de ADR ou de arquitetura.
- **Orçamento:** 60–90 min.

## Decisões técnicas (reversíveis)

1. **Orçamento por documento de 192 MiB de pico estimado.** O pico é estimado como texto × fator do T4: 47× em código e 160× em Markdown. Isso leva o modo completo até ~4,1 MiB em código e ~1,2 MiB em Markdown.
2. **Markdown no modo completo só até 256 KiB, por latência.** No T2, o arquivo de 93 KiB passou e o de 909 KiB reprovou.
3. **Três modos:** completo, janela e desligado.
   - **Janela:** viewport ± 32 KiB, parse do zero a cada pedido, alinhado a início de linha (exceto em linha gigante). A memória fica proporcional à janela.
   - **Desligado:** acima de 128 MiB.
4. **Modo reavaliado a cada pedido, com histerese de 10%.** Colar pode cruzar o limite. Sair do modo completo descarta a árvore e devolve a memória.
5. **UTF-16 com a alternativa (b) do T5:** `StyleView::visible_lines_utf16` desloca em bytes e converte só as linhas visíveis. A saída são quádruplas `[linha, início16, comprimento16, estilo]`. Os buffers são reaproveitados entre quadros. O núcleo e o worker continuam em bytes.
6. **Gramática que não reconhece o arquivo:** se mais de 50% dos bytes ficarem **não reconhecidos** no primeiro parse, o destaque é desligado até reabrir o arquivo. Bytes não reconhecidos são os que estão dentro de ERROR e fora de qualquer nó nomeado. Erros da digitação não contam.
7. **Proteção por custo:** 5 reparses incrementais seguidos de ≥ 100 ms levam ao modo janela. O modo completo é tentado de novo depois de 2 s ocioso; o intervalo dobra a cada nova degradação, até 60 s.
8. **Proteção contra resultado destrutivo,** na thread principal. A proteção age quando um resultado:
   - vem de árvore com erro;
   - está no mesmo modo do resultado exibido;
   - deixaria o viewport com menos da metade dos bytes com estilo exibidos (mínimo de 64 bytes).

   Nesse caso, o resultado é trocado pelos estilos anteriores, deslocados até a revisão dele. A revisão avança. Depois de 3 proteções seguidas, o próximo resultado é aceito como vier.

## Resultado por critério

| Critério | Resultado | Evidência |
| --- | --- | --- |
| Orçamento e degradação | ✅ | `protections.rs`: a janela concorda com o modo completo em ≥ 98% dos bytes do viewport nas 4 linguagens. Colar acima do limite degrada; desfazer volta ao completo com destaque idêntico ao parse do zero. Acima do limite da janela, o destaque é desligado. Os testes unitários de `policy` cobrem limites, histerese e janela. |
| UTF-16 por linha | ✅ | Igual à referência lenta (`char::len_utf16`) com acentos, CJK e emoji, com 0 a 5 edições pendentes e depois do resultado novo. O teste unitário cobre pares substitutos. |
| Gramática com muitos erros | ✅ | Arquivo irreconhecível: destaque desligado e mantido assim até reabrir. Um erro de digitação ou abrir um comentário não desliga. A proteção por custo degrada, e volta ao completo depois de ocioso com destaque correto. |
| Resultado destrutivo | ✅ | Os estilos anteriores ficam, deslocados, e a revisão avança. A proteção não age em árvore sem erro, em perda menor que a metade, em mudança de modo nem em rolagem. Desiste depois de 3 proteções seguidas. |
| Comportamento existente | ✅ | `cargo test --release`: 36 testes, todos passam (diferencial, T7 estrito, sem piscar, concorrência e os novos). Clippy sem avisos. |

## Itens importantes

- **Correção da validação:** os `.swiftinterface` não estão "100% em ERROR".
  - A recuperação de erro embrulhou o arquivo inteiro num nó ERROR. A métrica do T2 contava esse embrulho como erro.
  - Os bytes realmente não reconhecidos são 9,1% no SwiftUI e 17,5% no SwiftUICore. Por isso a proteção 6 não desliga esses arquivos.
  - O problema real deles é custo: o embrulho impede o reaproveitamento incremental. A proteção 7 cobre isso.
  - Medição pontual (`examples/error_fraction.rs`, não é benchmark): um pedido no modo janela custa 20 ms no SwiftUI e 34 ms no SwiftUICore, contra 330–530 ms por tecla no modo completo.
  - O relatório de validação não foi alterado.
- **Markdown entre 256 KiB e ~1,2 MiB cai no modo janela,** cujo custo por pedido é um parse da janela (~64 KiB + viewport). Esse custo não foi medido. Os estilos antigos deslocados cobrem a espera.
- **O modo janela perde contexto fora da janela.** Um comentário de bloco ou uma string aberta antes da janela não é visto. É o preço do limite de memória.
- **O orçamento é por documento.** Com vários documentos grandes abertos, o total não é limitado. O orçamento global é melhoria.

## Melhorias registradas (não bloqueiam)

- Orçamento global entre documentos, ou pela memória livre do sistema.
- Reaproveitar a árvore da janela entre pedidos no mesmo trecho.
- Medir o custo do modo janela no Markdown e no T5 em 1 MiB, em uma rodada futura, se o fundador quiser.
- Investigar os ~8 ms até a cor aparecer no ritmo humano do T5 (fora do escopo).

## Decisões para o fundador

Nenhuma bloqueante. Os limites das decisões 1 a 8 são técnicos e reversíveis. Para revê-los basta trocar os valores de `HighlightBudget` e das constantes `GUARD_*`.

## Recomendação

**Pronta para integração, com as limitações documentadas.** Os três itens funcionam juntos, sem mudar a arquitetura aprovada (Tree-sitter sobre snapshot da rope, worker sem lock, estilos versionados) e sem regressão nos testes existentes. As limitações que continuam valendo:

- latência acima do orçamento em Markdown e nas caudas do TypeScript e do Swift;
- texto novo sem cor por 2 a 5 quadros;
- memória retida pelo alocador;
- TypeScript sem validação em código real.

Elas agora têm proteção ou degradação controlada, mas continuam documentadas. A integração em `main` depende de autorização.
