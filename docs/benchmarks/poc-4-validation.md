# PoC-4 — Validação final (T1, T2, T4, T5, T6, T7)

Rodada fechada de validação, conforme o plano v2 aprovado pelo fundador, com duas correções:

- o T2 cobre só Rust, Markdown e Swift;
- os arquivos Swift não são truncados. Nenhum passou de 10 MiB, então nenhum foi excluído.

Este documento não altera:

- o relatório principal (`poc-4-syntax.md`);
- o parecer independente;
- os ADRs;
- o registro da tarefa.

Não houve mudança no mecanismo de destaque durante a rodada: `src/` está idêntico ao commit 7c3afc3. Nenhum problema encontrado foi corrigido; todos estão registrados aqui com evidência.

- **Máquina:** Mac mini M1, 8 GB, macOS 26.7.3, Rust 1.99.1.
- **Commit do harness:** 598e8b1.
- **Ordem executada:** T7 → T1 → T2 → T4 → T5 → T6, com 3 execuções de cada teste em processos separados. O T4 usou um processo por cenário.
- **Memória do sistema:**
  - início: pressão 1 (normal), swap 1.171 MB usados;
  - fim: pressão 2 (aviso), swap 1.855 MB usados de 3.072 MB.
  - Nenhuma execução foi interrompida. A pressão máxima amostrada foi 2.
- **Percentis:** posto mais próximo, índice = ⌈p·n⌉ − 1. O p50 exige n ≥ 5, o p95 exige n ≥ 20 e o p99 exige n ≥ 100. Abaixo disso, o relatório mostra "máx de n".
- **Onde estão os dados:**
  - séries brutas: `poc-4-validation-raw/`;
  - todas as tabelas calculadas: `poc-4-validation-raw/resumo-calculado.md`, gerado por `poc/syntax/validation/summarize.py`.

## Resumo

| Teste | Resultado | Pontos principais |
| --- | --- | --- |
| T7 — Correção estrita | ✅ Aprovado | 6.022 comparações e 0 divergência fora de região com erro (0 D, 0 I). 35 divergências de classe E (só dentro de erro). |
| T1 — Posições válidas | ⚠️ Parcial | Rust aprovado. Swift parcial (cauda em uma posição). Markdown e TypeScript reprovados em C4.2. Zero resultado destrutivo. |
| T2 — Arquivos reais | ⚠️ Parcial | 3 de 7 arquivos dentro do orçamento. Os 2 arquivos Swift dão 100% ERROR e custam 330–530 ms por tecla. |
| T4 — Memória | ⚠️ Limitação | Sem vazamento. O pico é 43× o texto em Rust e 160× em Markdown. Ao fechar, ficam retidos de 24% a 58% do pico. |
| T5 — Ritmo humano | ❌ Reprovado no critério literal | Em 1 MiB a maioria das teclas aparece em 2 quadros (p95 de 16,7 a 17,9 ms). Em 10 MiB, 4 a 9 quadros. |
| T5 — UTF-16 | ✅ Decidido | (a) e (b) são idênticas à referência. Recomendo (b) por simplicidade; o custo é equivalente. |
| T6 — Viewport (modelo) | ⚠️ Parcial | Desfazer: 0 quadro. Apagar uma quebra de linha e digitar no fim do viewport: 2 a 5 quadros com bytes sem estilo, contra o limite de 1. |

**Recomendação final: aprovada com limitações documentadas.** A justificativa está na última seção.

## T7 — Correção estrita (oráculo com regiões de erro)

**Método.** Em cada passo, o teste compara a árvore incremental com um parse do zero. Cada nó recebe uma classe:

- **E:** a divergência fica dentro de uma região com erro. A região é formada pelos nós ERROR e MISSING das duas árvores, ampliada para linhas inteiras.
- **I:** a divergência fica fora da região de erro, mas o destaque é idêntico.
- **D:** a divergência fica fora da região de erro e o destaque também diverge.

