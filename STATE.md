# Estado do projeto

Fotografia curta do que está decidido, do que está em andamento e do que bloqueia o próximo passo. Detalhes ficam nos documentos referenciados.

- **Atualizado em:** 2026-11-28
- **Nome:** o projeto passou a se chamar **Puga** (antes Orka) em 2026-11-24, antes do primeiro envio ao repositório remoto. Mudaram a identidade e a apresentação: nome exibido do app e do pacote (`Puga.app`, executável `Puga`), textos da interface e documentação ativa. Ficaram com o nome antigo, por compatibilidade: o identificador do pacote `dev.orka.Orka` (e os que derivam dele: pasta de recuperação `dev.orka.Orka/Recovery.noindex`, `dev.orka.document`, filas `dev.orka.*`), os crates e módulos `orka-core`/`orka-ffi`/`orka_ffi`, o formato das cópias de recuperação (`ORKAREC`, `.orkarec`), o prefixo dos temporários de salvamento, nomes técnicos dos testes (`ORKA_*`, pastas temporárias), os ADRs, a avaliação de viabilidade, as evidências em `docs/benchmarks`, o código de `poc/`, a PoC-5 e o histórico Git.
- **Responsável pela atualização:** Engenheiro Principal de Produto (mudanças sujeitas à aprovação do fundador, conforme `AGENT_COORDINATION.md` §9)
- **Fase:** 1 — Esqueleto. **Blocos 1 a 7 integrados em `main` (`cb4d4fc`, `691651d`, `7bdecc1`, `409ae70`, `691ad7d`, `357598a` e `7305ea7`):** o app abre, edita e salva texto numa superfície Core Text própria, com cursor, seleção, desfazer e refazer, método de entrada e acessibilidade; vários documentos em janelas e abas nativas, recuperação após falha, alteração externa, busca e substituição, e conveniências de edição (bloco 4); operações de linha (bloco 5); destaque de sintaxe para Rust (bloco 6); símbolos do documento (bloco 7). **Bloco 8, parte 1 (projeto: abrir pasta e explorador somente leitura), concluído na branch `bloco-8-projeto` em 2026-11-28, não integrado em `main`.** R1 e R3 pendentes; R4 aprovado no bloco 6; verificação no macOS 15 pendente. O código em `poc/` continua descartável.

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
| 2 | Exibição somente leitura em Core Text (viewport, rolagem vertical e horizontal, linhas longas, acessibilidade básica) | **Integrado em `main` (`691651d`).** Commits `4db8804` (RENDERING.md), `f544f23` e `641c26e` (E2, núcleo), `0684f1d` (E3, fronteira), `9094210` (E4, app). Testes: núcleo 3 + 14 + 7, fronteira 58 de 58, superfície de texto 42 de 42 em janela real; quadros a 60 Hz com p95 abaixo de 7 ms em 100 MiB e na linha de 100 mil caracteres; clippy sem avisos; nenhum símbolo de rede. **Verificação manual aprovada pelo fundador em 2026-11-22** |
| 3 | Edição: cursor, seleção, digitação, desfazer, renderização incremental (3a); método de entrada e acessibilidade da edição (3b) | **Integrado em `main` (`7bdecc1`), autorizado pelo fundador após a revisão de prontidão.** E1 `cc120fa` (núcleo de edição), E2 `bd6ddee` (fronteira), E3 `6d75e9c` (cursor, seleção, digitação, Salvar como), E4 `c083afe` (desfazer e refazer): aprovados. E5 `ef89b54` + `ee2bca1` (renderização incremental; camadas por linha dentro da mesma `NSView`, decisão do fundador compatível com o ADR 0003): **aprovado em 2026-11-23**, ver abaixo. E6 `be38866` (método de entrada e texto marcado, R5): **aprovado em 2026-11-23**, ver abaixo. E7 `4e8e1de` (acessibilidade, R6): **aprovado em 2026-11-23**, ver abaixo |
| 4 | Documentos e janelas (D1), recuperação após falha (D2), busca (D3), indentação (D4) | **Integrado em `main` (`409ae70`), autorizado pelo fundador após a revisão de prontidão e as correções documentais dela (`120d0a0`).** D1 `9d4892e` + `4997c3a` + `492dd00`: **aprovada em 2026-11-23**, ver abaixo. D2 `ced65db` (proteção do trabalho): **aprovada em 2026-11-23**, ver abaixo. D3 `7333e51` + `e2a7b63` (busca e substituição, sem expressões regulares): **aprovada em 2026-11-23**, ver abaixo. D4 `f84306b` + `dd8c0e7` + `69df5c2` (conveniências de edição): **aprovada em 2026-11-24**, ver abaixo. **Decisão do fundador (2026-11-23):** com várias linhas selecionadas, Tab indenta e ⇧Tab desindenta todas as linhas abrangidas pela seleção, cada operação numa única unidade de desfazer, e a seleção continua abrangendo as linhas depois da operação (muda o comportamento do E3 para seleções de várias linhas) |
| 5 | Operações de linha (L1): mover para cima e para baixo, duplicar e apagar as linhas da seleção | **Integrado em `main` (`691ad7d`), autorizado pelo fundador após o relatório de encerramento do bloco.** L1 `4575c11`: **aprovada em 2026-11-24**; correções da L1 `2cd4ed3` (privacidade do "Colar" e Enter em documentos grandes): **aprovadas em 2026-11-24**; ver abaixo |
| 6 | Destaque de sintaxe para Rust (ADR 0004): S1 núcleo e fronteira; S2 integração visual com Core Text e R4 | **Em andamento na branch `bloco-6-sintaxe`, aprovado pelo fundador em 2026-11-24** com as dependências `tree-sitter` 0.27.2 e `tree-sitter-rust` 0.24.2 (cache local, sem download). **Integrado em `main` (`357598a`), autorizado pelo fundador em 2026-11-25.** Encerrado pelo fundador em 2026-11-25. S1 `628417c`, complemento do S1 `a8bbfc3`, S2 `3f76cea` + `f4c7bba`: aprovados; validação manual aprovada (aparências, composição, arquivo grande); paleta aceita provisoriamente. Ver abaixo |
| 7 | Símbolos do documento (Rust): Editar > Símbolos do documento… (⌃6) | **Integrado em `main` (`7305ea7`), autorizado pelo fundador em 2026-11-25.** N1 `05ebd7f`, N2 `05e4281`, N3 `5cba3c1`, N4 `71d2642`. Ver abaixo |
| 8 | Projeto, parte 1: abrir pasta e explorador somente leitura | **Parte 1 concluída na branch `bloco-8-projeto` (fundador, 2026-11-28), não integrada em `main`.** ADR 0006 aceito (2026-11-25), com o fechamento na seção 13. P0–P9 e passos de conclusão 1–7 (`c2f69c7` … `431fcaf`, mais o commit do fechamento). Validação manual: M1, M3, M4 e M5 aprovados; **M2 e M6 não validados** (sem reprovação nem defeito confirmado). Riscos de ambiente aceitos: macOS 15 não validado, SMB sem garantia e RB4 em rede pendente, medições numa máquina só. Ver abaixo |

### Bloco 3, E5: registro da aprovação (2026-11-23)

- **Validação manual:** aprovada pelo fundador.
- **Problemas identificados:** nenhum.
- **Cobertura manual:** parcial; não foi confirmado que todos os cenários do roteiro foram reproduzidos.
- **Testes automatizados:** aprovados. Núcleo 37, fronteira 77, superfície de texto 42, edição 96 (inclui tela = desenho de referência pixel a pixel em 11 cenas, tolerância de 1 nível); clippy sem avisos; nenhum símbolo de rede.
- **R3: pendente.** A aprovação do E5 não conclui o R3. Medido no Mac de referência (Mac mini M1, 8 GB), tecla → desenho com envio ao servidor de janelas, p99: 3,93 ms (1 MiB), 3,94 ms (100 MiB), 7,42 ms (linha de 100 mil caracteres, fim), 7,20 ms (meio). A meta original, **p99 abaixo de 2 ms**, não foi atingida e o critério de aceitação não foi alterado.

### Bloco 3, E6: registro da aprovação (2026-11-23)

- **Validação manual:** aprovada pelo fundador, sem problemas identificados.
- **Cobertura manual:** parcial.
- **Testes automatizados:** aprovados. Edição 126 (30 do E6: sequência japonesa com segmentos, seleção, cancelamento, tecla morta, pressão prolongada, intervalos de substituição, comandos, salvar, linha longa rolada, desenho só com os sublinhados a mais); núcleo 37, fronteira 77, superfície de texto 42; clippy sem avisos; nenhum símbolo de rede.
- **R5:** implementado e aprovado na validação do E6. **R4 não concluído:** o app ainda não tem destaque de sintaxe.

### Bloco 3, E7: registro da aprovação (2026-11-23)

- **Validação manual com o VoiceOver:** aprovada pelo fundador.
- **Testes automatizados:** aprovados. Bateria de acessibilidade 45 (sucessora da PoC-1: AX, NAV, SEL, LL, 100 MiB e método de entrada, pela API de acessibilidade do sistema; `app/tests/run-accessibility-tests.sh`); núcleo 37, fronteira 77, superfície de texto 42, edição 126; clippy sem avisos; nenhum símbolo de rede.
- **R6:** implementado e aprovado na validação do E7. O `AXValue` continua só com o texto visível (decisão do bloco 2). As notificações usam chaves do NSTextView e do WebKit sem constante pública no AppKit.
- **Linha longa:** retângulo do cursor por acessibilidade em 1,8 a 2,0 ms com o cursor posicionado; a primeira consulta num trecho ainda não medido leva cerca de 110 ms. **R1 continua pendente.**

### Bloco 4, D1: registro da aprovação (2026-11-23)

