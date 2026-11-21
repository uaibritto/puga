# PoC-2 — Fronteira Rust ↔ Swift

- **Agente:** Engenheiro Principal de Sistemas em Rust (2); revisão de segurança pendente (Agente 8)
- **Data:** 2026-11-21
- **Status:** CONCLUÍDA — recomendação aprovada pelo fundador em 2026-11-21 ([ADR 0002](../decisions/0002-rust-swift-boundary.md))
- **Decisões que dependem desta PoC:** D2 (núcleo no mesmo processo) e D6 (mecanismo da fronteira)
- **Código:** `poc/ffi/` (descartável). Reproduzir: `poc/ffi/build-and-run.sh`
- **Resultados brutos:** [poc-2-ffi-raw-results.md](poc-2-ffi-raw-results.md)

## Resumo

1. **D2 está confirmada.** Com o núcleo no mesmo processo, uma tecla completa leva cerca de 23 µs: editar, ler as 60 linhas visíveis com estilos e transformá-las em `String` no Swift. Isso é cerca de 0,3% do orçamento de um quadro (8,3 ms). A fronteira não é gargalo, desde que os dados atravessem em formato plano.
2. **O formato dos dados importa mais que a ferramenta.** No UniFFI, mandar cada span de estilo como registro custou 185 µs por viewport. Empacotar os mesmos dados em bytes reduziu para 34 µs, perto dos 26 µs do C ABI.
3. **Recomendação para D6: UniFFI, com contrato de dados empacotados para o caminho quente**, se o fundador aceitar a licença MPL-2.0 (D19). Se não aceitar: C ABI escrito à mão, com cabeçalho gerado e verificado no CI. O swift-bridge não é recomendado.

## 1. Pergunta

O custo de "aplicar uma edição e ler o viewport estilizado" a partir do Swift cabe no orçamento? Qual mecanismo oferece o melhor equilíbrio entre desempenho, segurança, manutenção e licença, compilando em Swift 6 com concorrência estrita?

## 2. O que foi feito

Um núcleo Rust comum (`poc/ffi/rust/core`), com a rope do ADR 0001 e um gerador sintético de estilos (palavras-chave, strings, comentários, números). O viewport sai em formato plano: um bloco de texto, os inícios de linha e um vetor de spans.

Três fronteiras sobre o mesmo núcleo, cada uma com um adaptador Swift que implementa o mesmo protocolo (`swift/Harness.swift`):

| Opção | Mecanismo | Licença |
| --- | --- | --- |
| A | C ABI escrito à mão (`extern "C"` + cabeçalho `.h` manual) | — (código próprio) |
| B | UniFFI 0.32.2, em duas variantes: registros (`Vec<StyleSpanRecord>`) e bytes empacotados (`Vec<u8>` → `Data`) | MPL-2.0 |
| C | swift-bridge 0.1.59 | MIT / Apache-2.0 |

O harness é compilado com `-swift-version 6` (concorrência estrita) e alvo macOS 15 (D15). Ele mede:

- custo fixo de uma chamada;
- inserir e apagar um caractere;
- **ciclo de uma tecla**: inserir, ler 60 linhas com estilos e criar uma `String` Swift por linha;
- viewport de 150 linhas (monitor 4K com fonte pequena) e rolagem;
- eventos enviados de uma thread do Rust para uma closure Swift (simula parser ou LSP notificando a interface).

Também verifica que edições inválidas (offset fora do documento, meio de um caractere, intervalo invertido) são rejeitadas sem derrubar o processo, nas três opções.

## 3. Resultados

Documento de 10 MiB, Mac mini M1. Mediana (p50) da execução 3; as três execuções concordaram dentro de ±10%, exceto onde indicado.

| Cenário | Rust puro (sem fronteira) | C ABI | UniFFI registros | UniFFI bytes | swift-bridge |
| --- | --- | --- | --- | --- | --- |
| Chamada trivial (média) | — | 1 ns | 16 ns | 14 ns | 1 ns |
| Inserir 1 caractere | — | 84 ns | 167 ns | 166 ns | 125 ns |
| **Tecla: inserir + viewport 60 linhas** | 9–17 µs¹ | **22,7 µs** | 93,3 µs | 27,6 µs | 25,0 µs |
| Viewport 150 linhas | 13–19 µs¹ | **25,7 µs** | 185,1 µs | 33,8 µs | 25,9 µs |
| Viewport 150 linhas (p99) | — | 29,0 µs | 209,5 µs | 40,0 µs | 33,0 µs |
| Evento Rust → Swift, outra thread | — | 83 ns | 417 ns | 458 ns | 83 ns |
| Criar documento de 10 MiB | — | 5,0 ms | 2,8 ms | 2,4 ms | 4,4 ms |