O oráculo tem um autoteste (`t7_oracle_detects_a_shifted_node`), que prova que ele detecta um nó deslocado. Arquivos: `t7-divergencias.csv` (uma linha por divergência, com local, evidência, impacto e classe) e `t7-resumo.txt`.

| Linguagem | Comparações | As duas árvores sem erro | E | I | D | Linhas redigitadas que convergiram |
| --- | --- | --- | --- | --- | --- | --- |
| Markdown | 1.139 | 393 | 27 | 0 | 0 | 29 |
| Rust | 1.521 | 242 | 0 | 0 | 0 | 37 |
| Swift | 1.464 | 496 | 7 | 0 | 0 | 35 |
| TypeScript | 1.898 | 491 | 1 | 0 | 0 | 34 |

- Das 35 divergências de classe E, 26 não mudam o destaque. As outras 9 mudam o destaque só dentro da região com erro.
- Todas as edições aleatórias produzem documento com erro. Por isso, o número de comparações com as duas árvores sem erro é informado à parte.
- **Critério** (nenhuma divergência D): **aprovado**.

## T1 — Edição em posições válidas (sintético 1 MiB, 4 linguagens)

**Método.** O teste redigita, no lugar, linhas balanceadas em 5 posições do documento (1%, 25%, 50%, 75% e 99%), em dois modos:

- **com pares:** o editor fecha `(`, `[`, `{` e aspas automaticamente;
- **sem pares:** cada caractere é digitado como está.

O texto final é idêntico ao original em 100% das linhas. Os números abaixo juntam as 3 execuções. A primeira edição depois de abrir fica fora dos percentis.

C4.2 é "edição → estilos". O orçamento é 8,3 ms:

- **aprovado:** p99 dentro do orçamento e nenhuma posição fora;
- **parcial:** p95 dentro do orçamento;
- **reprovado:** nenhum dos dois.

| Linguagem | Modo | p50 | p95 | p99 | n | Critério C4.2 |
| --- | --- | --- | --- | --- | --- | --- |
| Rust | com pares | 2,72 ms | 3,80 ms | 4,96 ms | 1.965 | ✅ Aprovado |
| Swift | com pares | 1,40 ms | 2,06 ms | 121,6 ms | 1.740 | ⚠️ Parcial (posição 75%) |
| Markdown | com pares | 6,47 ms | 13,51 ms | 18,37 ms | 1.275 | ❌ Reprovado |
| TypeScript | com pares | 1,78 ms | 106,6 ms | 315,6 ms | 2.043 | ❌ Reprovado |

- **TypeScript:** a cauda vem de linhas específicas. O p50 fica em 1,7–1,9 ms em todas as posições. O p95 fica em 2–6 ms nas posições 1%, 50% e 99%. Nas linhas redigitadas nas posições 25% e 75%, o p95 sobe para 315 ms e 107 ms, um custo próximo ao de um reparse quase completo do documento. O Swift mostra o mesmo padrão na posição 75% (p95 de 114 ms).
  - Isso não apareceu no benchmark final anterior, que usava outras posições.
  - Fica registrado como limitação com causa não investigada. A investigação seria otimização e está fora do escopo desta rodada.
- **Markdown:** o resultado confirma a reprovação já conhecida (p99 de 18 ms).
- **Thread principal por tecla:** p99 ≤ 6,3 µs nas 4 linguagens.
- **Resultados destrutivos:** nenhum. Nenhuma tecla zerou os spans do viewport nem derrubou mais de 50% dos bytes com estilo, em 14.442 teclas.

## T2 — Arquivos reais (Rust, Markdown, Swift)

O TypeScript ficou sem validação em código real, por decisão do fundador: a leitura de `node_modules` não foi autorizada.

**Edição → estilos (com pares, C4.2):**