- **Escopo:** um documento independente por janela, com o próprio histórico de edição; abas nativas do macOS; Novo, Abrir, Abrir recente, Salvar como; abrir pelo Finder, pelo Dock e arrastando; fechar e sair perguntando documento a documento.
- **Validação manual:** aprovada pelo fundador. O problema encontrado (arrastar para o ícone do Dock não abria o arquivo) foi corrigido em `4997c3a` (o build recriava a pasta do app e quebrava o ícone fixado no Dock) e `492dd00` (tipos de código declarados um a um e extensões sem tipo de texto declaradas pela extensão) e confirmado pelo fundador.
- **Testes automatizados:** aprovados. Núcleo 41, fronteira 80, superfície de texto 42, edição 126, acessibilidade 45, documentos 40 (`app/tests/run-documents-tests.sh`); clippy sem avisos; nenhum símbolo de rede.
- **Digitação (p99):** 4,00 ms (1 MiB), 4,10 ms (100 MiB), 7,6–7,7 ms (linha de 100 mil caracteres), na faixa já medida; a D1 não muda o caminho da digitação. R1 e R3 continuam pendentes.
- **Limitações conhecidas:** abrir como aba ou janela segue a preferência do sistema, e não há item "Nova aba" (só o "+"); fechar a última janela encerra o app (bloco 1); as janelas não são restauradas ao reabrir o app; hard links por caminhos diferentes não são reconhecidos como o mesmo arquivo (a verificação ao salvar impede sobrescrever); um "Sem título" desfeito até ficar vazio conta como intocado e pode ser reaproveitado; arquivos que começam com ponto (como `.gitignore`) podem não aparecer no Dock e no "Abrir com" (abrem por ⌘O e arrastando para a janela); vídeos `.ts` também mostram o Puga no "Abrir com", como alternativa; o menu Abrir recente foi testado automaticamente com lista simulada.

### Bloco 4, D2: registro da aprovação (2026-11-23)

- **Decisões do fundador:** sair continua perguntando documento a documento (a recuperação não substitui isso); depois de uma falha, cada documento recuperado reabre na própria janela, marcado como alterado, com a faixa "Recuperado após falha" e as ações "Manter" e "Descartar"; a cópia é gravada 2 s depois da última alteração e, em digitação contínua, pelo menos a cada 30 s.
- **Escopo:** cópia de recuperação (com e sem título) numa pasta privada (`Application Support/dev.orka.Orka/Recovery.noindex`, 0700, arquivos 0600, fora do Time Machine, sem rede), gravada em segundo plano a partir de uma cópia instantânea, com troca atômica; leitura validada (cópias danificadas vão para "Danificadas"); alteração externa: recarrega sem edições locais, oferece "Recarregar" e "Manter minha versão" com edições.
- **Validação manual:** aprovada pelo fundador, sem problemas identificados.
- **Testes automatizados:** aprovados. Núcleo 49, fronteira 86, superfície de texto 42, edição 126, acessibilidade 45, documentos 40, proteção do trabalho 51 (`app/tests/run-recovery-tests.sh`, com `kill -9` real de um processo filho, inclusive durante a recuperação); clippy sem avisos; nenhum símbolo de rede.
- **Digitação (p99, com a cópia ligada):** 3,95 ms (1 MiB), 3,96 ms (100 MiB), 7,29–7,56 ms (linha de 100 mil caracteres); com cópias de 100 MiB gravadas a cada 1 s durante a medição, 3,59 ms. R1 e R3 continuam pendentes.
- **Limitações conhecidas:** o histórico de desfazer não é recuperado nem mantido ao recarregar; texto em composição só entra na cópia depois de confirmado; perda máxima de cerca de 2 s (pausa) ou 30 s (digitação contínua); cópias sem criptografia própria (permissões e FileVault); o hash detecta dano acidental, não adulteração; a verificação de alteração externa relê o arquivo inteiro na thread principal quando identidade e tamanho não mudam; volumes sem eventos do sistema dependem da verificação ao voltar ao app; um documento sem alterações cujo arquivo foi apagado fecha sem perguntar; "Danificadas" fica até remoção manual; "Manter minha versão" com o disco fora de UTF-8 cai em "Salvar como".

### Bloco 4, D3: registro da aprovação (2026-11-23)

- **Escopo:** busca literal no núcleo Rust, sobre uma cópia instantânea, em segundo plano (sem expressões regulares: a dependência `regex` não foi autorizada); diferenciar maiúsculas e palavra inteira; barra acima do texto com ⌘F, ⌥⌘F, ⌘G, ⇧⌘G e ⌘E; destaque numa camada própria, só na revisão da busca; "Substituir" e "Substituir tudo" (uma única unidade de desfazer).
- **Validação manual:** a primeira rodada encontrou um defeito: com ⌥⌘F, o campo "Substituir por" ficava invisível e a barra cobria o texto (a barra era posta pelo `findBarView` do `NSScrollView`, que não relia a altura). Corrigido em `e2a7b63` (barra no layout da janela) e aprovado pelo fundador na segunda rodada, sem problemas identificados.
- **Testes automatizados:** aprovados. Núcleo 57 (3 mil buscas aleatórias iguais à busca de referência), fronteira 92, superfície de texto 42, edição 132 (destaque = desenho de referência em 5 cenas), acessibilidade 45, documentos 40, proteção do trabalho 51, busca 38 (`app/tests/run-search-tests.sh`, inclusive geometria da barra e controles de verdade); clippy sem avisos; nenhum símbolo de rede.
- **Medições:** 100 MiB com 1,28 milhão de ocorrências: primeira ocorrência abaixo de 1 ms; contagem total de 72–78 ms (diferenciando maiúsculas) e 240–247 ms (sem diferenciar); 10 MiB com 953 mil ocorrências: "Substituir tudo" em 158 ms e ⌘Z em 4 ms. Digitação com buscas completas de 100 MiB em paralelo, p99: 3,94 ms (1 MiB), 2,73 ms (100 MiB), 7,57–8,79 ms (linha de 100 mil caracteres; a versão da D2 medida alternadamente dá 7,38–9,08 ms na mesma máquina). R1 e R3 continuam pendentes.
- **Limitações conhecidas:** sem expressões regulares; sem normalização Unicode nem dobra completa (ß não encontra "ss"); até 1 milhão de ocorrências guardadas para destaque e navegação; o destaque some durante a digitação e volta 0,15 s depois; "Substituir tudo" roda na thread principal; a última busca fica só na memória; na aparência escura, a borda fracionária de uma seleção difere em até 3 níveis da referência de pixels (anterior à D3, não corrigido).

### Bloco 4, D4: registro da aprovação (2026-11-24)

- **Escopo:** Enter com indentação automática; Tab e ⇧Tab em bloco (decisão do fundador acima); detecção de tabs ou espaços e da largura por amostragem; ⌘L (ir para a linha); linha, coluna e tamanho da seleção na barra de estado, contados por caractere.
- **Regras do Enter (pedido do fundador na validação, muda o critério original "repete exatamente a indentação" para linhas que abrem ou fecham bloco):** repete a indentação da linha até o cursor; depois de `{`, `[` ou `(`, um nível a mais no estilo detectado (sem indentação no arquivo, um tab); entre o par na mesma linha, o fechamento desce no nível de antes e o cursor fica na linha do meio; fechamento depois do cursor com texto antes dele desce um nível para fora; digitar `}`, `]` ou `)` numa linha só com indentação tira um nível. Cada operação é uma unidade de desfazer. O Puga não insere o fechamento sozinho.
- **Tab sem seleção, ou com seleção dentro de uma linha:** continua como no E3 (insere um tab), sem decisão do fundador sobre usar o estilo detectado.
- **Validação manual:** a primeira rodada encontrou um defeito: o primeiro clique numa janela inativa não movia o cursor (`acceptsFirstMouse`), e o Enter quebrava a linha errada. Corrigido em `dd8c0e7`. A segunda rodada pediu as regras das chaves, implementadas em `69df5c2`. Aprovada pelo fundador na terceira rodada.
- **Testes automatizados:** aprovados. Núcleo 65, fronteira 97, superfície de texto 42, edição 132, acessibilidade 45, documentos 40, proteção do trabalho 51, busca 38, conveniências 67 (`app/tests/run-conveniences-tests.sh`, inclusive pelo caminho real da janela: clique e teclas como eventos, com a janela inativa); clippy sem avisos.
- **Digitação (p99):** 3,99 ms (1 MiB), 3,81 ms (100 MiB), 7,31–7,39 ms (linha de 100 mil caracteres). R1 e R3 continuam pendentes.
- **Limitações conhecidas:** a detecção olha só o começo do arquivo; as regras de chaves não conhecem a linguagem (uma chave dentro de texto ou comentário também conta); a posição na barra de estado é dada em bytes além de 4 MiB até o cursor, e seleções acima de 4 MiB são contadas em bytes; ⌥Return não faz nada na área de texto (anterior à D4, não corrigido).

### Bloco 4: integração em `main` (2026-11-24)

- **Revisão de prontidão:** veredito "pronto com ressalvas", sem bloqueios. Correções documentais em `120d0a0` (data deste arquivo, camada de destaque da busca no `RENDERING.md`, nota sobre o histórico abaixo).
- **Integração:** merge `--no-ff` `409ae70`, com os 15 commits da branch preservados.
- **Pendência mantida da revisão:** a validação manual do VoiceOver nos elementos novos do bloco 4 (barra de busca, faixa de aviso, posição na barra de estado) **continua pendente**; a bateria de acessibilidade cobre a superfície de texto.

### Bloco 5, L1: operações de linha (aprovada em 2026-11-24)