¹ Medido em processo separado; variou entre execuções, provavelmente por alternância entre núcleos de desempenho e de eficiência do M1, que o macOS não permite fixar.

**Como ler:** o "Rust puro" é o trabalho do núcleo sozinho. A diferença até a coluna C ABI (cerca de 10 µs) é quase toda o trabalho do Swift criando 150 `String`s, não a fronteira: o C ABI entrega ponteiros para a memória do Rust, sem cópia.

**Valores máximos.** Houve picos isolados de 1 a 14 ms em execuções diferentes, em opções diferentes, nunca no mesmo cenário duas vezes. É compatível com interrupções do sistema operacional, não com uma fronteira específica. A medição de jitter (variação de latência) com Instruments fica para a PoC-1, que mede o quadro real.

### Ergonomia, segurança e custo de manutenção

| Critério | C ABI | UniFFI | swift-bridge |
| --- | --- | --- | --- |
| Usos de `unsafe` no nosso código Rust | **31** | **0** | 1 |
| Linhas escritas à mão (Rust + cabeçalho + Swift) | 248 | 169 | 114 |
| Código gerado | 0 | 1.960 linhas | 1.760 linhas |
| Crates de runtime ligados ao binário² | 4 | 52 | 11 |
| Binário de teste (sem símbolos) | 487 KiB | 602 KiB | 543 KiB |
| Erros tipados no Swift | Manual (códigos) | Sim (`throws` com enum) | Parcial (só `Option`) |
| Swift → Rust com closures/objetos | Manual (`Unmanaged`) | Sim (`callback_interface`) | Só objeto opaco + `unsafe impl Send` |
| Compila em Swift 6 estrito sem avisos | Sim | Sim | Sim |
| Risco de divergência entre cabeçalho e Rust | Alto, se o cabeçalho for manual | Nenhum (gerado) | Nenhum (gerado) |

² Contagem do `cargo tree` incluindo macros procedurais, que só rodam na compilação. No UniFFI, a maior parte (serde, toml, cargo_metadata) é ferramenta de build, mas todas entram na auditoria de dependências.

## 4. Análise por opção

### A — C ABI escrito à mão
- **A favor:** o mais rápido, nenhuma dependência e controle total. Entrega ponteiros para a memória do Rust sem cópia.
- **Contra:** 31 usos de `unsafe` só nesta API mínima. O cabeçalho escrito à mão pode divergir do Rust sem nenhum erro de compilação — e uma divergência vira corrupção de memória. O Swift precisa liberar manualmente cada objeto (`defer destroy`) e gerenciar referências com `Unmanaged` nos callbacks. Erros viram códigos numéricos.
- **Mitigações, se escolhido:** gerar o cabeçalho com `cbindgen` (MPL-2.0, mas só ferramenta de build: o código gerado não leva a licença) e checar no CI; envolver tudo numa camada Swift fina que esconda ponteiros do resto do app.

### B — UniFFI
- **A favor:** zero `unsafe` no nosso código. Erros tipados viram `throws` no Swift; callbacks são protocolos Swift `Sendable`; tudo é gerado, sem risco de divergência. É mantido pela Mozilla e usado em produção nos componentes dos apps Firefox.
- **Contra:**
  - Cada registro é serializado num buffer e desserializado no Swift. Com um registro por span, isso custou 7× mais que o C ABI. Com bytes empacotados, a diferença cai para cerca de 30%, ou 8 µs por viewport.
  - Objetos são compartilhados (`Arc`) e só recebem `&self`, o que obriga a um `Mutex` por documento (custo medido: irrelevante). O tipo gerado no Swift é `@unchecked Sendable`: a segurança entre threads fica a cargo do `Mutex` no Rust, não do compilador Swift.
  - Exige um passo de build a mais (gerar os arquivos Swift) e traz uma árvore de dependências de compilação grande.
  - Licença MPL-2.0 (D19).

