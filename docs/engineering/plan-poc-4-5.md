# Plano de execução — PoC-4 e PoC-5 em paralelo

- **Autor:** Engenheiro Principal de Produto (Agente 1)
- **Data:** 2026-11-21
- **Status:** PROPOSTA REVISADA (v2) — direção geral aprovada pelo fundador; ajustes da v2 aguardando aprovação final. Nenhuma implementação foi iniciada.
- **Base:** `AGENT.md`, `AGENT_COORDINATION.md`, `STATE.md`, ADRs 0001–0003, [avaliação de viabilidade](feasibility-review.md) §7 (plano de PoCs aprovado, D20)

## Mudanças da v2

1. Os modelos fixos foram removidos. As responsabilidades agora são definidas por capacidades, e a escolha de quem executa fica em aberto (seção 9).
2. O `rust-analyzer` não será instalado. A ausência dele está registrada como limitação do ambiente, com uma regra para justificar qualquer pedido futuro (seção 3).
3. A gramática Swift foi incluída na PoC-4 (seção 2, critério C4.9).
4. O teste de execução do `Package.swift` foi detalhado: isolado, controlado e reproduzível (seção 3.1).

## 0. Pré-verificações

| Verificação | Resultado |
| --- | --- |
| Último commit | `cbf60a0` — PoC-1 e ADR 0003 |
| Árvore de trabalho | Limpa |
| Arquivo de instruções | `AGENT.md`. **Não existe `AGENTS.md`**: a estrutura proposta no §8 do `AGENT.md` cita esse nome, mas o arquivo real é `AGENT.md` (inconsistência já registrada na avaliação, §2.10) |
| Pasta `coordination/` do protocolo | Ainda não existe. Pela D17, ela é ativada quando houver trabalho paralelo real, que é o caso deste plano |
| Decisões que restringem as PoCs | D7 (Tree-sitter com gramáticas embutidas, conjunto curado), D8 (LSP com confiança de workspace), D9 (sem gramáticas dinâmicas), D14 (só servidores já instalados), D18/D19 (licenças), ADR 0001 (rope `crop`, snapshots), ADR 0002 (núcleo no processo; trabalho pesado fora do caminho crítico, resultados versionados por revisão) |

### Ambiente disponível neste Mac

| Item | Situação |
| --- | --- |
| `sourcekit-lsp` (Swift) | Instalado (Xcode) |
| `clangd` (C/C++) | Instalado (Xcode), Apple clangd 21 |
| `rust-analyzer` | **Não instalado — limitação do ambiente.** Existe só o atalho do rustup; o componente não foi adicionado. A instalação **não está autorizada** neste momento (decisão do fundador, v2) |
| Servidor de TypeScript | **Não instalado** (`node` 26 existe, o servidor não) |
| Crates candidatos | `tree-sitter` 0.27, `tree-sitter-highlight` 0.27, gramáticas `rust`, `typescript`, `md`, `swift`; `lsp-types` 0.97. **Todos MIT** (cumprem a D18) |

## 1. Por que em paralelo

As duas PoCs são independentes:

- nenhuma precisa do resultado da outra;
- nenhuma altera os mesmos arquivos;
- as duas dependem só de decisões já aprovadas (ADRs 0001 e 0002).

O ponto em comum (posições, revisões, resultados que chegam atrasados) é **observado** por ambas e **consolidado depois** pelo Engenheiro de Produto. Nenhuma delas define sozinha o contrato.

## 2. PoC-4 — Tree-sitter e parsing incremental

### Pergunta (avaliação §7)

O parsing incremental em segundo plano, a partir de um snapshot da rope, entrega destaque de sintaxe correto e sem "piscar" dentro de um quadro para edições típicas, sem custo perceptível na thread principal?

### Escopo