- **Validação manual:** aprovada pelo fundador.
- **Escopo:** Editar > Linhas: "Mover linha para cima" (⌥⌘[), "Mover linha para baixo" (⌥⌘]), "Duplicar linha" (⌘D) e "Apagar linha" (⇧⌘K), com os atalhos do Xcode (⇧⌘K: convenção de editores de código). Agem sobre as linhas abrangidas pela seleção, como o Tab em bloco; lógica no núcleo (`core/src/lines.rs`), sem dependência nova nem mudança de arquitetura.
- **Regras:** cada operação é uma única unidade de desfazer, e refazer volta à seleção de depois dela; o terminador de cada linha (`\n` ou `\r\n`) fica no lugar, então um arquivo CRLF continua CRLF e a última linha continua sem quebra se não tinha; a linha vazia final não entra num bloco de várias linhas (mover ou apagar não tira a quebra final); a seleção acompanha as linhas, na mesma coluna; duplicar seleciona a cópia; apagar deixa o cursor na mesma coluna da linha que ocupa o lugar; sem para onde mover, nada muda (aviso sonoro).
- **Testes automatizados:** núcleo 70 (5 novos), linhas 21 (nova bateria, `app/tests/run-lines-tests.sh`, pelos itens do menu numa janela de verdade); fronteira 97, superfície de texto 42, acessibilidade 45, documentos 40, proteção do trabalho 51, busca 38, conveniências 67; clippy sem avisos; nenhum símbolo de rede. Edição: 129 de 132 — as 3 cenas de pixels com seleção (R3 seleção em várias linhas, D3 destaque sob a seleção, D3 ocorrência que atravessa a quebra de linha) diferem em 3 a 4 níveis, **também com o código de `main`**, depois que um segundo monitor 4K (50 Hz) mudou o tamanho da janela de teste: é a discrepância da borda fracionária da seleção já registrada na D3, agora visível na aparência clara; o critério de 1 nível não foi alterado.
- **Medições:** núcleo em 100 MiB: cada operação em 0,01–0,03 ms; no app, com o desenho: mover 0,8 ms, duplicar 1,9 ms, apagar 2,0 ms (a primeira operação depois de um salto inclui a composição do primeiro quadro). Digitação, p99, medida alternadamente com `main` no mesmo ambiente: equivalente (4,1–4,4 ms em 1 e 100 MiB; 7,7–7,9 ms na linha de 100 mil caracteres). R1 e R3 continuam pendentes.
- **Gargalo encontrado (corrigido depois, ver "Bloco 5: correções da L1"):** `EditorDocument.newline` (CRLF ou LF) percorre o documento inteiro a cada consulta: 86–92 ms em 100 MiB. O Enter a consulta a cada tecla desde o E3: **Enter em 100 MiB leva cerca de 160 ms**. O duplicar da L1 não a usa (a quebra vem das linhas vizinhas).
- **Problema de privacidade encontrado (anterior, E3; corrigido depois, ver abaixo):** a validação do item "Colar" do menu lê o conteúdo da área de transferência (`pasteboard.string(forType:)`) ao abrir o menu Editar, e não só ao colar.

### Bloco 5: correções da L1 (2026-11-24, autorizadas e aprovadas pelo fundador)

- **Validação manual:** aprovada pelo fundador (funcional: "Colar" com e sem texto, Enter em 100 MiB LF e CRLF, Enter no arquivo CRLF pequeno). Foi uma validação de funcionamento, sem nova medição precisa de desempenho; os números abaixo são das medições automatizadas.
- **Privacidade — "Colar":**
  - **Causa:** a validação do item "Colar" (`TextEditing.swift`, `validateMenuItem`) chamava `pasteboard.string(forType: .string)`: abrir o menu Editar lia o conteúdo da área de transferência.
  - **Solução:** a validação consulta só os tipos oferecidos (`availableType(from: [.string])`), sem obter os dados. A leitura acontece apenas em "Colar". Nenhum cache do conteúdo.
  - **Teste:** área de transferência própria com o texto entregue sob demanda, que conta cada leitura do conteúdo: antes, validar "Colar" fazia 1 leitura; depois, 0. "Colar" lê uma vez e cola; sem texto, "Colar" fica desabilitado; copiar e recortar continuam iguais.
- **Desempenho — Enter:**
  - **Causa:** o Enter escolhe o terminador por `EditorDocument.newline` (CRLF se o documento usa só CRLF; senão LF), que chamava `info` no núcleo, e `info` contava os terminadores percorrendo o texto inteiro (`text::line_stats`). O Enter fazia essa consulta duas vezes (acessibilidade e inserção): 86–92 ms cada em 100 MiB.
  - **Solução:** o núcleo mantém a contagem de terminadores (LF, CRLF, CR isolado) do texto inteiro (`Document::endings`): calculada uma vez na primeira consulta (a abertura já fazia essa conta para a barra de informações) e atualizada a cada edição em `apply` pela diferença do trecho alterado, com um byte de contexto de cada lado (um par `\r\n` só depende de bytes vizinhos). Trocas que não passam por `apply` ("Substituir tudo", o desfazer e o refazer dele, e a restauração de uma cópia de recuperação) descartam a contagem, recalculada na próxima consulta. A regra LF/CRLF não mudou, nem o salvamento (que grava os bytes exatos) nem a recuperação.
  - **Testes:** diferencial no núcleo (`core/tests/endings.rs`): 6 mil passos aleatórios com `\r`, `\n` e `\r\n` (separando e juntando pares), desfazer, refazer, "Substituir tudo", Enter, indentação e operações de linha, comparando a contagem mantida com a contagem completa a cada passo; sem o byte de contexto, o teste falha. Abertura com BOM e CRLF, documento que passa a misto e volta, e recuperação. No app: o terminador inserido pelo Enter em documentos LF (`\n`), só CRLF (`\r\n`) e mistos (`\n`).
  - **Medições (Enter no meio do documento, edição + desenho, mediana de 5):** 100 MiB LF: 168 ms → **1,46 ms**; 100 MiB CRLF: 167 ms → **1,51 ms**; 1 MiB: 3,45 ms → 1,56 ms; misto pequeno: 1,37 → 1,35 ms; primeiro Enter em 100 MiB depois de abrir: 174 ms → 7,65 ms (inclui o primeiro quadro).
- **Regressões:** núcleo 72, fronteira 97, superfície de texto 42, acessibilidade 45, documentos 40, proteção do trabalho 51, busca 38, conveniências 67, linhas 28; clippy sem avisos; nenhum símbolo de rede. Edição: 129 de 132, as mesmas 3 cenas de pixels com seleção que falham igualmente com o código de `main` neste ambiente (segundo monitor; ver o registro da L1). Digitação, p99, medida alternadamente com a versão anterior (`59997ce`): equivalente (antes 4,20–5,27 ms em 1 e 100 MiB e 7,62–8,40 ms na linha longa; depois 4,47–5,04 ms e 7,86–8,27 ms). R1 e R3 continuam pendentes, com os critérios inalterados.
- **Limitações restantes:** abrir um documento continua contando os terminadores do texto inteiro uma vez (como antes); depois de "Substituir tudo" (ou do desfazer dele) e da restauração de uma cópia, o primeiro Enter recalcula a contagem uma vez (cerca de 90 ms em 100 MiB).

### Bloco 5: integração em `main` (2026-11-24)

- **Integração:** merge `--no-ff` `691ad7d`, com os 4 commits da branch preservados (`4575c11`, `59997ce`, `2cd4ed3`, `5e843df`).
- **Pendência de ambiente registrada:** na bateria de edição, 3 cenas de pixels com seleção falham igualmente com o código anterior ao bloco depois que um segundo monitor mudou o tamanho da janela de teste (borda fracionária da seleção); o critério de 1 nível não foi alterado.

### Bloco 6, S1: destaque de sintaxe no núcleo e na fronteira (2026-11-24, aprovado pelo fundador com o complemento)

- **Escopo aprovado:** destaque de sintaxe só para Rust; S1 = núcleo, integração incremental do Tree-sitter e estilos expostos pela fronteira; S2 = integração visual com Core Text e R4. Sem temas, outras linguagens, dobramento ou outras funções. Nenhum ADR alterado.
- **Dependências (exatas, do cache local, compilação `--offline`):** `tree-sitter` =0.27.2 e `tree-sitter-rust` =0.24.2 (MIT, com arquivo de licença). Transitivas que entram no binário: `tree-sitter-language` (MIT), `streaming-iterator`, `regex`, `regex-automata`, `regex-syntax` (MIT OR Apache-2.0), `aho-corasick` (Unlicense OR MIT), `memchr` (já presente). Só de compilação: `cc`, `find-msvc-tools`, `shlex` (MIT OR Apache-2.0); `foldhash` (Zlib). Todas permissivas (D18). **Nota:** `regex` entra só como dependência interna do Tree-sitter (predicados das consultas, como `#match?`); o Puga continua sem busca por expressões regulares.
- **Alvo mínimo:** `.cargo/config.toml` fixa `MACOSX_DEPLOYMENT_TARGET=15.0` para o código C da gramática (sem isso, o `cc` compilava para a versão do sistema de compilação e o vinculador avisava).
- **Desenho (ADR 0004):** `core/src/syntax.rs`.
  - Edição, na thread principal: `apply` registra um `InputEdit` e desloca os estilos exibidos (texto antes inalterado, depois deslocado, apagado sem estilo, digitado dentro ou no fim de um trecho herda o estilo). "Substituir tudo", o desfazer e refazer dele e a restauração de cópia fazem parse do zero.
  - Pedido: cópia O(1) da rope, revisão, número do pedido e edições pendentes; o pedido anterior é marcado como superado.
  - Parse, num `Highlighter` usado só pela fila de fundo, com trava própria (a thread principal nunca a toca): aplica as edições à árvore, faz o reparse lendo a rope em pedaços e consulta só o trecho pedido.
  - Agrupamento e cancelamento: um pedido superado pode ser descartado sem trabalho, ou cancelado depois de 8 ms de reparse, no máximo 2 vezes seguidas; a árvore editada continua como base.
  - Aceitação, na thread principal: só o resultado de um pedido mais novo que o exibido, deslocado pelas edições feitas depois dele; proteção contra atualização destrutiva (árvore com erro que perderia mais da metade dos bytes com estilo do trecho, mínimo de 64; desiste depois de 3 seguidas).
  - Modos: completo até 192 MiB ÷ 47 ≈ 4,1 MiB, com histerese de 10%; acima, desligado; mais da metade dos bytes não reconhecida no primeiro parse: desligado até reabrir.
  - Saída: quádruplas `u32` `[linha, início16, comprimento16, estilo]` em bytes, por linha visível ou por segmento de linha longa; 15 categorias estáveis (`u8`); a cor fica no Swift (S2). Linguagem pela extensão `.rs`.