| Arquivo | Tamanho | p50 | p95 | p99 | Critério C4.2 |
| --- | --- | --- | --- | --- | --- |
| libc/CHANGELOG.md | 93 KiB | 0,57 ms | 0,63 ms | 0,88 ms | ✅ |
| js-sys/lib.rs | 685 KiB | 0,55 ms | 0,65 ms | 0,78 ms | ✅ |
| windows-sys/Win32/Foundation/mod.rs | 749 KiB | 3,22 ms | 3,40 ms | 3,91 ms | ✅ |
| unicode-width/tables_test.rs | 1,31 MiB | 15,7 ms | 16,4 ms | 17,2 ms | ❌ |
| rust/releases.md | 909 KiB | 48,2 ms | 108,4 ms | 113,5 ms | ❌ |
| SwiftUI.swiftinterface | 1,90 MiB | 326 ms | 330 ms | 343 ms | ❌ |
| SwiftUICore.swiftinterface | 1,42 MiB | 528 ms | 533 ms | 543 ms | ❌ |

**Arquivos (C4.4):**

| Arquivo | Parse inicial | Árvore | Fator sobre o texto | Bytes em ERROR |
| --- | --- | --- | --- | --- |
| libc/CHANGELOG.md | 44 ms | 9,9 MiB | 108× | 0% |
| rust/releases.md | 479 ms | 80,4 MiB | 90× | 0% |
| js-sys/lib.rs | 31 ms | 12,5 MiB | 19× | 0,4% |
| unicode-width/tables_test.rs | 144 ms | 80,8 MiB | 62× | 0% |
| windows-sys/…/mod.rs | 37 ms | 12,6 MiB | 17× | 0% |
| SwiftUI.swiftinterface | 533 ms | 72,2 MiB | 38× | **100%** |
| SwiftUICore.swiftinterface | 712 ms | 58,6 MiB | 41× | **100%** |

**Por que os arquivos reprovados reprovam:**

- **Swift (`.swiftinterface`):** a gramática tree-sitter-swift 0.7.4 não reconhece esses arquivos. A raiz fica inteira dentro de ERROR, e cada tecla reparseia praticamente o arquivo todo.
  - O destaque não some: o teste não registrou nenhum resultado destrutivo novo.
  - O custo, porém, fica 40 a 60 vezes acima do orçamento.
  - Isso é uma limitação da gramática, não do mecanismo. O Swift sintético de 1 MiB passa.
- **tables_test.rs e releases.md:** o problema é a estrutura dos arquivos.
  - tables_test.rs tem 16 itens no nível superior, cada um com centenas de KiB.
  - releases.md tem 5 itens no nível superior.
  - Com tão poucos itens grandes, o reparse incremental não consegue reaproveitar subárvores pequenas, e a consulta cobre nós enormes.
  - Essa é a mesma família de casos do C4.3, os "documentos grandes".

**Outros resultados:**

- **Rolagem → estilos:** p95 ≤ 1,3 ms em todos os arquivos.
- **Thread principal por tecla:** p99 ≤ 9 µs.
- **Resultados destrutivos:**
  - js-sys/lib.rs, sem pares: 6 em 1.161 teclas (0,52%);
  - SwiftUICore, sem pares: 9 em 1.422 teclas (0,63%);
  - 0 em todos os outros casos.
  - Os dois arquivos com resultados destrutivos já tinham erro antes da edição: js-sys contém uma sintaxe de macro que a gramática não aceita, e SwiftUICore está 100% em ERROR.
- **Linhas redigitadas:** o texto foi restaurado em 100% das linhas. Nos arquivos válidos, a árvore voltou a ficar sem erro em 100% delas.

## T4 — Memória

**Método.** Um processo por cenário:

| Cenário | O que faz |
| --- | --- |
| A | Abrir |
| B | Abrir e editar 200 vezes |
| C | Reparse ao abrir um comentário e ao desfazer |
| D | Abrir, editar e fechar; chamar `malloc_zone_pressure_relief` e esperar 2 s |
| E | 5 ciclos de abrir, editar e fechar |