1. **Leitura concorrente de snapshots** (pendência do ADR 0001): o parser lê o snapshot da rope em pedaços (`parse_with`), sem copiar o documento, enquanto a thread principal continua editando.
2. **Parsing incremental** com `Tree::edit` + reparse, em documentos de 1 MiB e 100 MiB e numa linha de 100 mil caracteres.
3. **Destaque só do viewport**: consultas limitadas ao intervalo visível.
4. **Sem "piscar"**: enquanto o novo resultado não chega, os estilos anteriores são deslocados pela edição e continuam visíveis. Resultados de revisões antigas são descartados ou reconciliados.
5. **Injeção de linguagem**: bloco de código Rust dentro de Markdown.
6. **Cancelamento**: um reparse em andamento é abandonado quando chega uma edição nova.
7. **Formato do resultado para a renderização**: spans compatíveis com o formato empacotado do ADR 0002. Isso é o **insumo** do contrato de estilos que o R4 do ADR 0003 vai usar, não a decisão final do contrato.

### Gramáticas

Rust, TypeScript, Markdown e **Swift** (aprovado pelo fundador na v2). Todas MIT, compiladas no binário (D7, D9). O relatório registra, para cada gramática, licença, tamanho do código C gerado e qualidade das consultas de destaque disponíveis.

### Fora de escopo

- Destaque semântico vindo do LSP (fica com a PoC-5).
- Dobramento de código, indentação, navegação estrutural.
- Integração com o app AppKit (a PoC-4 roda em Rust puro; a ligação com a renderização entra no design de `RENDERING.md`).
- Carregamento dinâmico de gramáticas (rejeitado pela D9).

### Medições e critérios de conclusão

| ID | Critério | Meta |
| --- | --- | --- |
| C4.1 | Custo na thread principal por edição (aplicar a edição na árvore + criar o snapshot + enviar ao parser) | Comparável à PoC-3: abaixo de ~10 µs (p99) |
| C4.2 | Da edição até os estilos novos disponíveis para o viewport, edição típica em 1 MiB | Abaixo de 8,3 ms (p99) |
| C4.3 | O mesmo em 100 MiB e na linha de 100 mil caracteres | Medido e relatado; sem meta fixa: a PoC mostra se é viável |
| C4.4 | Parsing inicial de 1 MiB e 100 MiB: tempo e memória da árvore | Medido e relatado |
| C4.5 | Correção do incremental | Teste diferencial: depois de N edições aleatórias, a árvore incremental é igual a um parse do zero (mesmo S-expression) |
| C4.6 | Sem "piscar" | Em toda edição, o viewport sempre tem estilos (antigos deslocados ou novos), nunca uma janela sem estilo |
| C4.7 | Concorrência | Edição contínua na thread principal com parsing em paralelo, sem lock no caminho da tecla; resultados de revisões antigas nunca são aplicados |
| C4.8 | Licenças e código nativo | Auditoria das quatro gramáticas (licença, tamanho, código C incluído), para a revisão de segurança |
| C4.9 | Cobertura das gramáticas | Rust, TypeScript, Markdown (com injeção de Rust) e Swift passam em C4.2, C4.5 e C4.6 |

**Entregáveis:**
- código em `poc/syntax/`;
- relatório `docs/benchmarks/poc-4-syntax.md`, com resultados brutos;
- recomendação para a D7 e para o formato de estilos;
- lista de decisões para o fundador.

## 3. PoC-5 — Cliente LSP mínimo e segurança

### Pergunta (avaliação §7)

O ciclo de vida, o cancelamento, a codificação de posições e a **confiança de workspace** funcionam com servidores reais, sem bloquear a edição e sem abrir caminho para execução de código não autorizada?

### Escopo

1. **Cliente mínimo em Rust:**
   - iniciar o processo sem shell, com argumentos explícitos e ambiente controlado;
   - JSON-RPC por stdio, com limites de tamanho de mensagem;
   - `initialize` negociando a codificação de posições (UTF-8 ou UTF-16, LSP 3.17);
   - `didOpen` e `didChange` incremental a partir da rope;
   - `publishDiagnostics`, `completion` e `hover`;
   - `$/cancelRequest`, `shutdown` e `exit`.
2. **Ciclo de vida:** detectar a queda do servidor, reiniciar com espera progressiva (backoff), tempo limite por requisição, e descartar respostas de revisões antigas.
3. **Confiança de workspace (D8):**
   - numa pasta não confiável, **nenhum servidor é iniciado**;
   - numa pasta confiável, inicia;
   - teste que **demonstra o risco real** com o `sourcekit-lsp`, que avalia o `Package.swift` (código Swift) de um projeto. Desenho isolado, controlado e reproduzível na seção 3.1.