- **Fronteira:** `enable_syntax(file_name)` devolve o trabalhador da fila de fundo; `syntax_request`, `SyntaxWorker.process`, `accept_syntax`, `highlight_mode`, `syntax_lines`, `syntax_runs`.
- **Limitações registradas (resolvidas no complemento do S1, abaixo):** o modo janela (arquivos acima de cerca de 4,1 MiB) e a troca para ele por latência alta (5 reparses seguidos de 100 ms ou mais) não foram implementados na primeira entrega do S1: acima do limite, o destaque ficava desligado. Os estilos exibidos cobrem o trecho do último pedido (viewport com folga). Não há tela ainda: nada muda para quem usa o app até o S2.
- **Testes do núcleo (`core/tests/syntax.rs`, 11 + 1 de medição):**
  - Diferencial incremental × do zero: 917 comparações em 8 sementes de edições aleatórias (inserir, apagar, desfazer, refazer, "Substituir tudo", várias edições num pedido). Em 292 o texto não tinha erros e se exigiu árvore idêntica e estilos idênticos byte a byte; em 512 havia erros, e os estilos tiveram de ser idênticos fora das linhas com erro; em 113 o texto estava tão quebrado que o parse do zero desligaria o destaque, e não houve comparação. Nenhuma diferença.
  - Scanner C e entradas malformadas: strings brutas `r###"…"###` e `br#"…"#`, comentários de bloco aninhados, strings, comentários, caracteres e strings brutas sem fim, `\u{110000}`, 50 mil `(` e `{`, 20 mil `/*`, linha de 100 mil caracteres (código e string com acentos), bytes nulos e de controle, vazio, CR isolado. Cada parse abaixo de 2 s, trechos válidos e em limites de caractere.
  - Entradas aleatórias e mutações de código real: 3 minutos, 17.942 entradas (até cerca de 16 KB), pior parse 541 ms em compilação de depuração (sem otimização), abaixo do limite de 2 s. Nenhuma falha. **Não é fuzzing guiado por cobertura**, que continua pendente.
  - Modos e histerese, texto não reconhecido, resultado antigo descartado e resultado de revisão anterior deslocado, rolagem na mesma revisão, deslocamento dos estilos ao editar, agrupamento e limite de 2 descartes seguidos, proteção destrutiva (3 vezes e desiste; sem erro aplica), quádruplas UTF-16 com acentos, CJK, emoji e CRLF, documento sem destaque.
- **Fronteira:** 107 de 107 (10 novos, B6): trabalhador pela fila de fundo (`DispatchQueue`), resultado aceito na thread principal e não reaplicado, quádruplas UTF-16 com acento e emoji, pedido superado agrupado, segmento de linha, arquivo sem linguagem conhecida.
- **Medições (release, núcleo, documento feito de cópias de `edit.rs`, tecla no meio, 200 teclas):**
  - 1 MiB: primeiro parse 93 ms (fila de fundo); por tecla: reparse p50 0,67 ms, p99 0,92 ms; consulta do viewport 0,35 ms; trabalho total na fila p50 1,06 ms, p99 1,49 ms; **thread principal (registrar a edição, pedir, aceitar e converter 60 linhas) p50 0,049 ms, p99 0,066 ms**.
  - 4 MiB (perto do limite): primeiro parse 309 ms; reparse p50 3,4 ms, p99 7,0 ms; trabalho total na fila p50 4,0 ms, p99 8,1 ms; **thread principal p50 0,056 ms, p99 0,082 ms**.
  - Tamanho do executável (`Puga`, release com `-dead_strip`): `main` 1,91 MB → bloco 6 4,46 MB (+2,55 MB: tabelas da gramática do Rust, runtime do Tree-sitter e `regex`).
  - Digitação no app: p99 tecla → desenho 3,84 e 3,88 ms (1 e 100 MiB) e 7,83 e 7,78 ms (linha de 100 mil caracteres, fim e meio), na mesma faixa de `main` neste ambiente (4,3–4,6 ms e 7,7–8,6 ms) (o app ainda não liga o destaque; a comparação com o destaque ligado fica para o S2).
- **Regressões:** núcleo 83 (72 + 11 novos), fronteira 107, superfície de texto 42, acessibilidade 45, documentos 40, proteção do trabalho 51, busca 38, conveniências 67, linhas 28; clippy sem avisos; nenhum símbolo de rede. Edição: 129 de 132, as mesmas 3 cenas de pixels com seleção que falham igualmente com `main` neste ambiente (ver o registro da L1). R1 e R3 continuam pendentes, com os critérios inalterados.

### Bloco 6, S1: complemento (2026-11-24, aprovado pelo fundador)

- **Motivo:** o fundador apontou que o modo janela e a proteção por latência, previstos no ADR 0004 (§2.5, §2.6 e §4), faltavam na primeira entrega do S1. A comparação com o texto do ADR achou também dois desvios: a histerese (o S1 só saía do modo completo acima de 110% do limite) e a medida da proteção destrutiva (no trecho pedido, e não no viewport). Nenhum ADR nem critério foi alterado.
- **Decisão do fundador (2026-11-24):** o intervalo da nova tentativa do modo completo volta ao valor inicial (2 s) depois de 60 s seguidos no modo completo. O ADR 0004 não define esse ponto; a decisão fica registrada aqui, como parâmetro operacional (`retry_reset_after`), sem alterar o ADR.
- **Implementação (`core/src/syntax.rs`):**
  - `HighlightBudget` reúne os parâmetros do §4 com os valores do ADR (os testes injetam outros): completo até 192 MiB ÷ 47 ≈ 4,1 MiB; janela até 128 MiB; desligado acima disso.
  - **Histerese (corrigida, como na PoC-4):** sai do modo ao passar do limite; só volta ao modo melhor abaixo de 90% dele, nos dois limites.
  - Modos expostos: completo, janela por tamanho, janela por latência, desligado por tamanho e desligado por texto não reconhecido. Sair do modo completo descarta a árvore.
  - **Modo janela:** o pedido leva o viewport visível separado do trecho destacado. A janela é o viewport ± 32 KiB, com o início alinhado ao começo da linha (numa linha gigante, o corte fica em bytes), em limites de caractere. O parse é do zero, só da janela, lendo a rope sem copiar (`set_included_ranges`); a árvore da janela não é guardada (reaproveitá-la é evolução do §7). A proteção destrutiva e a regra de texto não reconhecido valem também na janela.
  - **Proteção por latência:** 5 reparses incrementais seguidos de 100 ms ou mais (o parse do zero não conta) levam à janela por latência. A nova tentativa do modo completo acontece no primeiro pedido depois de 2 s sem pedidos; a espera seguinte dobra a cada tentativa até 60 s e volta a 2 s depois de 60 s seguidos no modo completo. O resultado informa quanto tempo sem pedidos falta para a tentativa (`retry_after`); o temporizador do app que manda esse pedido fica para o S2.
  - **Relógio injetável:** `Highlighter::process_at(pedido, instante)`; `process` usa o relógio do sistema.
  - **Proteção destrutiva (corrigida):** medida no viewport do pedido, deslocado até a revisão atual.
  - **Proteção nova, fora do ADR, para avaliação do fundador:** a janela considera no máximo 1 MiB de viewport (`window_viewport_max`). Sem isso, pedir as linhas visíveis de um arquivo de uma linha só faria do "viewport" a linha inteira, e a janela viraria o documento (até 128 MiB no parse). Não muda nenhum valor do §4.
  - **Fronteira:** os novos modos; `syntax_request` com folga em linhas; `syntax_request_bytes` (viewport e trecho em bytes, para segmentos de linhas longas); `retry_after_millis`.
- **Defeitos encontrados e corrigidos durante o complemento (com testes que falham sem a correção):**
  - `syntax_runs` e `syntax_lines` entravam em pânico com um limite no meio de um caractere (segmento cortado em bytes, `max_bytes`): os limites agora recuam até o começo do caractere. Achado pela medição de 128 MiB numa linha só.
  - O início da janela, depois de subtrair a margem em bytes, podia cair no meio de um caractere antes de consultar a linha (pânico com acentos perto da borda da janela). Achado pelas entradas aleatórias.
- **Testes novos (núcleo):**
  - Transições com limites injetados (completo 10 000 / janela 50 000 bytes): sair ao passar do limite, ficar entre 90% e 100%, voltar abaixo de 90%, nos dois limites; abrir entre os limites e acima deles; limites reais do ADR; arquivo real acima de 4,1 MiB no modo janela.
  - Janela: alinhada à linha, ± 32 KiB, estilos só dentro da janela e do trecho; linha gigante cortada em bytes; viewport gigante limitado; margem no meio de um caractere.
  - **Concordância janela × completo no viewport (§4: ≥ 98%):** 100,00% no total e no pior viewport, em 80 viewports de 60 linhas sobre 150 KiB de código real (fontes do núcleo concatenadas). O código usado tem poucos comentários de bloco e strings longas atravessando a borda da janela, que é onde a janela perde contexto (§5).
  - Quádruplas UTF-16 no modo janela (acentos, CJK, emoji, CRLF).
  - Latência com relógio injetado: 4 reparses lentos ficam no completo, o 5º leva à janela; em atividade fica na janela; 1,9 s parado ainda não tenta, 2 s tenta; o parse da tentativa não conta; intervalos 2, 4, 8, 16, 32, 60, 60 s; volta a 2 s só ao completar 60 s seguidos no completo (59,999 s ainda não); reparse rápido zera a sequência; arquivo que cresce acima do limite estando na janela por latência e volta.
  - Entradas aleatórias passaram a incluir o modo janela com viewport, trecho e margem aleatórios (cortes em qualquer byte) e a conversão UTF-16 com limites aleatórios.
