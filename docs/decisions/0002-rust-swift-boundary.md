# ADR 0002 — Fronteira Rust ↔ Swift: núcleo no mesmo processo, via UniFFI

- **Status:** ACEITA
- **Data:** 2026-11-21
- **Aprovação:** fundador (D2, D6 e D19)
- **Proposta por:** Engenheiro Principal de Produto, com base na PoC-2 (Engenheiro Rust)
- **Evidência:** [PoC-2 — relatório](../benchmarks/poc-2-ffi.md), [resultados brutos](../benchmarks/poc-2-ffi-raw-results.md)
- **Relacionada:** [ADR 0001](0001-text-storage.md) (armazenamento de texto)

## Contexto

A camada de apresentação (Swift, AppKit) precisa editar o documento e ler o que está visível a cada tecla e a cada quadro. Serviços de segundo plano (parser, LSP, busca) precisam notificar a interface a partir de outras threads.

O precedente mais próximo, o xi-editor, usava um núcleo em processo separado com comunicação assíncrona. Seu autor apontou essa fronteira como um dos principais erros do projeto. A PoC-2 comparou três mecanismos dentro do mesmo processo: C ABI manual, UniFFI e swift-bridge.

## Decisão

1. **O núcleo Rust roda no mesmo processo do app**, como biblioteca estática ligada ao executável (D2).
2. **O caminho crítico é síncrono.** Tecla → edição no Rust → leitura do viewport, na mesma iteração do run loop, sem fila assíncrona entre a tecla e o pixel.
3. **O mecanismo é o UniFFI** (D6). Os bindings Swift são gerados no build, nunca editados à mão.
4. **A licença MPL-2.0 é aceita para o UniFFI, usado sem modificações** (D19). Isso abre uma exceção pontual à regra de só usar licenças permissivas (D18). Qualquer outra dependência não permissiva continua exigindo aprovação do fundador.
5. **Regras do contrato da fronteira:**
   - **Dados de alto volume** (viewport, estilos, diagnósticos em lote) atravessam empacotados em bytes ou em vetores de primitivos. **Nunca** um registro UniFFI por item. Medido na PoC-2: 185 µs com registros versus 34 µs com bytes, para 150 linhas.
   - **APIs de grão grosso:** uma chamada por tecla ou por quadro, não por caractere ou linha.
   - **Eventos do núcleo para a interface** usam `callback_interface`. O lado Swift reencaminha para a `MainActor` antes de tocar na interface.
   - **Erros** atravessam como enums tipados (`throws` no Swift). Nenhum pânico atravessa a fronteira: o núcleo valida as entradas e o perfil release usa `panic = "abort"`.
   - **Nenhum tipo gerado pelo UniFFI aparece fora de uma camada Swift fina** de integração com o núcleo. O resto do app usa tipos Swift próprios, para que a troca de mecanismo fique localizada.

## Consequências

**Positivas**
- Uma tecla completa (editar, ler 60 linhas estilizadas, criar as `String`s) custou cerca de 28 µs com UniFFI e dados empacotados: cerca de 0,3% do orçamento de um quadro.
- Zero `unsafe` no código Rust da fronteira, contra 31 ocorrências no C ABI equivalente.
- Os bindings são gerados, sem risco de um cabeçalho divergir do Rust.
- Erros tipados e callbacks com `Sendable` funcionam com Swift 6 estrito.

**Negativas e riscos**
- Cerca de 30% mais lento que o C ABI nos viewports (8 µs de diferença). Aceitável dentro do orçamento; reavaliar se a PoC-1 mostrar que o quadro completo fica apertado.
- Os objetos UniFFI são compartilhados (`Arc`): o estado mutável fica atrás de um `Mutex`. O tipo gerado no Swift é `@unchecked Sendable`, então a segurança entre threads é garantida pelo Rust, não verificada pelo compilador Swift.
- Um passo de build a mais (geração dos bindings) e uma árvore de dependências de compilação grande. Avaliar `default-features = false` ao montar o workspace de produção.
- A licença MPL-2.0 exige publicar as alterações que fizermos nos arquivos do UniFFI. Regra: não modificar o UniFFI. Correções vão como contribuição ao projeto original.

**Pendências**
- Revisão de segurança da fronteira (Agente 8) antes do primeiro código de produção.
- Auditoria das dependências do UniFFI, incluindo as transitivas.
- Medir o quadro completo numa janela AppKit (PoC-1).

## Alternativas rejeitadas

| Alternativa | Motivo |
| --- | --- |
| Núcleo em processo separado (modelo xi) | Fronteira assíncrona no caminho crítico; precedente documentado de complexidade e de problemas de consistência. |
| C ABI manual | O mais rápido, mas com 31 usos de `unsafe` numa API mínima e risco de divergência do cabeçalho. Fica como alternativa caso o UniFFI se mostre inadequado, com cabeçalho gerado por `cbindgen`. |
| swift-bridge 0.1.59 | Sem slices, sem closures Swift → Rust, sensível a comentários no módulo de ponte, depende do `syn` 1. Maturidade insuficiente para a fronteira mais crítica do sistema. |