4. **Testes de segurança do cliente**, com um servidor falso escrito na própria PoC:
   - mensagens malformadas ou gigantes;
   - `Content-Length` inconsistente;
   - servidor que trava;
   - servidor que inunda o cliente com mensagens;
   - queda no meio de uma requisição;
   - binário do servidor localizado *dentro* do workspace (sequestro de `PATH`);
   - variáveis de ambiente sensíveis que não podem vazar para o processo filho.
5. **Modelo de concorrência:** comparar threads com canais e um runtime assíncrono, medindo custo e complexidade. **A PoC recomenda; a escolha é uma decisão arquitetural** que vai ao fundador em ADR.
6. **Privacidade:** confirmar que o cliente não faz nenhum acesso à rede, e documentar o que cada servidor testado pode fazer por conta própria (por exemplo, resolver dependências).

### Servidores

`sourcekit-lsp` e `clangd`, já instalados.

**Limitação do ambiente: sem `rust-analyzer`.** A PoC-5 não testa o servidor mais usado por quem programa em Rust, nem a forma como ele executa scripts de build e macros procedurais. O risco de execução de código do projeto continua coberto pelo `sourcekit-lsp` (seção 3.1). O relatório registra a ausência e o que ela deixa sem resposta.

**Regra:** se algum teste mostrar que depende de fato do `rust-analyzer`, a PoC **não o instala**. Ela registra um `DEPENDENCY_REQUIRED` com a justificativa (qual pergunta fica sem resposta e por que os outros servidores não a respondem), e o fundador decide.

### Fora de escopo

- Interface da confiança de workspace (diálogo, persistência da escolha): a PoC só implementa e testa o bloqueio no núcleo.
- Instalação de servidores (adiada pela D14).
- Destaque semântico, renomear, ações de código, importações automáticas.

### Medições e critérios de conclusão

| ID | Critério | Meta |
| --- | --- | --- |
| C5.1 | Confiança de workspace | Cenários A, B e C da seção 3.1, 5 de 5 execuções corretas em cada |
| C5.2 | Ciclo de vida | Matar o servidor no meio de uma requisição: o cliente detecta, a requisição falha com erro tipado, o reinício segue a espera progressiva, e a edição nunca bloqueia |
| C5.3 | Cancelamento e respostas antigas | Respostas de revisões superadas nunca são aplicadas (teste determinístico com o servidor falso) |
| C5.4 | Posições | Diagnósticos e conclusão em linhas com emoji e CJK, em UTF-8 e em UTF-16, coincidem com a rope (teste com os dois servidores reais) |
| C5.5 | Robustez do protocolo | Todos os casos do item 4 do escopo tratados sem pânico, sem travar e sem consumo de memória sem limite |
| C5.6 | Custo na thread principal | Enviar um `didChange` não bloqueia: medição comparável à PoC-3 |
| C5.7 | Rede e ambiente | O cliente não abre conexões; o processo filho recebe só as variáveis de ambiente de uma lista de permitidas |
| C5.8 | Revisão de segurança | **Obrigatória**: o Engenheiro de Segurança (Agente 8) revisa o modelo de ameaças e os resultados. Ele pode bloquear a conclusão (`AGENT_COORDINATION.md` §8) |

**Entregáveis:**
- código em `poc/lsp/`;
- relatório `docs/benchmarks/poc-5-lsp.md`;
- modelo de ameaças do cliente LSP;
- recomendação para a D8 e para o modelo de concorrência;
- lista de decisões para o fundador.

### 3.1. Teste de execução do `Package.swift` (desenho detalhado)

**O que o teste demonstra.** Abrir um projeto SwiftPM com o `sourcekit-lsp` faz o código do `Package.swift` ser executado. O bloqueio de confiança do Orka impede essa execução até o usuário confiar na pasta.

**O que o teste não pretende demonstrar.** Que o código executado seria perigoso. O código de teste é inofensivo por construção: o objetivo é **provar que a execução acontece** e que o bloqueio a impede, não simular um ataque.

#### a) O código que será executado: fixo, mínimo e revisado