- **Medições (release; memória: aumento da memória residente do processo durante o destaque, medido pelo `ps`, com o texto de origem mantido vivo para a memória liberada não ser reaproveitada):**

  | Cenário | Modo | Janela | Primeiro pedido | Por tecla, fila de fundo (p50 / p99 / máx) | Por tecla, thread principal (p50 / p99) | Memória do destaque |
  | --- | --- | --- | --- | --- | --- | --- |
  | 100 MiB | janela | 66 KiB | 6,0 ms | 5,5 / 8,6 / 19,3 ms | 0,058 / 0,079 ms | 3,9 MiB |
  | 128 MiB (64 KiB abaixo do limite) | janela | 67 KiB | 6,5 ms | 6,1 / 10,0 / 13,2 ms | 0,072 / 0,134 ms | 0,2 MiB |
  | 128 MiB numa linha só | janela | 68 KiB | 15,9 ms | 14,8 / 18,8 / 25,3 ms | 0,043 / 0,067 ms | 4,5 MiB |
  | 128 MiB + 64 KiB | desligado | — | 0 | 0 | 0,001 / 0,007 ms | 0 |

  - Modo completo (referência, sem mudança): 1 MiB, reparse p99 1,4–2,5 ms; 4 MiB, reparse p99 7,1 ms; thread principal p99 abaixo de 0,08 ms.
  - Estrutura quebrada no começo de um arquivo de 4 MiB (modo completo), 10 teclas: abrir uma string, 4–13 ms por tecla; uma string bruta `r#"`, 520 ms na primeira tecla e 19–28 ms nas seguintes, com 108 MiB a mais de memória (dentro do orçamento de 192 MiB); um comentário de bloco, 24–50 ms. Nenhum caso chegou a 5 reparses seguidos de 100 ms: a proteção por latência não foi acionada nesses casos reais (está coberta pelos testes com limite injetado).
- **Fronteira:** 110 de 110 (3 novos: arquivo de 5 MiB no modo janela por tamanho, estilos no viewport, pedido por bytes com segmento de linha).
- **Regressões:** núcleo 87 (72 + 15 de sintaxe; diferencial com 917 comparações sem diferença; entradas aleatórias e mutadas: 19.981 em 3 minutos, pior parse 344 ms em compilação de depuração), fronteira 110, superfície de texto 42, acessibilidade 45, proteção do trabalho 51, busca 38, conveniências 67, linhas 28; clippy sem avisos; nenhum símbolo de rede. Edição: 129 de 132, as mesmas 3 cenas de pixels com seleção do registro da L1. **Documentos: 39 de 40** — "abrir um arquivo já aberto traz a janela dele para a frente" falha de forma repetida **também com o código de `main`** (cópia limpa de `main` compilada à parte, no mesmo ambiente): é a ordem das janelas no ambiente atual, não regressão; o critério não foi alterado. Digitação, p99: 3,44 e 3,58 ms (1 e 100 MiB) e 7,95 e 7,83 ms (linha de 100 mil caracteres), na mesma faixa de `main` (o app ainda não liga o destaque). Executável: 4,48 MB (S1: 4,46 MB; `main`: 1,91 MB). R1 e R3 continuam pendentes, com os critérios inalterados.
- **Limitações:** a janela perde o contexto de fora dela (ADR §5: um comentário ou string aberto antes da janela não é visto); a árvore da janela é refeita a cada pedido (reaproveitá-la é evolução do §7); a nova tentativa depende de o app mandar um pedido depois do tempo ocioso (temporizador no S2); a memória foi medida pela memória residente do processo, não pelo alocador do Tree-sitter; o orçamento continua por documento (§6).

### Bloco 6, S2: integração visual com Core Text e R4 (2026-11-25, aprovado pelo fundador)

- **Autorização:** S2 aprovado pelo fundador em 2026-11-24, depois do complemento do S1. Sem temas, outras linguagens nem funções fora do escopo; nenhum ADR alterado.
- **Decisão do fundador (2026-11-24) — limite de 1 MiB de viewport no modo janela:** aceito como proteção de memória e desempenho, com a condição de não haver perda silenciosa de destaque em conteúdo visível. **Comportamento adotado:** só no modo janela (arquivos acima de cerca de 4,1 MiB). O app passa como viewport a faixa de bytes realmente visível; numa linha longa, só os segmentos visíveis (R1), então uma linha gigante sozinha não passa do limite. Se o visível ainda passar de 1 MiB (dezenas de linhas longas na tela ao mesmo tempo), a janela cobre o primeiro 1 MiB do viewport ± 32 KiB, e:
  - o resultado vem marcado como parcial, e a barra de estado mostra "Destaque parcial: linhas visíveis longas demais";
  - os estilos já exibidos no resto do trecho pedido ficam, deslocados pelas edições: nada some por não ter sido coberto (sem esses estilos anteriores, o resto fica na cor do texto, com o aviso);
  - ao voltar a um viewport menor, o aviso some.
  - **Consequências:** num arquivo grande com muitas linhas longas visíveis, a parte de baixo da tela pode ficar com cores antigas ou sem cor, sempre com o aviso. No modo completo (até 4,1 MiB), o limite não se aplica.
- **Implementação:**
  - **Cores por trecho (`TextLayers.swift`):** a `CTLine` continua composta sem cor. Cada ladrilho divide os glifos pela categoria de estilo (índice UTF-16 de cada glifo) e pinta cada grupo com a cor da categoria. A posição dos glifos não muda com as cores: cursor, seleção, ladrilhos e linhas longas ficam iguais. Os estilos entram no plano da linha, então um resultado novo só redesenha os ladrilhos cujas cores mudaram.
  - **Agendamento (`TextSyntax.swift`):** cada edição e cada mudança da área visível pedem um destaque; pedidos do mesmo ciclo viram um só; o parse roda numa fila serial de fundo; o resultado volta à thread principal, que o entrega ao núcleo e redesenha. O temporizador da nova tentativa do modo completo é armado quando o núcleo informa a janela por latência, e qualquer pedido novo o reinicia.
  - **R4 (`TextComposition.swift`):** durante a composição, a peça com o texto marcado usa os estilos da linha deslocados (antes igual, depois deslocado, o texto marcado herda o estilo do trecho em que entra). Nada é pedido ao núcleo durante a composição (o documento não muda). Ao confirmar, o núcleo desloca os estilos da mesma forma até o resultado novo.
  - **Cores:** tabela fixa categoria → cor, com variantes clara e escura (não é um tema configurável), contraste de pelo menos 4,5:1 sobre o fundo do texto nas duas aparências (o pior caso medido está nos testes).
  - **Aviso de modo (ADR 0004, §3):** a barra de estado mostra quando o destaque está na janela (arquivo grande ou análise lenta), desligado (arquivo grande demais ou texto não reconhecido) ou parcial.
  - **Liga e desliga pelo nome:** abrir ou "Salvar como…" com `.rs` liga; outra extensão desliga; documento novo sem nome não tem destaque. Religar descarta resultados de pedidos anteriores (a numeração continua).
  - **Núcleo:** `viewport_clipped` no resultado e `highlight_partial()`; `disable_syntax()`; na feature `fault-injection` (só testes), `enable_syntax_with_budget` para injetar o orçamento.
- **Testes (bateria nova, `app/tests/run-syntax-tests.sh`, 37 de 37):**
  - **Pixels contra referência independente** (um contexto, `CTLineDraw` de linhas compostas com a cor de cada trecho como atributo, estilos pedidos ao núcleo), tolerância de 1 nível, com controle sem cores: aparência clara, aparência escura, depois de rolar, e a linha de 100 mil caracteres rolada até o meio (segmentos). Achado no caminho: a primeira versão da referência herdava a cor do trecho anterior nos trechos "cor do contexto"; a tela estava certa.
  - **R4:** composição japonesa dentro de uma string, quadro a quadro, sem esperar resultado; confirmação; três teclas digitadas: em 14 quadros, nenhuma categoria perdeu glifos (palavras-chave, números e comentário iguais; a string cresce com o texto). Nenhum pedido sai durante a composição. A tela durante a composição é igual à tela do texto confirmado e destacado, menos os sublinhados (abaixo da linha de base). Cancelar mantém as cores.
  - **Transições durante a digitação** (orçamento injetado): completo → janela → desligado digitando, com aviso em cada etapa; nenhum quadro sem cor nos modos completo e janela; desfazer até o original fica desligado pela histerese (abaixo de 128 MiB, acima de 90%); encolher abaixo de 90% volta ao completo, sem aviso. Latência: 5 reparses lentos → janela, aviso e temporizador; antes do tempo ocioso continua; depois, o temporizador faz a nova tentativa e volta ao completo; digitando a cada 100 ms, a tentativa espera. **Limite real de 4,1 MiB:** passar do limite digitando leva à janela, com cores e aviso; voltar logo abaixo continua na janela (histerese).
  - Paleta com variantes claras e escuras; Salvar como `.txt` desliga, `.rs` liga; `.txt` sem cores; documento novo sem destaque.
  - **Núcleo (novos):** destaque parcial avisado e estilos mantidos fora da janela.
- **Desempenho, comparado com `main`, alternando as medições** (`run-typing-bench.sh`, cenários novos em Rust; em `main`, os mesmos arquivos `.rs` sem destaque; tecla → desenho, p99, duas rodadas):

  | Cenário | `main` | Bloco 6 |
  | --- | --- | --- |
  | Rust 1 MiB, modo completo | 3,85–4,07 ms | 2,56–2,82 ms |
  | Rust 4 MiB, modo completo | 3,84–4,35 ms | 1,19–1,29 ms |
  | Rust 100 MiB, modo janela | 3,91–4,60 ms | 1,17–1,37 ms |
  | Rust, linha de 100 mil caracteres | 4,82–5,87 ms | 2,14–2,30 ms |
  | Controle `.txt` 1 / 100 MiB | 4,03–4,19 / 4,18–4,33 ms | 4,04–4,71 / 4,38–4,53 ms |
  | Controle `.txt`, linha de 100 mil caracteres | 8,07–8,38 ms | 8,01–8,19 ms |

  - **Sem regressão.** Nos `.txt` (sem destaque), as duas versões ficam iguais. Nos `.rs`, o bloco 6 mediu **menos** que `main` em todas as etapas da tecla (edição, desenho e envio). **Isto não é apresentado como ganho:** a causa não foi comprovada. A carga de fundo sozinha não explica (`main` com uma thread de fundo trabalhando 1 ms a cada 16 ms ficou igual). A hipótese é que o trabalho do resultado na thread principal, entre as teclas, a mantém "aquecida".
  - **Trabalho na thread principal por resultado** (medido à parte, porque a medição muda a cadência): aceitar 0,01–0,13 ms (p50); o quadro que o resultado provoca 0,23–0,70 ms (p50), 0,35–0,86 ms (p99). Na linha de 100 mil caracteres, 320 pedidos geraram cerca de 140 resultados (agrupamento).
  - R1 e R3 continuam **pendentes**, com os critérios originais: estas medições não mudam a avaliação deles, feita na bateria própria.