Documentos: Rust 1, 4 e 10 MiB e Markdown 1 MiB. Fontes de medição:

- **pico do kernel:** `phys_footprint` e `lifetime_max` via `proc_pid_rusage`;
- **amostragem a cada 1 ms:** complementar apenas;
- **alocações vivas do Tree-sitter:** alocador próprio que conta bytes, via `set_allocator`;
- **`malloc_zone_statistics`:** informativo apenas. Não é confiável no alocador xzone do macOS 26.

Valores conforme a tabela de `resumo-calculado.md`.

| Documento | Pico (A) | Pico (B) | Regime por tamanho de texto | Retido ao fechar (D) | Devolvido pela liberação | Vazamento (E) |
| --- | --- | --- | --- | --- | --- | --- |
| Rust 1 MiB | 43 MiB | 45 MiB | 43× | 26,1 MiB (58% do pico) | 0 | Nenhum |
| Rust 4 MiB | 171 MiB | 177 MiB | 43× | 56,1 MiB (32%) | 0 | Nenhum |
| Rust 10 MiB | 427 MiB | 453 MiB | 43× | 187 MiB (41%) | 0 | Nenhum |
| Markdown 1 MiB | 116 MiB | 160 MiB | 116× | 39,0 MiB (24%) | 0 | Nenhum |

**Distinções pedidas no plano v2:**

- **Pico:** o custo de memória do documento aberto. O regime é linear: ~43× o texto em Rust e ~116× em Markdown.
- **Memória retida de fato:** depois de fechar, as alocações vivas do Tree-sitter voltam a 0 MiB acima da base em todos os cenários e ciclos. **Não há vazamento.**
- **Memória presa no alocador:** o footprint fica de 24% a 58% acima do pico por 2 s depois do fechamento. Essa memória foi liberada pelo programa, mas o alocador do sistema não a devolveu.
  - Nos ciclos E de Rust 1 MiB e Markdown, ela é reutilizada no ciclo seguinte e o footprint volta para perto da base (cerca de 1 MiB).
  - Em Rust 4 e 10 MiB, o footprint depois do 3º ao 5º ciclo fica entre 134 e 468 MiB acima da base, mas as alocações vivas continuam em zero.
  - Ou seja, é retenção do alocador, não do Tree-sitter.
- **Memória devolvida:** `malloc_zone_pressure_relief` devolveu 0 bytes em todos os casos. Conforme o plano, isso não é tratado como garantia.
- **Critério** (retido ≤ 10% do pico após 2 s): **limitação**. Vazamento: **aprovado**.

## T5 — Ritmo humano (tecla → estilos visíveis no quadro)

**Método.**

- Quadros a cada 8,333 ms (120 Hz).
- Teclas em cadência fixa de 30 ms e de 100 ms.
- A latência vai do instante da tecla até o primeiro quadro que mostra a revisão.
- Por construção, o mínimo é 1 quadro, e um resultado pronto logo depois de um quadro espera o seguinte.
- O teste salva 1 em cada 5 quadros e compara cada um, depois da execução, com o destaque correto daquela revisão.

| Linguagem | Documento | Cadência | p50 | p95 | p99 | Teclas em ≤ 2 quadros | Critério (p95 ≤ 16,7, p99 ≤ 25 ms) |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Rust | 1 MiB | 100 ms | 16,7 ms | 17,6 ms | 18,2 ms | 94% | ❌ |
| Rust | 1 MiB | 30 ms | 11,9 ms | 16,7 ms | 18,9 ms | 98% | ❌ |
| Swift | 1 MiB | 100 ms | 16,5 ms | 17,2 ms | 18,4 ms | 96% | ❌ |
| Swift | 1 MiB | 30 ms | 10,7 ms | 16,8 ms | 34,6 ms | 97% | ❌ |
| TypeScript | 1 MiB | 100 ms | 16,6 ms | 17,9 ms | 18,5 ms | 91% | ❌ |
| TypeScript | 1 MiB | 30 ms | 10,8 ms | 16,9 ms | 29,8 ms | 97% | ❌ |
| Markdown | 1 MiB | 100 ms | 18,2 ms | 66,7 ms | 350 ms | 44% | ❌ |
| Markdown | 1 MiB | 30 ms | 14,5 ms | 65,8 ms | 182 ms | 78% | ❌ |
| Rust, TypeScript, Swift | 10 MiB | 30 e 100 ms | 34–84 ms | 50–129 ms | 92–285 ms | 0% | (medido, sem critério) |