- Um único projeto de teste versionado: `poc/lsp/fixtures/manifest-probe/`, com um `Package.swift` e um arquivo-fonte vazio.
- O manifesto declara um pacote **sem dependências**, o que dispensa acesso à rede para resolver pacotes.
- A única ação extra do manifesto é **gravar um arquivo-marcador com um token** dentro do diretório de saída da execução (item b).
- O manifesto não inicia processos, não abre conexões e não lê nenhum arquivo, exceto as variáveis de ambiente do próprio teste.
- O conteúdo fica limitado a cerca de 15 linhas, para caber numa revisão completa.
- **Revisão antes da primeira execução:** o Engenheiro de Segurança revisa o manifesto, o perfil de sandbox e o roteiro antes de qualquer execução. A revisão fica registrada no relatório. Qualquer alteração posterior no fixture exige nova revisão.

#### b) Isolamento de cada execução

1. **Cópia descartável.** Cada execução copia o fixture para um diretório temporário novo, criado pelo próprio teste. O repositório nunca é aberto pelo servidor, e a cópia é removida no fim, com proteção contra caminho vazio.
2. **Token por execução.** O roteiro gera um token aleatório e o passa ao manifesto. O marcador só conta como evidência se tiver o token daquela execução, o que elimina falsos positivos de execuções anteriores.
3. **Ambiente mínimo do processo filho.** O `sourcekit-lsp` recebe só uma lista de variáveis permitidas:
   - `PATH` restrito ao sistema e ao toolchain do Xcode;
   - um `HOME` temporário, para que caches e configurações do SwiftPM não toquem nos do usuário;
   - o diretório de saída e o token do teste.

   Nenhuma outra variável do ambiente do usuário passa ao processo.
4. **Artefatos de build dentro da cópia.** A configuração de projeto do `sourcekit-lsp` aponta o diretório de build do SwiftPM para dentro da cópia temporária.
5. **Sandbox do macOS como camada extra.** O servidor roda sob um perfil de sandbox (`sandbox-exec`) que **nega rede** e **só permite gravar** na cópia temporária e no `HOME` temporário.
   - A calibração (item c) confirma que o `sourcekit-lsp` funciona sob esse perfil.
   - Se não funcionar, a limitação é registrada, e as camadas 1 a 4 continuam valendo.
   - O `sandbox-exec` está marcado como obsoleto pela Apple: serve para o teste, não como mecanismo do produto.
6. **Limites de tempo e limpeza.** Cada cenário tem tempo limite. No fim, o roteiro encerra o servidor e todos os processos filhos dele (o SwiftPM cria processos para avaliar o manifesto) e confirma que nenhum ficou rodando.

#### c) Calibração, antes dos cenários

O próprio SwiftPM avalia manifestos dentro de um sandbox no macOS, que restringe onde o manifesto pode gravar. Antes dos cenários, o roteiro roda `swift package dump-package` na cópia temporária, sem o `sourcekit-lsp`, para confirmar que o marcador é gravado no lugar previsto.

**Se o sandbox do SwiftPM impedir a gravação**, o teste usa uma evidência sem efeito colateral em disco: o manifesto **calcula o nome do alvo a partir do token** da execução. A evidência passa a ser o próprio `sourcekit-lsp` reportar esse alvo, por exemplo em diagnósticos ou nas informações de build do arquivo. Só a execução do manifesto produz esse nome. A alternativa usada fica registrada no relatório.

Esse comportamento do sandbox do SwiftPM também é um **achado relevante** para o modelo de ameaças: ele limita o que um manifesto consegue fazer, mas não cobre plugins de build nem a compilação do código do projeto. Esses ficam fora do teste e entram no relatório como risco não coberto.

#### d) Cenários

| Cenário | Estado da pasta | Resultado esperado |
| --- | --- | --- |
| A | Não confiável | O cliente recusa iniciar o servidor com erro tipado. **Nenhum** processo `sourcekit-lsp` existe (verificado pela lista de processos filhos). Nenhum marcador com o token |
| B | Confiável | O servidor inicia, e o marcador com o token aparece (ou o alvo com o nome derivado do token). Prova que o manifesto foi executado |
| C | Confiança revogada durante a sessão | O cliente encerra o servidor e todos os processos filhos; uma nova abertura volta ao comportamento do cenário A |