- **Regressões:** fronteira 110 de 110; superfície de texto 42; documentos 40; busca 38; conveniências 67; linhas 28; proteção do trabalho 51; edição 129 de 132 (as mesmas 3 cenas de pixels com seleção que falham igualmente com `main` neste ambiente).
- **Cache do Cargo apagado e restaurado:** em 2026-11-24, por volta de 23:54, a pasta `~/.cargo/registry` foi esvaziada (só ficou `CACHEDIR.TAG`), fora do trabalho do agente. Sem ela, nada do Rust compilava offline. Até a restauração, os testes do app foram ligados à biblioteca Rust já compilada (que correspondia ao código Rust atual).
  - **Restauração (autorizada pelo fundador em 2026-11-25, com restrições):** `cargo fetch --locked`, que baixa só as versões registradas no `Cargo.lock` e recusa mudá-lo. Nenhuma ferramenta instalada; nenhuma configuração de segurança ou permissão alterada.
  - **Integridade:** o `Cargo.lock` continua idêntico (SHA-256 `27413e02…69a0ad` antes e depois; `git status` limpo). Os 94 pacotes do registro tiveram o SHA-256 do `.crate` conferido contra o checksum do lock: 94 iguais, nenhuma divergência, nenhum faltando, nenhum pacote fora do lock. Os 3 crates restantes do lock são do próprio repositório.
- **Verificações refeitas depois da restauração (2026-11-25):**
  - **Teste novo de religação** (`religar_nao_aceita_resultados_antigos`): resultados de pedidos de antes de religar ou de desligar nunca são aceitos (nem o mais novo deles, nem depois de desligar e religar de novo); religar marca o pedido em andamento como superado e começa sem estilos; a numeração continua; o primeiro resultado depois de religar é o de um parse do zero. **Sem a correção** (numeração recomeçando do zero ao religar), o teste falha.
  - **Núcleo:** 88 testes (72 + 16 de sintaxe), com o diferencial (917 comparações, nenhuma diferença), a concordância da janela (100%) e as entradas aleatórias e mutadas (20.554 em 3 minutos, pior parse 323 ms em compilação de depuração).
  - **Clippy com `-D warnings`:** workspace inteiro, com os testes, sem avisos; e a fronteira com a feature `fault-injection`, sem avisos.
  - **Puga.app:** compilado do zero pelo `scripts/build-app.sh`, sem avisos (inclusive o de alvo do código C); assinatura ad hoc com hardened runtime válida (`codesign --verify --strict`: "valid on disk", "satisfies its Designated Requirement"); `Info.plist` válido; alvo mínimo macOS 15.0. **Executável: 4,53 MB** (`main` 1,91 MB; S1 4,46 MB; complemento 4,48 MB): +2,62 MB em relação a `main`, quase todo da gramática do Rust, do Tree-sitter e do `regex`; o S2 acrescentou cerca de 50 KB. Nenhum símbolo de rede.
  - **Regressões finais (pelos scripts oficiais):** fronteira 110; sintaxe (S2) 37; superfície de texto 42; **acessibilidade 45 de 45** (a falha da madrugada era mesmo de ambiente); documentos 40; busca 38; conveniências 67; linhas 28; proteção do trabalho 51; edição 129 de 132 (as mesmas 3 cenas de pixels com seleção que falham igualmente com `main` neste ambiente). Digitação, p99: `.txt` 4,25 e 4,22 ms (1 e 100 MiB) e 8,19 ms (linha de 100 mil caracteres), na faixa de `main`; Rust 2,68 / 1,69 / 1,22 / 2,18 ms (1 MiB, 4 MiB, 100 MiB, linha longa).
  - R1 e R3 continuam **pendentes**, com os critérios originais.
- **Validação manual pelo fundador (2026-11-25), parcial:**
  - **Destaque de sintaxe em arquivos `.rs`:** validado; funcionamento aparentemente correto.
  - **Cores:** a paleta e a escolha das cores não estão ideais, mas são aceitáveis neste momento. **Decisão do fundador:** não abrir agora uma etapa de refinamento visual. A paleta fica registrada como ponto a revisitar.
- **Validação manual concluída e aprovada pelo fundador (2026-11-25):**
  - aparências clara e escura: aprovadas;
  - composição em japonês dentro de string: composição, confirmação e cancelamento aprovados (R4);
  - arquivo `.rs` acima de 4,1 MiB: modo janela e aviso na barra de estado aprovados;
  - destaque de sintaxe: aprovado;
  - paleta: aceita provisoriamente, sem refinamento visual neste bloco.
- **Bloco 6 encerrado pelo fundador (2026-11-25)** e integrado em `main` (ver abaixo).

### Bloco 6: integração em `main` (2026-11-25)

- **Integração:** autorizada pelo fundador. Merge `--no-ff` `357598a`, com os 6 commits da branch preservados (`628417c`, `a8bbfc3`, `3f76cea`, `f4c7bba`, `2ac3025`, `c11824e`). O conteúdo de `main` depois do merge é idêntico ao da branch aprovada; ADRs inalterados; `Cargo.lock` igual ao conferido na restauração do cache.
- **Verificações em `main` depois do merge:** clippy com `-D warnings` sem avisos (workspace, e a fronteira com a feature `fault-injection`); núcleo 88 de 88; Puga.app compilado sem avisos, assinatura válida, `Info.plist` válido, executável de 4,53 MB, nenhum símbolo de rede; fronteira 110; sintaxe (S2) 37; superfície de texto 42; edição **132 de 132** (as 3 cenas de pixels com seleção, que vinham falhando também com `main` por causa do ambiente, passaram desta vez; critério inalterado); acessibilidade 45; documentos 40; busca 38; conveniências 67; linhas 28; proteção do trabalho 51.
- **Envio:** só `main` foi enviado ao GitHub; a branch `bloco-6-sintaxe` continua só local.

### Bloco 7: símbolos do documento (2026-11-25, integrado em `main`)

- **Escopo aprovado:** lista dos símbolos do arquivo Rust aberto (funções, métodos, structs, enums, unions, tipos, traits, módulos, macros e blocos `impl`), aberta por Editar > Símbolos do documento… (⌃6), que leva o cursor ao símbolo escolhido. Fora do escopo: símbolos do projeto, *breadcrumbs*, histórico de navegação, outras linguagens, constantes, `static` e variantes de enum. Nenhuma dependência nova, nenhum ADR alterado, nenhuma decisão do Workspace usada.
- **N1, núcleo (`05ebd7f`):** `core/src/symbols.rs`.
  - Definições em ordem, com hierarquia por contenção (métodos sob o `impl`, itens sob o `mod`), sem duplicatas. O tipo vem da posição real na árvore: a consulta oficial marca como método qualquer função dentro de um bloco de declarações, inclusive as de um `mod` em linha; aqui só é método o que está num `impl` ou `trait`.
  - Blocos `impl` como contêineres ("impl Trait for Tipo"), inclusive com tipos genéricos, que a consulta oficial não captura. Rótulos numa linha, com limite de 200 caracteres. Linha do nome calculada no núcleo.
  - **Extração por percurso direto da árvore**, com os mesmos nós e o mesmo campo `name` da consulta oficial de símbolos (`tree_sitter_rust::TAGS_QUERY`). Motivo, medido: a consulta, sozinha, custava ~32 ms em 1 MiB; desligar os padrões de referência quase não mudou isso. **A consulta oficial continua sendo a referência:** todos os testes comparam as duas formas, com igualdade exigida.
  - Pedido de símbolos pela fila do destaque, **nunca agrupado nem cancelado**; símbolos **só no modo completo** (nunca uma lista parcial).
- **N2, fronteira (`05e4281`):** pedido `symbols_request`; resultado em bytes (nove campos `u64` por símbolo e os rótulos num texto só, ADR 0002).
- **N3, app (`5cba3c1`):**
  - Item "Símbolos do documento…" no menu Editar, logo depois de "Ir para a linha…", com ⌃6; habilitado só com destaque (arquivos `.rs`).
  - Menu nativo (`NSMenu`): recuo por nível, ícone do sistema por tipo (em cache), rótulo de acessibilidade com o tipo ("método café"), dica com tipo e linha, seleção por digitação do próprio menu; abre posicionado no símbolo que contém o cursor.
  - Escolher leva o cursor ao início do nome, mostra a linha e devolve o foco ao texto. Uma posição de outra revisão nunca é usada; se o texto mudar enquanto a lista é preparada, o pedido é refeito (até 4 vezes).
  - Fora do modo completo, o menu traz uma linha desabilitada explicando o motivo (arquivo grande demais, análise lenta, texto não reconhecido); arquivo sem símbolos: "Nenhum símbolo neste arquivo.".
- **Testes:**
  - **Núcleo (9 novos):** referência com todos os tipos e a hierarquia; sem duplicatas; nomes Unicode com CRLF e tabulação, posição exata do nome; rótulos numa linha e limitados; arquivo sem símbolos; só no modo completo (janela, desligado, não reconhecido); pedido nunca agrupado e com a revisão do pedido; incremental igual ao parse do zero; **entradas aleatórias e mutadas: 10.133 em 3 minutos, pior caso 272 ms em compilação de depuração; 8.443 comparações com a consulta oficial, nenhuma diferença**.
  - **Fronteira:** 116 de 116 (6 novos).
  - **App (bateria nova `app/tests/run-symbols-tests.sh`, 21):** item, atalho e posição no menu Editar; habilitado em `.rs` e desabilitado em `.txt`; itens, recuo, ícones, ações e rótulos de acessibilidade; menu posicionado no símbolo do cursor; dica com tipo e linha; ir ao nome (byte, UTF-16 na acessibilidade, foco, linha visível, nome com acento); posição de revisão antiga nunca usada; edição durante o pedido (lista da revisão atual, posições exatas); arquivo vazio; modo janela; texto não reconhecido; a ação chega ao controlador pela cadeia de respostas a partir do texto.
  - **Não coberto automaticamente:** o caminho real do teclado (⌃6 pelo menu principal), porque o app de teste roda como acessório e a janela não vira a principal (as demais baterias também só conferem a definição dos atalhos); fica para a validação manual, junto com o VoiceOver no menu.