### C — swift-bridge
- **A favor:** desempenho igual ao do C ABI, licença permissiva e menos código escrito à mão.
- **Contra (todos encontrados nesta PoC, versão 0.1.59):**
  - não suporta slices `&[T]`;
  - não suporta closures Swift → Rust;
  - erros tipados exigem enums transparentes;
  - comentários de documentação `///` dentro do módulo de ponte quebram o build;
  - dois tipos no mesmo bloco tornam `&self` ambíguo.

  Ele depende do `syn` 1, uma versão antiga, ainda está em 0.1.x, e as mensagens de erro saem como pânico do `build.rs`. Para a fronteira mais importante do sistema, a maturidade é insuficiente.

## 5. Recomendação

**D2 — Aprovar:** núcleo Rust no mesmo processo, edição síncrona no caminho crítico. Os números deixam margem de mais de 300× no orçamento do quadro.

**D6 — Recomendado: UniFFI**, com três regras de contrato:

1. **Dados de alto volume** (viewport, estilos, diagnósticos em lote) atravessam empacotados em bytes ou em vetores de primitivos, **nunca** como um registro por item.
2. **APIs de grão grosso**: uma chamada por tecla ou por quadro, não por caractere ou por linha.
3. **Eventos do núcleo para a interface** usam `callback_interface`, e o lado Swift reencaminha para a `MainActor`.

Por que o UniFFI, mesmo sendo cerca de 30% mais lento que o C ABI no viewport: a diferença é de 8 µs num orçamento de 8.300 µs. Em troca, eliminamos os 31 usos de `unsafe` e o risco de divergência do cabeçalho. A hierarquia de decisão do `AGENT.md` coloca segurança e correção acima de desempenho, e o `AGENT.md` §2 exige justificativa para cada `unsafe`.

**Condição:** a recomendação depende de D19. Se o fundador **não** aceitar a MPL-2.0, a alternativa é o **C ABI** com cabeçalho gerado por `cbindgen`, checado no CI, mais uma camada Swift que esconda os ponteiros. O swift-bridge não é recomendado em nenhum dos casos.

**Sobre a MPL-2.0, para apoiar a decisão D19:** é uma licença copyleft *por arquivo*. Ela só obriga a publicar alterações feitas nos próprios arquivos do UniFFI. Usar o UniFFI sem modificá-lo não impõe nada ao código do Orka, seja ele fechado, MIT ou GPL. Os oito crates do próprio UniFFI (`uniffi`, `uniffi_core`, `uniffi_macros`, `uniffi_internal_macros`, `uniffi_meta`, `uniffi_pipeline`, `uniffi_bindgen`, `uniffi_udl`) seriam as únicas dependências não permissivas do projeto. Todas as dependências transitivas deles são permissivas. Parte deles é só de compilação (macros procedurais e o gerador). Ainda assim, com as features padrão o crate `uniffi` também puxa para o grafo da biblioteca crates como `cargo_metadata`, `tempfile` e `uniffi_pipeline`. O linker elimina o código não usado, mas eles são compilados e entram na auditoria. Desativar as features padrão (`default-features = false`) deve reduzir esse grafo; isso fica para o ADR, se D6 for UniFFI.

## 6. Limitações

- A PoC não usa uma janela nem um laço de eventos real (AppKit). Medimos a fronteira, não o quadro. O efeito sobre o quadro completo entra na PoC-1.
- O "Rust puro" foi medido num processo separado e variou bastante (9–17 µs). Os números das fronteiras foram estáveis entre as três execuções.
- O UniFFI suporta funções `async` entre Rust e Swift; isso não foi testado. Pelo desenho da D2, o caminho crítico é síncrono.
- O consumo no Swift (criar `String`) é uma aproximação. A PoC-1 vai consumir os dados com Core Text, possivelmente sem passar por `String`.
- Revisão de segurança da fronteira (Agente 8): pendente para a fronteira escolhida.

## 7. Próximos passos

1. O fundador decide D19 (MPL-2.0). Isso define D6.
2. ADR 0002: fronteira Rust/Swift, com as regras de contrato da seção 5.
3. A PoC-1 (renderização) usa a fronteira escolhida e mede o quadro completo, de ponta a ponta.