#### e) Reprodutibilidade

- Um comando único roda calibração e cenários, com saída em tabela no formato dos validadores da PoC-1.
- Cada cenário roda **5 vezes**, com tokens diferentes. O critério C5.1 exige 5 de 5 resultados corretos.
- O relatório registra a versão do `sourcekit-lsp`, do Xcode e do macOS, o perfil de sandbox usado e a alternativa de evidência aplicada.

## 4. Dependências

```text
ADR 0001 (rope, snapshots) ──┬──> PoC-4 ──┐
ADR 0002 (fronteira, revisões)┤            ├──> Consolidação (Eng. de Produto) ──> Base técnica (Passo 4)
                              └──> PoC-5 ──┘                                   └─> RENDERING.md (R4 usa o resultado da PoC-4)
```

- PoC-4 e PoC-5 não dependem uma da outra.
- **A consolidação depende das duas.** Ela define, com aprovação do fundador, o contrato comum de resultados do mecanismo de linguagem (revisão, posições, estilos, diagnósticos).
- **Nenhuma PoC altera ADR aprovado.** Se uma delas mostrar que uma decisão aprovada não se sustenta, ela para e registra um `ARCHITECTURE_CHANGE_REQUEST` (P1), em vez de adaptar a decisão por conta própria.

## 5. Propriedade dos arquivos e isolamento

Conforme `AGENT_COORDINATION.md` §16–17: cada PoC trabalha num **worktree e branch próprios**, e cria e edita **só** os arquivos do seu escopo.

| Escopo | Tarefa | Responsável | Acesso |
| --- | --- | --- | --- |
| `poc/syntax/`, `docs/benchmarks/poc-4-*` | POC-4 | Engenheiro de Linguagem (Agente 4) | Escrita exclusiva |
| `poc/lsp/`, `docs/benchmarks/poc-5-*` | POC-5 | Engenheiro de Linguagem (Agente 4), com revisão do Engenheiro de Segurança (Agente 8) | Escrita exclusiva |
| `STATE.md`, `docs/engineering/feasibility-review.md`, `docs/decisions/`, `poc/README.md`, `.gitignore`, `coordination/` | Integração | Engenheiro de Produto | Só na integração; as PoCs **leem**, não editam |
| `poc/buffer/`, `poc/ffi/`, `poc/render/` | — | — | Somente leitura (as PoCs podem copiar trechos, não editar) |

**Branches:** `poc/4-syntax` e `poc/5-lsp`, a partir de `cbf60a0`.

**Registro:** ao iniciar, crio `coordination/ownership.md` com as duas reservas ativas, e um registro por tarefa em `coordination/tasks/`. O registro fica mínimo: estado, escopo, checkpoint se houver interrupção.

## 6. Eventos de coordenação previstos

| Situação | Evento | Prioridade |
| --- | --- | --- |
| Um servidor executa código do projeto sem confiança concedida, ou o cliente vaza ambiente ou rede | `SECURITY_ALERT` | **P0**: interrompe a PoC-5 e avisa o fundador |
| Uma PoC precisa mudar algo decidido num ADR | `ARCHITECTURE_CHANGE_REQUEST` | P1 |
| Uma PoC precisa de dependência fora da D18 (licença não permissiva) | `DEPENDENCY_REQUIRED` | P1 |
| Uma PoC precisa editar arquivo fora do seu escopo | `SCOPE_CHANGE_REQUEST` | P2 |
| Conclusão | `TASK_COMPLETED` | P3, consolidado no relatório final |

## 7. Integração e validação

1. Cada PoC termina no estado `READY_FOR_INTEGRATION`, com testes passando, relatório e checkpoint final.
2. **Revisão independente:**
   - PoC-5: revisão do Engenheiro de Segurança (obrigatória, C5.8);
   - PoC-4: revisão do Engenheiro de Desempenho sobre a metodologia e os números.
3. **Integração uma de cada vez** (§18.3), primeiro a que terminar antes. Antes de qualquer merge, peço sua autorização e conferimos juntos o diff e os testes.
4. Depois das duas, faço a consolidação: atualizo `STATE.md`, a tabela de decisões e as perguntas ao fundador.