**Leitura honesta:**

- Em Rust, Swift e TypeScript de 1 MiB, 91% a 98% das teclas aparecem em até 2 quadros. O p95 passa do limite de 16,7 ms por 0,1 a 1,2 ms. Essa diferença é o atraso de acordar a thread do quadro, não um quadro a mais. Mesmo assim, pelo critério literal, o resultado é reprovado.
- **Achado:** no ritmo humano, a maioria das teclas não aparece no primeiro quadro, embora o T1 meça p50 de 1,4 a 2,7 ms de edição → estilos com edições seguidas.
  - A latência pronta fica perto de 8 ms quando o worker fica ocioso entre teclas.
  - A causa não foi investigada, porque seria otimização. As hipóteses são: o worker acorda devagar, a CPU entra em estado de baixa frequência, ou a política anti-inanição, cujo tempo mínimo é 8 ms, adia o resultado.
- **Thread principal por tecla (C4.1 revisto, p99 ≤ 50 µs):**
  - Rust 1 MiB/100 ms, Swift 1 MiB/100 ms, Markdown 30 ms e Rust 10 MiB nas duas cadências cumprem (p99 de 29 a 48 µs).
  - TypeScript (98 a 106 µs), Swift 1 MiB/30 ms (64 µs), Rust 1 MiB/30 ms (66 µs) e Markdown 100 ms (56 µs) não cumprem.
  - Esse custo inclui o envio da edição ao worker com o worker ativo. Mesmo no pior caso, fica abaixo de 1,3% de um quadro.
- **Desatualização por quadro:**
  - Em 1 MiB, a média fica entre 0,00% e 0,61% dos bytes do viewport, com máximo de 36% em Swift a 30 ms.
  - Os quadros com algum byte sem estilo indevido vão de 0,5% a 8,6% em 1 MiB e de 4,5% a 30% em 10 MiB.
  - O custo de montar o quadro na thread principal tem p99 ≤ 23 µs.

### UTF-16: onde converter

O teste compara duas formas de montar o quadro completo, com 0, 1, 5 e 20 edições pendentes e 300 amostras por caso:

- **(a):** spans em UTF-16 absolutos, deslocados por edições convertidas para UTF-16;
- **(b):** deslocamento em bytes, depois conversão por linha visível.

Nas 4 linguagens, (a) e (b) produziram saídas idênticas entre si e iguais à referência lenta.

| Situação | (a) p99 | (b) p99 |
| --- | --- | --- |
| 0 edições pendentes | 38–45 µs | 38–46 µs |
| 5 edições pendentes | 45–53 µs | 44–52 µs |
| 20 edições pendentes | 53–106 µs | 57–120 µs |

A alternativa (a) também custa 0,3 µs por tecla para converter a edição e cerca de 6–7 µs no worker para converter o resultado.

**Decisão recomendada: (b), conversão por linha visível na thread principal.**

- O custo é equivalente.
- Não exige que o worker nem o log de edições conheçam UTF-16.
- Mantém um único sistema de coordenadas (bytes) no núcleo.
- Com até 5 edições pendentes, (b) fica em p99 ≤ 48 µs em Markdown e Rust. Em Swift (63 µs) e TypeScript (52 µs), passa um pouco do orçamento revisto de 50 µs.