- **Medições (Mac de referência):**
  - Extração no núcleo (release, árvore já montada): 1 MiB, 1.815 símbolos, **22 ms**; ~4 MiB, 7.235 símbolos, **91 ms** (antes do percurso direto: 40 ms e 161 ms).
  - **Do pedido até o menu montado (app): 1 MiB, 1.892 símbolos, p50 32 ms, máximo 39 ms (meta proposta: abaixo de 50 ms); ~4 MiB, 7.616 símbolos, p50 128 ms, máximo 139 ms.** Só montar o menu: 7 ms e 29 ms (antes do cache de ícones e da linha vinda do núcleo: 64 ms e 260 ms).
  - Abrir o menu na tela não está incluído (desenho do AppKit), e fica para a validação manual com arquivos grandes.
  - **Digitação, p99, alternando com `main` (`006e7ad`), duas rodadas:** `.txt` 1 MiB 4,30/3,85 ms (main 4,19/5,19); 100 MiB 4,13/3,88 (main 4,06/4,88); linha de 100 mil caracteres 7,82/9,18 (main 7,63/7,73); Rust 1 MiB 2,27/2,79 (main 2,33/2,46); 4 MiB 1,25/1,16 (main 1,41/1,20); 100 MiB 1,01/0,96 (main 1,17/1,05); linha longa 2,19/2,21 (main 2,42/2,13). **Equivalente**: o bloco não acrescenta trabalho por tecla; a oscilação vai nos dois sentidos.
  - **Executável:** 4,58 MB (bloco 6: 4,53 MB; +47 KB). Assinatura válida, `Info.plist` válido, nenhum símbolo de rede.
- **Regressões:** núcleo 97 de 97; clippy `-D warnings` sem avisos (workspace e fronteira com a feature de testes); fronteira 116; destaque (S2) 37; superfície de texto 42; edição 132; acessibilidade 45; documentos 40; busca 38; conveniências 67; linhas 28; proteção do trabalho 51.
- **Correção de teste (N4):** `janela_alinhada_e_limitada` (bloco 6) usa as fontes do núcleo como texto e esperava a janela terminando exatamente em "viewport + 32 KiB". Com o `syntax.rs` alterado, esse ponto caiu no meio de um caractere acentuado; o produto avança até o próximo limite de caractere, como o bloco 6 define. O teste passou a esperar o fim arredondado ao limite (comparação continua exata). Não é defeito do produto.
- **Limitações** (decisão do fundador: são **oportunidades de evolução**, não exclusões definitivas do produto):
  - A consulta oficial não inclui constantes, `static`, variantes de enum, campos, assinaturas de método sem corpo (em `trait` e em `extern`), nem itens gerados por macros; blocos `impl` sem métodos não aparecem.
  - Sem lista fora do modo completo (arquivos acima de ~4,1 MiB, análise lenta, texto não reconhecido): mensagem explicando.
  - O nível de recuo do menu é limitado a 15 (limite do AppKit).
  - Arquivos com milhares de símbolos geram menus longos (7.616 itens em ~4 MiB); a navegação pela digitação do menu ajuda, mas não há filtro próprio.
  - ⌃6 pode coincidir com "Ir para a Mesa 6" do Controle de Missão, se o usuário ativou esse atalho.
- **Validação manual do fundador (2026-11-25), parcial:** ⌃6 testado em arquivos Rust reais, funcionando corretamente. Os demais itens do roteiro (VoiceOver no menu, arquivos de ~4 MiB e acima de 4,1 MiB, `.txt`) não foram reproduzidos manualmente, por dificuldade de execução dos procedimentos, **não por falhas observadas**; o fundador considerou os resultados automatizados suficientes para prosseguir. **Continua pendente:** validação manual do VoiceOver no menu de símbolos.

### Bloco 7: integração em `main` (2026-11-25)

- **Integração:** autorizada pelo fundador. Merge `--no-ff` `7305ea7`, com os 4 commits da branch preservados (`05ebd7f`, `05e4281`, `5cba3c1`, `71d2642`). O conteúdo de `main` depois do merge é idêntico ao da branch; nenhum ADR, dependência ou `Cargo.lock` alterado.
- **Verificações em `main` depois do merge:** clippy com `-D warnings` sem avisos (workspace e fronteira com a feature de testes); núcleo 97 de 97; Puga.app compilado sem avisos, assinatura válida, `Info.plist` válido, executável de 4,58 MB, nenhum símbolo de rede; fronteira 116; símbolos 21; destaque (S2) 37; superfície de texto 42; edição 132; acessibilidade 45; documentos 40; busca 38; conveniências 67; linhas 28; proteção do trabalho 51; `git fsck` sem erros (só objetos órfãos inofensivos).
- **Envio:** enviado ao GitHub depois, com autorização do fundador; `origin/main` em `1c99d55`.

### Bloco 8, P0: medições e ADR 0006 em proposta (2026-11-25)

- **Escopo aprovado pelo fundador:** abrir pasta como projeto; explorador nativo somente leitura; arquitetura atual; privacidade (sem rede, telemetria, execução ou persistência desnecessária); arquivos abertos sozinhos como hoje; etapas P0–P5. **As decisões D1–D8 não foram aprovadas junto**: aguardam confirmação, uma a uma.
- **Entregas da P0:** [ADR 0006 (proposta)](docs/decisions/0006-project-explorer.md) com D1–D8 e as decisões técnicas T1–T7; [relatório](docs/benchmarks/bloco-8-p0.md) e resultados brutos; código descartável em `poc/project/` (sem dependências; testes da listagem 6 de 6, clippy sem avisos). Nenhum código de produção, ADR aceito ou dependência alterado.
- **Principais números (Mac de referência, macOS 26.7.3, cache quente):** listar 100 mil entradas: Rust por descritor 42 ms, `FileManager` 200–519 ms; ordem do Finder (só no Swift) em 100 mil nomes: 216 ms (`NSArray`) a 915 ms; expandir 10 mil: ~23 ms em segundo plano + ~58 ms na thread principal; `NSOutlineView` com 100 mil linhas: rolagem p95 1,3 ms, +25 MiB; `AXRows` completo em 100 mil linhas: ~0,28 s; FSEvents com `NoDefer`: ~13 ms; enxurrada de 50 mil arquivos: 85–100 mil eventos, com perdas (`UserDropped`) mesmo com consumidor rápido, por item e por pasta.
- **Riscos registrados:** perdas do FSEvents em enxurradas; marcadores acumulados; `docID` nunca atribuído; raiz apagada depois de movida sem evento; custo da ordem do Finder em pastas enormes; `AXRows` completo; nomes NFC/NFD iguais no `String` do Swift.
- **Não medido (vira ponto de parada nas etapas P3–P5):** cache frio, exFAT e rede, macOS 15, VoiceOver real, pedidos de acesso do macOS, abas nativas por projeto, digitação durante enxurrada.
- **Decisões do fundador sobre a P0 (2026-11-25):**
  - **Aprovadas sem alteração:** D1, D2, D3, D5, D6, D8.
  - **D4, com ajuste:** ocultos visíveis; `.git` e `.DS_Store` fora da navegação normal, visíveis sob pedido; nunca modificar nem excluir ocultos automaticamente.
  - **D7, com ajuste:** `~`, `~/Developer` e `/` podem ser abertas como pastas amplas, com estas condições:
    - abrir não concede confiança;
    - sem indexação nem busca recursiva automática;
    - observação limitada ao necessário para as pastas expandidas;
    - links simbólicos não atravessados automaticamente;
    - permissões e pedidos de acesso do macOS respeitados;
    - limites de recursos e fechar a raiz a qualquer momento;
    - a filtragem de eventos não é garantia absoluta de privacidade.

    A filtragem está documentada no ADR 0006, seção 5.
  - **Requisitos obrigatórios RB1–RB6:**
    - RB1: o FSEvents não é fonte da verdade; perdas provocam reconciliação;
    - RB2: VoiceOver com pastas muito grandes validado na P3;
    - RB3: enxurradas não afetam a digitação nem a responsividade;
    - RB4: nomes identificados pelos bytes originais;
    - RB5: nada obsoleto apresentado como atual;
    - RB6: falhas nunca aparecem como pastas vazias.
  - **T1–T7 (segunda rodada, 2026-11-25):**
    - aprovadas T1, T2, T4, T5, T6 e T7;
    - T7 com ajuste: ~10 atualizações por segundo é referência de agrupamento, não limite rígido; mudanças importantes não esperam;
    - **T3 aprovada só provisoriamente**, até a comparação com o T3-K (kqueue por pasta expandida).
  - **Seção 7 do ADR:** aprovados "Mostrar itens escondidos" (⇧⌘., por janela, sem persistir), o painel Abrir com pastas, "Fechar projeto", pastas antes dos arquivos e o limiar de 300 ms para "verificando". **Tempo de 5 s ajustado:** detecta lentidão ("Demorando…"), não abandona a listagem; permite nova tentativa; nunca mostra resultado parcial como completo, nem demora ou falha como pasta vazia.
  - **Complemento da P0, T3-K** (relatório, seção 7):
    - kqueue recebe **0 avisos e nenhum caminho** na pasta do usuário e em `/` ociosas, contra 65–87 e 48–286 caminhos do FSEvents;
    - nenhuma perda por construção;
    - detecta a raiz apagada depois de movida;
    - 70 despertares numa enxurrada de 50 mil arquivos, com leitura a cada 50 ms;
    - latência 0,33 ms;
    - `O_EVTONLY` não impede ejetar;
    - custo: um descritor por pasta expandida (o limite de um app é 256; a tabela do sistema, 30.720, é compartilhada).

    **Recomendação: kqueue nas pastas amplas e FSEvents nos projetos comuns** (ADR 0006, seção 6.1).
  - **Decisão da T3 (fundador, 2026-11-25):** kqueue por pasta expandida nas pastas amplas e FSEvents nos projetos comuns, com **teto inicial de 1.024 descritores no app inteiro**. Condições:
    - ao atingir o teto, nenhum observador novo aberto em silêncio;
    - a pasta afetada fica "possivelmente desatualizada", com a ação "Atualizar";
    - nada desatualizado apresentado como atual;
    - encerramento correto e liberação dos descritores;
    - reconciliação centralizada no núcleo.

    Registrada no ADR 0006, seção 6.2.