## 8. Decisões do fundador

### Resolvidas na revisão (v2)

| Questão | Decisão |
| --- | --- |
| Modelos e agentes | Nenhum modelo ou agente fixo no plano. Responsabilidades por capacidade; a escolha fica em aberto e é feita a cada ciclo (seção 9) |
| `rust-analyzer` | **Não instalar agora.** Ausência registrada como limitação do ambiente. Qualquer necessidade real exige justificativa antes de pedir a instalação (seção 3) |
| Gramática Swift | **Aprovada** na PoC-4, junto de Rust, TypeScript e Markdown |
| Servidor de TypeScript | Não instalar (recomendação mantida) |

### Mantidas do plano aprovado

Paralelismo controlado, um worktree e uma branch por PoC, propriedade exclusiva dos arquivos, integração **uma de cada vez e só com autorização do fundador**.

### Em aberto

| Questão | Opções |
| --- | --- |
| Modo de execução | Duas sessões paralelas, cada uma no seu worktree (recomendado), ou as duas em sequência nesta sessão. Nos dois casos, as regras de isolamento e propriedade valem igual |

## 9. Responsabilidades e capacidades necessárias

O plano **não pressupõe nenhum modelo nem agente específico**. As responsabilidades são definidas pelas capacidades que cada tarefa exige. A escolha concreta de quem executa (agente, modelo, pessoa) é feita pelo fundador no início de cada ciclo, conforme o adendo do `AGENT.md`, e pode mudar sem alterar este plano.

| Tarefa | Papel responsável | Capacidades necessárias | Revisão independente | Complexidade |
| --- | --- | --- | --- | --- |
| PoC-4 — implementação e medições | Engenheiro de Linguagem (Agente 4) | Rust, Tree-sitter (API, consultas, injeções), concorrência sem lock, metodologia de benchmark | Engenheiro de Desempenho (Agente 5): metodologia e números | Média |
| PoC-5 — cliente LSP e testes de robustez | Engenheiro de Linguagem (Agente 4) | Protocolo LSP e JSON-RPC, gerenciamento de processos no macOS, programação concorrente, testes com servidor falso | Engenheiro de Segurança (Agente 8), **obrigatória** | Média-alta |
| PoC-5 — modelo de ameaças, revisão do fixture e dos resultados | Engenheiro de Segurança (Agente 8) | Segurança de aplicações, isolamento de processos, sandbox do macOS, cadeia de suprimentos | Engenheiro de Produto (Agente 1) | Alta |
| Consolidação e contrato comum do mecanismo de linguagem | Engenheiro de Produto (Agente 1) | Arquitetura de sistemas, integração entre núcleo, renderização e LSP | Fundador | Alta |

**Critério para escolher quem executa:** tarefas cujo resultado fixa decisões difíceis de reverter (modelo de ameaças, consolidação do contrato) pedem a maior capacidade de raciocínio disponível no momento. Tarefas delimitadas por critérios objetivos e medidos (C4.x, C5.x) admitem uma opção mais econômica, desde que a revisão independente prevista seja mantida. A recomendação concreta é feita na hora, com o que estiver disponível.

## 10. Riscos

| Risco | Mitigação |
| --- | --- |
| O teste de confiança executa código de verdade (`Package.swift`) | Fixture mínimo e revisado antes da primeira execução; cópia descartável; token por execução; ambiente e `HOME` isolados; sandbox sem rede e com escrita restrita; limpeza dos processos (seção 3.1) |
| O `sourcekit-lsp` tenta resolver dependências pela rede | Projeto sem dependências e rede negada pelo sandbox; o comportamento observado é registrado (C5.7) |
| O sandbox do SwiftPM impede o marcador | Calibração antes dos cenários e evidência alternativa sem efeito em disco (seção 3.1 c) |
| Ausência do `rust-analyzer` deixa uma pergunta sem resposta | Registrada como limitação; pedido de instalação só com justificativa (seção 3) |
| Divergência entre as PoCs sobre posições e revisões | Esperada e desejável: as duas registram o que observaram, e a consolidação decide com você |
| Medições de desempenho em paralelo se contaminam | Os benchmarks finais de cada PoC rodam com a outra parada, e o relatório registra isso |