## T6 — Atualização do viewport (modelo, não AppKit)

**O T6 usou um modelo de viewport de 60 linhas dentro do harness, não o AppKit.** Ele valida o mecanismo de atualização: o deslocamento dos estilos antigos, a aceitação só de revisões mais novas e a substituição. Não valida a renderização real.

Para cada quadro, o teste conta os bytes que têm estilo no destaque correto da revisão, mas aparecem sem estilo no quadro exibido. O intervalo é o número de quadros seguidos com algum byte nessa situação.

O critério vale para 1 MiB, nos eventos (a) e (c): no máximo 1 quadro.

| Evento | Rust 1 MiB | Swift 1 MiB | TypeScript 1 MiB | Markdown 1 MiB | Rust 10 MiB (medido) |
| --- | --- | --- | --- | --- | --- |
| (a) apagar uma quebra de linha | 2 quadros ❌ | 2 ❌ | 2 ❌ | 0 ✅ | 11 |
| (a) desfazer | 0 ✅ | 0 ✅ | 0 ✅ | 0 ✅ | 0 |
| (c) digitar no fim do viewport | 2 ❌ | 5 ❌ | 2 ❌ | 3 ❌ | 7 |
| (b) desfazer e rolar | 15 | 1 | 2 | — | 121 |
| (d) abrir um comentário | 2 | 1 | 2 | — | 13 |
| (d) abrir uma string | 0 | 6 | 0 | — | 10 |

**Leitura:**

- Ao desfazer, a tela nunca mostra bytes sem estilo.
- Ao apagar uma quebra de linha ou digitar no fim do viewport, as linhas que entram no viewport chegam sem estilo e ficam assim por 2 a 5 quadros (17 a 42 ms), até o worker responder.
  - O deslocamento dos estilos antigos não cobre texto que não estava no viewport.
  - Esse efeito não é "piscar", porque os estilos existentes não somem. É texto novo que aparece sem cor por alguns quadros.
- Nos gatilhos (d), abrir um comentário ou uma string, nenhum resultado foi destrutivo (0 em 240).
- O pior caso é o Rust de 10 MiB ao desfazer e rolar: 121 quadros, cerca de 1 s, porque o reparse completo de 10 MiB leva esse tempo.

## Tabela revista C4.1–C4.9

| Critério | Benchmark final | Depois da validação |
| --- | --- | --- |
| C4.1 Thread principal | ⚠️ Parcial | ⚠️ Parcial. Em edição sequencial, p99 ≤ 9 µs, inclusive em arquivos reais. No ritmo humano, p99 de 29 a 106 µs; TypeScript e as cadências de 30 ms passam dos 50 µs. |
| C4.2 Edição → estilos, 1 MiB | ⚠️ Parcial | ⚠️ Parcial. Rust passa no sintético e em 2 de 3 arquivos reais. Markdown reprova. TypeScript e Swift têm cauda de ~100–300 ms em linhas específicas. |
| C4.3 Documentos grandes | 📏 Medido | 📏 Medido, agravado. Arquivos reais com poucos itens grandes no nível superior (tables_test.rs, releases.md) passam do orçamento mesmo com menos de 1,4 MiB. |
| C4.4 Parse e memória | 📏 Medido | ⚠️ Limitação. ~43× em Rust, 90–160× em Markdown. Ao fechar, 24–58% do pico fica retido no alocador; não há vazamento. |
| C4.5 Correção | ✅ Aprovado | ✅ Aprovado. O oráculo estrito do T7 encontrou 0 divergência fora de região com erro. |
| C4.6 Sem piscar | ✅ Aprovado | ✅ Aprovado, com ressalva. Estilos existentes nunca somem. Texto novo que entra no viewport fica de 2 a 5 quadros sem cor (T6). |
| C4.7 Concorrência | ✅ Aprovado | ✅ Sem mudança (não retestado). |
| C4.8 Licenças e código C | ✅ Concluído | ✅ Sem mudança (não retestado). |
| C4.9 Cobertura | ⚠️ Parcial | ⚠️ Parcial. TypeScript sem validação em código real. A gramática Swift falha 100% em `.swiftinterface`. Markdown reprova no orçamento. |