- **Documentação:** ADR 0006 consolidado (status "proposta em consolidação"). `WORKSPACE.md` e `WORKSPACE-consolidacao.md` receberam nota de situação: decisões tomadas, pontos superados e PoC-W substituída pela P0 na parte 1. Os dois passam a ser versionados com o ADR, para que as referências dele não fiquem quebradas.

### Bloco 8, parte 1: fechamento (2026-11-28)

- **Branch:** `bloco-8-projeto`, sem merge nem envio ao remoto. A integração em `main` depende de autorização separada do fundador.
- **Entregue:** abrir pasta como projeto (painel Abrir, Dock, arrastar, Abrir recente); explorador nativo somente leitura com ordem do Finder; nomes em bytes do núcleo à interface; observação por FSEvents nos projetos comuns e kqueue nas pastas amplas, com orçamento de descritores; raiz com identidade (A2) e conferência periódica; vagas reais para chamadas que podem ficar presas (P8, decisões A–E); limite flexível de 2.048 no lançamento (P9); o núcleo guarda a lista de raízes (uma só na parte 1). Etapas, commits e relatórios: [ADR 0006, seção 13.1](docs/decisions/0006-project-explorer.md).
- **Regressão (passo 4, 2026-11-28):** todas as baterias verdes pelo terminal e pelo Finder, inclusive a acessibilidade (45 de 45); a edição mantém as 3 falhas de pixels anteriores à P5; executável final com 0 símbolos de rede ([relatório](docs/benchmarks/bloco-8-passos-1-a-4.md)).
- **Validação manual do fundador (passo 5)** ([roteiro com os registros](docs/benchmarks/bloco-8-roteiro-validacao-manual.md)):
  - **aprovados:** M1 (VoiceOver em 100 mil itens), M3 (Dock, arrastar, Abrir recente), M4 (pastas protegidas), M5 (uso geral);
  - **não validados:** M2 (isolamento de abas com "Combinar todas as janelas") e M6 (desempenho percebido). O fundador não conseguiu reproduzir os testes; **não são reprovações nem defeitos confirmados**. Os critérios 3, 4 e 8 contam com a cobertura automática, sem a validação manual.
- **Limitações de ambiente (passo 6), riscos aceitos pelo fundador:**
  - A1: **não validado no macOS 15**; nenhuma compatibilidade com o macOS 15 é afirmada por este bloco;
  - A2: **SMB sem garantia de suporte**; RB4 em rede (coexistência de NFC e NFD em volume real) **pendente**;
  - A3: medições numa máquina só (Mac mini, macOS 26.7.3).
- **Valores provisórios, sem decisão definitiva:** limites das vagas da P8, reserva de 265 descritores e limite flexível de 2.048.
- **Limitações conhecidas:** com uma chamada presa no kernel, o processo não termina e o volume não é ejetado até o sistema responder (limitação do macOS); uma mudança vista no meio de uma leitura pode ser classificada como remoção mais criação, com o modelo terminando igual ao disco.

### Bloco 4: nota sobre o histórico de commits

Algumas mensagens de commit do bloco 4 descrevem o estado inicial de uma entrega e foram superadas por correções posteriores, registradas nos commits seguintes e nos registros de aprovação acima. O histórico não foi reescrito. Vale o estado descrito neste arquivo:
- `9d4892e` (D1) diz que o Dock abre arquivos; só funcionou com `4997c3a` (o build recriava a pasta do app) e `492dd00` (tipos de código declarados um a um).
- `7333e51` (D3) descreve a barra de busca no `findBarView` do `NSScrollView` e 27 testes de busca; `e2a7b63` passou a barra para o layout da janela (o campo "Substituir por" ficava invisível) e a bateria para 38 testes.
- `f84306b` (D4) diz que o Enter "repete exatamente a indentação"; `69df5c2` acrescentou as regras de chaves pedidas pelo fundador, e `dd8c0e7` corrigiu o primeiro clique numa janela inativa.
- As contagens de testes e as medições citadas em cada mensagem valem para o momento do commit.

## Requisitos obrigatórios em aberto (ADR 0003)

Situação depois do bloco 2: R1 e R2 estão implementados na exibição somente leitura (segmentação de linhas longas e rolagem horizontal). Os critérios que dependem de cursor, tecla e método de entrada, e R3 a R6, ficam para o bloco de edição. Todos são condição para concluir a superfície de texto.

**Decisão do fundador sobre R1 e R3 (2026-11-23):**
- R1 e R3 continuam **pendentes**, com os critérios originais inalterados (R3: tecla abaixo de 2 ms no p99; R1: linha de 100 mil caracteres dentro do orçamento do R3).
- Não aplicar a redução dos segmentos de 4 KiB nem o formato de 8 bits nas camadas.
- Nenhuma nova rodada de otimização sem um gargalo novo, concreto e medido, e sem autorização.

Situação no bloco 3 (2026-11-23): **R3 implementado e pendente.** A renderização incremental existe (camadas por linha, ladrilhos, rolagem sem redesenho), mas a meta de p99 abaixo de 2 ms não foi atingida (ver o registro do E5 acima). R1 depende do mesmo orçamento e também não está concluído na linha de 100 mil caracteres. R5 aprovado no E6. R6 aprovado no E7. R4 fica para quando houver destaque de sintaxe (não concluído). **Atualização (2026-11-25):** R4 aprovado no bloco 6 (S2), integrado em `main`.

| ID | Requisito | Critério |
| --- | --- | --- |
| R1 | Segmentação de linhas muito longas | Linha de 100 mil caracteres dentro do orçamento de R3. **Pendente:** p99 da tecla de 7,2–7,6 ms na linha de 100 mil caracteres; primeira consulta de acessibilidade num trecho ainda não medido, cerca de 110 ms |
| R2 | Rolagem horizontal ou quebra visual de linha | Cursor e janela de candidatos sempre junto ao cursor visível. **Implementado:** rolagem horizontal (bloco 2); cursor visível depois de editar e mover (E3) e `firstRect` junto ao texto marcado também em linha longa rolada (E6), cobertos por testes automatizados. Sem aprovação manual formal deste critério |
| R3 | Renderização incremental | Tecla abaixo de 2 ms (p99). **Pendente:** p99 medido de 3,9 ms (1 e 100 MiB) e 7,2–7,4 ms (linha de 100 mil caracteres) |
| R4 | Destaque preservado durante a composição | Sem perda de cor nem "piscar". **Aprovado no bloco 6 (S2):** testes automatizados e validação manual do fundador (composição, confirmação e cancelamento em japonês dentro de string) |
| R5 | Segmentos e sublinhados do método de entrada | Conforme os atributos de `setMarkedText`. **Aprovado no E6** |
| R6 | Acessibilidade preservada e validada | Bateria automática passando a cada mudança. **Aprovado no E7** (bateria de 45 testes; validação manual com o VoiceOver) |

Critérios de conclusão adicionais:
- verificação no macOS 15: **pendente**;
- validação manual do VoiceOver: aprovada pelo fundador no E7;
- "pressione e segure" e conversão japonesa com teclado real: validação manual do E6 aprovada, com cobertura parcial.

## Pendências que bloqueiam etapas seguintes

| Pendência | Bloqueia | Responsável |
| --- | --- | --- |
| Revisão de segurança das gramáticas do ADR 0004 (fuzzing dos scanners, licenças). **Bloco 6:** licenças conferidas e testes de robustez do scanner do Rust feitos (ver o registro do S1); **fuzzing guiado por cobertura continua pendente**. Fronteira e dependências do bloco 1: [auditadas](docs/engineering/bloco-1-auditoria.md) | Uso do Tree-sitter no produto | Engenheiro de Segurança |
| Ratificar os orçamentos de desempenho (D16) | Critérios de aceitação das fases | Engenheiro de Desempenho |
| Repetir as medições das PoCs no macOS 15 | Conclusão do ADR 0003 | Engenheiro de Desempenho |
| Bloco 8, parte 1: macOS 15 e volumes de rede (RB4 em rede) não validados, riscos aceitos pelo fundador | Afirmar compatibilidade com o macOS 15 ou suporte a SMB | Engenheiro de Desempenho |

## Próximo passo recomendado

**Bloco 8 (projeto, parte 1): concluído na branch `bloco-8-projeto` (2026-11-28).** Aguardando a decisão do fundador sobre a integração em `main` e, separadamente, sobre `coordination/README.md`, `coordination/ownership.md` e `docs/engineering/plan-poc-4-5.md`. A parte 2 do workspace não começa sem escopo aprovado.

Continuam em aberto, com os critérios originais:
- **R1 e R3:** pendentes (ver a decisão do fundador acima).
- **R4:** aprovado no bloco 6.
- **Verificação no macOS 15:** pendente.
- **Fuzzing guiado por cobertura das gramáticas:** pendente (ADR 0004, §8).
- **Paleta de cores do destaque:** aceita provisoriamente; refinamento visual fica para depois.

Outros pontos em aberto:
- Validação manual do VoiceOver nos elementos novos do bloco 4: pendente.
- A PoC-5 continua sem integração.
- O modelo de concorrência do cliente LSP continua pendente.

Nenhuma etapa posterior começa sem respeitar as dependências e os critérios acima.