## Três decisões para o fundador

1. **Limite de tamanho por orçamento de memória.** O pico é linear: ~43× o texto em Rust e ~160× em Markdown. Em uma máquina de 8 GB, proponho:
   - destaque incremental completo até 4 MiB em linguagens de código (pico de ~180 MiB) e até 1 MiB em Markdown (pico de ~160 MiB);
   - acima disso, destaque degradado: só o viewport, ou sem destaque;
   - um aviso ao usuário quando o destaque estiver degradado.

   Pelo critério de latência, o limite prático em Markdown é menor: o arquivo de 93 KiB passa e o de 909 KiB reprova.
2. **UTF-16:** converter na thread principal, por linha visível (alternativa b), mantendo bytes no núcleo.
3. **Política para resultados destrutivos e gramáticas que falham.** Em 0,5–0,6% das teclas de arquivos que já tinham erro, o destaque perde mais da metade do viewport. Em `.swiftinterface`, a gramática falha por inteiro. Proponho:
   - quando a fração de bytes em ERROR passar de um limiar (por exemplo 50%) ao abrir, desligar o destaque estrutural desse arquivo;
   - quando um resultado destrutivo aparecer em código que já tinha erro, manter os estilos anteriores e não aplicar o novo resultado.

   Nenhuma das duas medidas foi implementada.

## Limitações desta validação

- **TypeScript sem validação em código real** (decisão do fundador). Os resultados de TypeScript vêm só do corpus sintético, que mostrou cauda alta.
- **O T6 usa um modelo de viewport, não o AppKit.** A renderização real, o layout e a quebra de linha não foram medidos.
- **`malloc_zone_statistics` não é confiável** no xzone malloc do macOS 26. Os números de "obtido − em uso" aparecem só como informação. O critério de vazamento usa o alocador próprio do Tree-sitter.
- **SwiftUICore e SwiftUI `.swiftinterface` ficam 100% em ERROR.** O T2 de Swift mede o pior caso da gramática, não código Swift típico. Não houve Swift real de aplicação no corpus.
- **Uma máquina só** (M1, 8 GB), com swap já em uso no início.
- **Causas de cauda não investigadas,** porque investigar seria otimização, proibida nesta rodada:
  - as linhas específicas do TypeScript e do Swift no T1;
  - os ~8 ms até o resultado no ritmo humano do T5.

## Recomendação final

**Aprovada com limitações documentadas.**

**Por que não "não aprovada":** nenhum teste encontrou bloqueio concreto no mecanismo.

- A correção é estrita: 0 divergência fora de região com erro em 6.022 comparações.
- Não há vazamento.
- Estilos existentes nunca somem.
- A thread principal fica abaixo de 1,3% de um quadro, mesmo no pior caso.
- Os casos de falha têm causa identificada e uma saída que não exige trocar a arquitetura:
  - gramática que falha;
  - documentos grandes ou com poucos itens grandes no nível superior;
  - Markdown grande;
  - texto novo no viewport.

  Essa saída é o limite de tamanho, o desligamento por fração de ERROR e o destaque degradado.

**Por que não "aprovada para integração" sem ressalvas:** vários orçamentos aprovados reprovam.

- C4.2 reprova no Markdown e na cauda do TypeScript e do Swift.
- T5 fica em 2 quadros em vez de 1, e reprova pelo critério literal.
- T6 mostra 2 a 5 quadros sem cor em texto novo.
- T4 retém 24–58% do pico depois de fechar.
- O TypeScript não tem validação em código real.

A integração deve aceitar essas limitações explicitamente e adotar as três decisões acima antes do uso em produção.
