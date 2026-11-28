# ADR 0007 — Projeto, parte 2: regras de exclusão, índice de caminhos e abertura rápida

- **Status:** **ACEITO** (aprovada pelo fundador em 2026-11-28).
  - Recorte da parte 2 aprovado pelo fundador em 2026-11-28: "Encontrar arquivos no projeto" (seção 2).
  - Decisões aprovadas pelo fundador em 2026-11-28, antes da redação: base da branch em `355ae99` (Q10); separação entre exclusão visual e exclusão de indexação, com o comportamento ao expandir manualmente uma pasta excluída (Q5); referência de fidelidade por `git check-ignore --no-index`, inclusive com arquivos rastreados (Q3); sensibilidade a maiúsculas pela característica real do volume, nunca por configuração do Git (Q3); resultados parciais permitidos durante a construção, sempre identificados (Q11); os quatro estados do índice (Q11).
  - Revisão do texto (fundador, 2026-11-28): aprovadas a **prioridade do explorador com vez garantida para o índice** (Q7, seção 7) e o **comportamento da leitura do índice presa** (seção 7, Q11), com as precisões do fundador sobre a contagem das preterições e a reconciliação dos eventos recebidos durante a suspensão.
  - As demais decisões (Q1, Q2, Q4, Q6–Q9) fazem parte do recorte consolidado apresentado ao fundador e ficam confirmadas com a aprovação deste texto.
- **Data:** 2026-11-28
- **Proposta por:** Engenheiro Principal de Produto
- **Base:**
  - [ADR 0006](0006-project-explorer.md) (parte 1, concluída na branch `bloco-8-projeto`, seção 13), que este ADR estende sem reabrir;
  - ADRs [0002](0002-rust-swift-boundary.md) (fronteira) e [0005](0005-workspace-trust.md) (raízes amplas);
  - análise do workspace: [consolidação](../engineering/WORKSPACE-consolidacao.md), seções 7, 8 e 11 (D-W16 a D-W38).
- **Evidência:** ainda não há medições próprias desta parte. Os números de referência vêm da parte 1 (P0, P5, P6, P9). As medições do índice são ponto de parada da E3 (seção 11).

## 1. Contexto

A parte 1 abre uma pasta como projeto e mostra a árvore, mas encontrar um arquivo ainda exige expandir pastas uma a uma. A abertura rápida por nome é a lacuna de maior peso no uso diário e serve à "navegação de código", um dos quatro eixos do produto. Ela depende de duas peças que as partes seguintes também vão usar:
- **regras de exclusão** (`.gitignore`), sem as quais pastas geradas (`target/`, `node_modules/`) dominam o índice e os resultados;
- **um índice de caminhos do projeto**, na memória, mantido pela observação que a parte 1 já tem.

A busca global (parte 3) e as operações de arquivo (parte 4) reaproveitam essas duas peças e ficam fora desta parte.

## 2. Escopo da parte 2

**Dentro:**
1. **Regras de exclusão no núcleo:** os `.gitignore` da árvore do projeto, com o mecanismo de regras próprio (Q1, Q2).
2. **Explorador:** itens excluídos visíveis, esmaecidos e expansíveis, com a regra explicada (Q5).
3. **Índice de caminhos, só nos projetos comuns:** percurso recursivo em segundo plano, atualizado pelos eventos que já chegam, só na memória (Q6, Q7).
4. **Abertura rápida** (⇧⌘O): painel com campo e lista, documentos abertos primeiro, correspondência aproximada no núcleo (Q8, Q9).
5. **Estados do índice:** construindo, disponível, incompleto e indisponível (Q11).

**Fora (adiado, não descartado):**
- busca global (parte 3);
- operações de arquivo (parte 4, depois de investigação própria de segurança);
- restauração de projetos, várias raízes visíveis, divisões, várias janelas do mesmo projeto, quatro camadas, confiança e LSP (como na parte 1);
- configuração global do Git (`core.excludesFile`), `.git/info/exclude` e `.ignore`/`.rgignore`;
- itens excluídos na abertura rápida (D-W28) e navegação por caminho digitando `/` (D-W29);
- exclusões nativas do fluxo do FSEvents (até 8 pastas; ADR 0006, T3);
- heurísticas para pastas pesadas sem `.gitignore` (D-W22, continua aberta);
- histórico da abertura rápida.

**Inalterado:**
- Tudo o que a parte 1 decidiu (ADR 0006), salvo a extensão explícita da seção 5.2 do ADR 0006 descrita na Q6.
- Arquivos abertos sozinhos se comportam como hoje.
- Pastas amplas: nenhuma indexação automática (D7).

## 3. Requisitos

Os requisitos RB1 a RB6 do ADR 0006 valem também para o índice e para a abertura rápida:
- **RB1:** os eventos não são a fonte da verdade do índice; perda de eventos refaz o percurso.
- **RB3:** a construção e a atualização do índice e a correspondência por tecla não afetam a digitação nem a responsividade.
- **RB4:** nomes em bytes no núcleo e no índice; o texto exibido é derivado.
- **RB5:** **nenhum resultado parcial é apresentado como completo, e nenhum resultado obsoleto é apresentado como atual** (Q11).
- **RB6:** pasta que não pôde ser lida nunca vira "sem arquivos"; vira índice incompleto, com o motivo.

## 4. Decisões

### Q1 — Fontes de regras (D-W16, D-W17, D-W19)

- **Decisão:** só os arquivos `.gitignore` dentro da árvore do projeto. Dentro de cada pasta, vale a semântica do Git: o `.gitignore` mais fundo vence e, dentro de um arquivo, vence o último padrão.
- **Aplicadas também sem repositório Git** (D-W17). O explorador não diz "ignorado pelo Git", e sim "corresponde a uma regra de exclusão" (consolidação, 8.1).
- **Fora:** configuração global (G1, D-W16), `.git/info/exclude`, `gitdir:` nunca seguido (D-W19). O `.git` em si continua ocultado pelo Puga (D4).
- **Leitura dos arquivos de regras como entrada não confiável:**
  - aberto a partir do descritor da pasta (`openat`) com `O_NOFOLLOW | O_NONBLOCK`; só arquivo regular;
  - limites provisórios: **256 KiB** por arquivo e **10 mil padrões** por arquivo;
  - acima do limite, o arquivo inteiro é desconsiderado (nunca aplicado pela metade), e o índice fica **incompleto**, com o motivo (Q11);
  - padrão inválido é ignorado sozinho, como no Git;
  - a listagem que encontra um `.gitignore` lê o arquivo na mesma operação, com as vagas da P8 (seção 7).

### Q2 — Mecanismo de regras (D-W20, D-W38)

- **Decisão:** mecanismo próprio no núcleo (I4), **sem dependência nova**.
- **Correspondência linear:** sem retrocesso exponencial com `*` e `**`; padrões patológicos têm teste de tempo.
- **Em bytes:** o padrão e o nome são comparados em bytes, sem normalização Unicode (como no Git). A única dobra é a de maiúsculas, quando o volume não diferencia (Q3).
- **Sintaxe coberta:** `*`, `?`, intervalos `[...]`, `**` (começo, meio, fim), âncora por `/` no começo ou no meio, `/` final só para pastas, `!` (negação), `\` (escape), comentários, espaços finais e a regra "a negação não traz de volta o que está numa pasta excluída".
- **Geração das regras:** cada mudança num `.gitignore` incrementa a geração do conjunto de regras do projeto; resultados calculados com uma geração antiga são descartados (como a geração do projeto na T5).

### Q3 — Referência de fidelidade e sensibilidade a maiúsculas (D-W21)

**Referência nos testes:**
- `git check-ignore --no-index -v --non-matching`, executado **só no ambiente de testes**. O produto nunca executa o Git.
- O `--no-index` dá a semântica do Puga, que não lê o índice do Git. Por isso, os repositórios de teste incluem **arquivos rastreados que casam com regras** (`git add -f`): o Puga e a referência devem classificá-los como excluídos.
- Um teste separado registra a divergência em relação ao `check-ignore` comum, que não informa arquivos rastreados (D-W18, Q4).
- O `-v` dá o arquivo e a linha da regra que casou. A dica do explorador também é comparada com a referência, não só o veredito.
- **Isolamento:** cada execução usa `GIT_CONFIG_NOSYSTEM=1`, `GIT_CONFIG_GLOBAL=/dev/null`, `core.excludesFile` vazio e `.git/info/exclude` vazio, para que a referência aplique só as fontes da Q1.
- Além da referência, uma **tabela fixa de casos** no núcleo, que roda sem o Git.

**Sensibilidade a maiúsculas (aprovada pelo fundador em 2026-11-28):**
- A comparação de regras **acompanha a sensibilidade real do volume**: sem diferenciar maiúsculas onde o volume não diferencia (o APFS padrão); diferenciando onde ele diferencia.
- **A detecção reflete a característica real do volume e nunca depende de configuração do Git** que o usuário possa alterar. O `core.ignoreCase` não é lido.
- **Como:** `fpathconf(descritor, _PC_CASE_SENSITIVE)` no descritor da pasta que está sendo listada. Se falhar, a capacidade `VOL_CAP_FMT_CASE_SENSITIVE` por `fgetattrlist`, que o núcleo já usa. O resultado fica guardado por volume (identificador do dispositivo) dentro do projeto e é obtido de novo quando o volume é remontado (identidade da T6).
- **Se as duas consultas falharem:** a comparação passa a não diferenciar maiúsculas (o padrão do macOS) e o índice fica **incompleto**, com o motivo "sensibilidade do volume desconhecida". Nunca se apresenta essa classificação como certa.
- **Testes:** volume padrão (não diferencia) e imagem APFS que diferencia maiúsculas, criada no teste sem `sudo` como na P1. Em cada um, a referência roda com `core.ignoreCase` fixado explicitamente com o valor real do volume, e a falha da consulta é simulada.

### Q4 — Arquivos rastreados que casam com regras (D-W18)

- **Decisão:** aceitar a divergência em relação ao Git. O Puga não lê o índice do Git, então um arquivo rastreado que casa com uma regra fica esmaecido no explorador e fora do índice.
- **Mitigação:** a dica mostra a regra (arquivo e linha). Abrir o arquivo continua funcionando normalmente.
- A leitura do índice do Git fica para a integração com o Git (adiada).

### Q5 — Exclusão visual e exclusão de indexação (D-W24)

São **duas propriedades separadas** de cada item, calculadas pelo mesmo classificador no núcleo:

| Categoria | Explorador | Índice |
| --- | --- | --- |
| Normal (inclusive ocultos com ponto, como `.env`, quando nenhuma regra os exclui) | Visível, sem marca | Indexado: só nome e caminho, nunca conteúdo |
| Excluído por regra | Visível, **esmaecido**, expansível; dica com a regra | **Não indexado**; o percurso não entra |
| Ocultado pelo Puga (`.git`, `.DS_Store`, D4) | Fora da navegação; visível sob pedido (⇧⌘.) | **Nunca** indexado, nem com ⇧⌘. ligado |
| Link simbólico | Aparece como link, sem expandir (T1) | O nome entra no índice; o destino nunca é seguido |

**Expandir manualmente uma pasta excluída (aprovado pelo fundador em 2026-11-28):**
1. A pasta é listada como qualquer pasta da parte 1: só os filhos diretos, em segundo plano, pelas vagas da P8.
2. Os filhos **herdam a exclusão** e aparecem esmaecidos. Como no Git, uma negação não traz de volta o que está numa pasta excluída, e os `.gitignore` dentro dela não são lidos.
3. **Nenhum percurso recursivo começa.** Expandir não acrescenta nada ao índice; só a árvore muda.
4. A observação segue a parte 1: nos projetos comuns, os eventos de dentro dela atualizam a árvore enquanto ela estiver expandida e são descartados pelo índice.
5. Abrir um arquivo de lá funciona normalmente: excluído continua sendo do projeto (consolidação, 8.1). Enquanto estiver aberto, ele aparece na abertura rápida, na seção de documentos abertos.

**Mudança num `.gitignore`:**
- as pastas expandidas são reclassificadas (cerca de 1 s, como as mudanças externas da parte 1);
- no índice, uma subárvore que passou a ser excluída é removida, e uma que deixou de ser é percorrida, só ela;
- a geração das regras (Q2) descarta resultados calculados antes.

**Visual:**
- Excluídos com o nome em cor secundária (esmaecido). Ocultos sem marca, como hoje.
- VoiceOver: "corresponde a uma regra de exclusão" no rótulo; a regra como ajuda.
- Dica ao passar o ponteiro: "Corresponde à regra `target/` em `.gitignore`, linha 3".

**Pastas amplas:** a classificação visual vale para as pastas expandidas (custa só a leitura dos `.gitignore` das pastas listadas). Não há índice (Q11, indisponível).

**Regra única dos ocultados pelo Puga:** hoje a lista `.git`/`.DS_Store` está no Swift (`ProjectTree`). O índice precisa dela no núcleo; a definição passa para o núcleo e o Swift a consome, **sem mudar o comportamento da parte 1**.

### Q6 — Extensão da seção 5.2 do ADR 0006: eventos fora das pastas expandidas

- **Nos projetos comuns com índice**, um evento do FSEvents cujo caminho está abaixo da raiz, fora das pastas expandidas, deixa de ser descartado se cair numa pasta indexada. O tratamento continua na fila própria do FSEvents, em bytes, e faz só isto:
  1. procura a pasta que contém o item no índice, em bytes;
  2. se for uma pasta indexada, **só o identificador interno dessa pasta** entra no conjunto de pastas do índice a reler. O caminho do evento não é copiado;
  3. se o item for um `.gitignore` numa pasta indexada, a pasta é marcada também para reler as regras (Q2);
  4. se a pasta não estiver indexada (dentro de pasta excluída, dentro de `.git`, fora da raiz), o evento é **descartado inteiro**, como hoje.
- Os sinais de controle (perda, `MustScanSubDirs`, `RootChanged`) seguem o ADR 0006 e, no índice, levam ao estado **construindo** (Q11).
- **Nada é persistido** (D6). Nenhum caminho vai para log ou contagem por caminho.
- **Pastas amplas: inalteradas.** Kqueue por pasta expandida, sem caminhos, sem índice.
- **Limite desta garantia** (como no ADR 0006, 5.4): o índice guarda na memória os nomes e caminhos do projeto que o usuário abriu. É minimização, não isolamento.
- **Consequência:** os eventos de pastas excluídas (`target/`) continuam chegando ao processo, porque as exclusões nativas do fluxo ficaram fora. São descartados no primeiro passo, sem trabalho de índice. O RB3 é medido de novo com o índice ativo (E3).

### Q7 — Limites do índice

- **Entradas:** limite provisório de **250 mil**, confirmado ou ajustado pelas medições da E3, com aprovação do fundador. Ao atingir o limite, o percurso para e o índice fica **incompleto**, com o motivo e a contagem; nunca em silêncio.
- **Volumes:** o percurso **não atravessa pontos de montagem** (dispositivo diferente do da raiz). Uma pasta de outro volume dentro do projeto aparece no explorador normalmente, mas não é indexada. É uma regra do índice, não uma falha: não torna o índice incompleto, e a abertura rápida a informa ("Pastas de outro volume não são indexadas").
- **Concorrência:** o percurso usa as vagas da P8 (seção 7) com no máximo **1 operação por projeto**. O explorador tem prioridade, com **vez garantida** para o índice, para que ele nunca fique parado indefinidamente (regras na seção 7.1).
- **Leitura presa:** o percurso é suspenso, sem abandono e sem tentativa paralela, e retoma sozinho quando a chamada volta (seção 7.2).
- **Memória:** medida na E3 (100 mil arquivos) e registrada. Nenhum limite de memória é decidido antes da medição.

### Q8 — Conteúdo da abertura rápida (D-W28, D-W29)

- **Seções:** documentos abertos primeiro (inclusive arquivos excluídos que estejam abertos e documentos externos, marcados como externos); depois o índice do projeto.
- **Itens excluídos por regra:** fora dos resultados do índice nesta parte (D-W28 adiada).
- **Navegação por caminho** (`/`): fora desta parte (D-W29 adiada).
- **Correspondência, no núcleo:**
  - aproximada por subsequência, sem diferenciar maiúsculas na busca (a dobra Unicode de minúsculas da biblioteca padrão do Rust, sem dependência);
  - o Swift envia a consulta em NFC e NFD (`precomposedStringWithCanonicalMapping` e `decomposedStringWithCanonicalMapping`); o núcleo aceita a correspondência por qualquer das duas. Os nomes do índice continuam em bytes (RB4); a forma exibida é derivada;
  - pontuação: começo do nome, começo de palavra (separadores `_`, `-`, `.`, espaço, mudança de maiúscula), trechos contíguos, nome antes de caminho, caminho mais curto;
  - empate pela ordem dos bytes do caminho relativo. A ordem do Finder não se aplica aqui (ADR 0006, T2: "a abertura rápida terá ordem própria").
  - **limite de 100 resultados** por consulta (provisório), com o total de correspondências informado;
  - cada tecla cancela a consulta anterior; a correspondência roda fora da thread principal.
- **Abrir:** Return abre como aba do projeto (ou traz a aba existente para a frente), como o clique da parte 1; ⌘Return revela o item na barra lateral.
- Nada da consulta é guardado, registrado em log ou persistido.

### Q9 — Atalho e lugar (D-W32, parcial)

- **Arquivo → Abrir rapidamente…**, **⇧⌘O** (o atalho do Xcode; livre no Puga).
- Painel flutuante ligado à janela do projeto: campo de busca e lista de resultados (nome em destaque, caminho relativo em cor secundária), com o estado do índice sempre visível (Q11).
- Fora de uma janela de projeto, o item fica desabilitado.
- Teclado: setas movem a seleção; Return abre; Esc fecha.
- VoiceOver: campo com rótulo; cada linha lida como "nome, caminho"; mudanças de estado do índice anunciadas (por exemplo, "Índice disponível").

### Q10 — Base da branch (aprovada pelo fundador em 2026-11-28)

- A branch `bloco-8-parte-2` parte de `355ae99` (fechamento da parte 1). A integração em `main` não é exigida para começar.
- A parte 2 só acrescenta commits depois de `355ae99`, sem reescrever o histórico, para que a parte 1 continue podendo ser integrada sozinha.
- Qualquer correção da parte 1 descoberta durante a parte 2 vira um commit próprio, identificado como tal, e é apresentada ao fundador antes.

### Q11 — Estados do índice (aprovados pelo fundador em 2026-11-28)

O estado fica no núcleo, é a única fonte e chega ao Swift pela fronteira. A abertura rápida sempre o mostra, no painel e no VoiceOver.

| Estado | Quando | Resultados na abertura rápida |
| --- | --- | --- |
| **Construindo** | Primeiro percurso; percurso refeito depois de perda de eventos, `MustScanSubDirs` ou `RootChanged`; releitura incremental que passou de 300 ms | Mostrados com a marca **"Parcial, indexando…"** e a contagem até o momento. A seleção é preservada quando o percurso termina |
| **Disponível** | Percurso completo, sem pastas com erro, abaixo do limite, com os eventos aplicados (mesma garantia de cerca de 1 s do explorador) | Sem marca |
| **Incompleto** | O percurso terminou, mas faltou parte: limite de entradas (Q7); pastas sem permissão ou com erro de leitura; `.gitignore` acima do limite (Q1); sensibilidade do volume desconhecida (Q3); volume sem avisos confiáveis (o explorador mostraria "possivelmente desatualizada"). **Ou o percurso está suspenso** porque uma leitura passou de 5 s (seção 7.2) | Mostrados com **"Índice incompleto"**, o motivo e a quantidade de pastas não lidas, mais a ação "Tentar de novo". **Percurso suspenso:** motivo "O volume não responde", aviso de que os resultados podem estar desatualizados, e "Aguardando o volume" no lugar de "Tentar de novo" |
| **Indisponível** | Pasta ampla (D7); raiz perdida ou volume indisponível; projeto encerrado | **Nenhum resultado do índice**; só os documentos abertos, com o motivo (por exemplo, "Índice indisponível em pasta ampla") |

**Regras (aprovadas pelo fundador):**
1. Resultado parcial **nunca** aparece sem a marca de parcial.
2. **Depois de uma perda de eventos, o índice anterior nunca é apresentado como atual:** o estado vai para construindo, e os resultados ficam marcados como parciais até o novo percurso terminar.
3. Um percurso em andamento nunca passa a disponível antes de terminar.
4. Uma mudança de geração (regras ou raiz) descarta resultados antigos.
5. Releituras incrementais de pastas sujas mantêm o estado disponível enquanto terminam dentro do limiar de 300 ms da parte 1 (RB5); passado o limiar, o estado vira construindo, até terminar.
6. Pastas amplas nunca saem de indisponível.
7. **Durante uma leitura presa, os resultados anteriores nunca são apresentados como atuais** (aprovado pelo fundador em 2026-11-28). O estado é incompleto, com o aviso de que podem estar desatualizados, até a reconciliação da seção 7.2 terminar.
8. Esperar vaga (seção 7.1) não muda o estado nem é falha: o estado continua construindo, com a contagem parada.

## 5. Onde fica cada coisa

Segue o arranjo H da parte 1 (D2): o núcleo decide e guarda; o Swift executa as chamadas que podem ficar presas e apresenta.

| Peça | Onde |
| --- | --- |
| Leitura e análise dos `.gitignore`, correspondência, geração das regras, sensibilidade por volume | Núcleo |
| Classificação de cada entrada (normal, excluída com a regra, ocultada pelo Puga) | Núcleo, entregue junto com as mudanças da árvore |
| Índice (estrutura por pasta, nomes em bytes), pedidos de percurso, estados | Núcleo |
| Execução das listagens do percurso | Swift, pelo registro de vagas da P8, como as listagens da parte 1 |
| Tratamento dos eventos (Q6) | Fila do FSEvents no Swift → núcleo, em bytes |
| Correspondência e pontuação da abertura rápida | Núcleo, fora da thread principal |
| Painel, teclado, VoiceOver, normalização da consulta (NFC e NFD) | Swift |

**Fronteira (ADR 0002):** dados empacotados, nomes em bytes, no padrão de consulta da parte 1 (sem `callback_interface`). Pedidos novos: classificação nas mudanças da árvore, estado e progresso do índice, consulta da abertura rápida com cancelamento.

## 6. Privacidade e segurança

- **Nada persistido:** nem o índice, nem as regras, nem consultas, nem histórico. Fechar o projeto libera tudo (T5).
- Nenhum caminho, nome ou consulta em log.
- Nenhum processo executado pelo produto; o Git só roda nos testes.
- Nenhum símbolo de rede.
- O índice contém só nomes e caminhos, nunca conteúdo.
- Os `.gitignore` são entrada não confiável: limites, sem seguir links, sem bloquear (Q1); correspondência linear (Q2).
- Um `.gitignore` malicioso pode esconder arquivos do índice e esmaecê-los no explorador (consolidação, risco 17). Mitigação: o item continua visível no explorador, com a regra explicada.
- Pastas amplas: nenhuma indexação automática (D7, ADR 0005).

## 7. Descritores e vagas

- O percurso usa o mesmo registro de vagas da P8 (`ProjectBlockingRegistry`), com o custo de uma listagem. Os limites provisórios da P8 (8 por montagem, 32 no app, folga, 96 descritores temporários de operações) não mudam, e as regras A a E do ADR 0006 (seção 7, item 6) valem para as leituras do índice.
- No máximo 1 operação de índice por projeto (Q7).
- O índice não mantém descritores abertos. A observação continua a da parte 1 (um fluxo FSEvents por projeto comum).
- **Consequência:** o registro ganha a prioridade com vez garantida (7.1) e a regra de não alimentar montagem travada (7.2). O comportamento das listagens do explorador da parte 1 não muda.

### 7.1. Prioridade do explorador com vez garantida (aprovada pelo fundador em 2026-11-28)

1. Quando uma vaga de uma montagem é liberada e há, ao mesmo tempo, **pedido do índice esperando e pedidos do explorador concorrendo** por ela, a vaga vai para o explorador.
2. Cada vaga entregue ao explorador nessa situação conta **uma preterição** do índice naquela montagem. Com **4 preterições consecutivas**, a vaga liberada seguinte vai para o índice.
3. O contador **zera** quando o índice recebe uma vaga e **sempre que não houver pedido do índice na fila** daquela montagem. Vagas entregues ao explorador sem pedido do índice esperando não contam.
4. Sem pedidos do explorador esperando, o índice pega vaga livre normalmente, dentro do limite de 1 operação por projeto.
5. **Resultado:** com pedidos contínuos do explorador, o índice recebe no mínimo 1 de cada 5 vagas liberadas na montagem e ocupa no máximo 1 vaga por projeto; o explorador mantém as demais e continua na frente.
6. A vez garantida nunca vale numa montagem travada (7.2).

### 7.2. Leitura do índice presa (aprovada pelo fundador em 2026-11-28)

| Aspecto | Comportamento |
| --- | --- |
| Vagas e descritores | A vaga da leitura presa e os descritores temporários dela (custo de uma listagem) **continuam ocupados até a chamada retornar** (regra C). Como o índice tem no máximo 1 operação por projeto, cada projeto prende no máximo 1 vaga de índice |
| Montagem travada | O índice **não pede vaga nova** numa montagem em que alguma operação, do explorador ou do índice, passou do limite de lentidão de **5 s** (ADR 0006, seção 7, item 6) e ainda não retornou. Isso vale também para a vez garantida (7.1). O explorador segue as regras da P8, sem mudança |
| Operação do explorador acima de 5 s | Vale a mesma regra: enquanto a operação do explorador não retornar, o índice não pede vaga nova naquela montagem. Quando ela retornar e **não houver outra operação da montagem acima de 5 s sem retorno**, o índice volta a pedir vagas normalmente, respeitando a prioridade e a vez garantida (7.1). O contador de preterições segue as regras de 7.1. Pastas marcadas por eventos nesse intervalo são reconciliadas como na linha "Retorno da chamada" |
| Depois de 5 s | O percurso fica **suspenso**: sem abandono e sem tentativa paralela (regra A). O estado passa a **incompleto**, com o motivo "O volume não responde", a quantidade de pastas ainda não lidas e o aviso de que os resultados podem estar desatualizados (Q11, regra 7) |
| "Tentar de novo" | **Indisponível** enquanto a chamada estiver presa; o painel mostra "Aguardando o volume" |
| Eventos durante a suspensão | **Registrados**, como em qualquer momento (Q6): só os identificadores internos das pastas indexadas afetadas entram no conjunto de pastas a reler, e os sinais de controle são anotados. Nada é persistido; nenhum caminho é guardado |
| Retorno da chamada | A vaga e os descritores são liberados. O resultado é aplicado se a geração ainda vale, e descartado se não vale (projeto fechado, regras ou raiz mudaram). O percurso **retoma sozinho** (estado construindo): primeiro as pastas pendentes do percurso, depois a **reconciliação das pastas marcadas durante a suspensão**. Só então o estado pode ser disponível; se faltar alguma parte, incompleto. Uma perda de eventos anotada durante a suspensão refaz o percurso inteiro (Q11, regra 2) |
| Volume morre durante a espera | A montagem é selada como na P8 (REVOKE, desmontagem, sumiço da tabela de montagens). Como o percurso não atravessa montagens, é a montagem da raiz: estado **indisponível** ("Volume indisponível") |
| Fechar o projeto | Segue a T5 e a limitação E: o resultado é descartado quando a chamada voltar, e só então a vaga é liberada |
| Cabeçalho do explorador | Uma leitura do índice presa **não** faz o cabeçalho mostrar "O volume não responde"; isso continua decidido só pela conferência da raiz (regra D). O índice mostra o próprio estado no painel da abertura rápida |

## 8. Critérios de aceitação

1. **Fidelidade das regras:** a tabela fixa e o `git check-ignore --no-index` concordam em todos os casos, inclusive arquivo e linha da regra: negação, `**`, âncoras, regra só de pasta, escapes, comentários, espaços finais, regras aninhadas, "negação não reinclui o que está em pasta excluída" e arquivos rastreados que casam com regras.
2. **Maiúsculas:** a classificação acompanha o volume, no volume padrão e na imagem que diferencia maiúsculas; mudar o `core.ignoreCase` do repositório não muda nada; a falha da consulta de sensibilidade leva a "incompleto".
3. **Robustez:** padrão patológico em tempo linear; `.gitignore` acima do limite desconsiderado inteiro, com o índice incompleto; link simbólico no lugar de `.gitignore` não é seguido.
4. **Expansão manual de pasta excluída:** filhos esmaecidos; nenhuma listagem além dos filhos diretos (contagem de listagens em teste); nada acrescentado ao índice.
5. **Construção do índice com 100 mil arquivos**, cache quente: nenhuma pausa da thread principal acima de 100 ms; digitação p99 equivalente à de `main` durante a construção (método do RB3). Tempo de construção e memória registrados.
6. **Abertura rápida com 100 mil entradas:** cada tecla atualiza os resultados em menos de 50 ms no p95; o painel abre em menos de 100 ms.
7. **Mudanças externas:** arquivo criado ou apagado aparece ou some na abertura rápida em cerca de 1 s; mudança num `.gitignore` reclassifica o explorador e o índice em cerca de 1 s.
8. **Diferencial do índice** (como o do RB1): sequências aleatórias de mudanças no disco, com eventos perdidos, duplicados, fora de ordem e com marcadores errados; ao fim de cada reconciliação, o índice é igual a um percurso completo com as mesmas regras.
9. **Estados:** cada estado e cada transição da Q11 têm teste, com percurso retido artificialmente, pasta ilegível, volume desmontado e limite artificialmente baixo; **nenhum resultado parcial é apresentado como completo**; depois de perda de eventos, nenhum resultado aparece sem a marca de parcial até o percurso terminar.
10. **Pastas amplas:** nenhum percurso automático (contagem de listagens em teste); estado indisponível.
11. **Privacidade:** nada persistido; nenhum processo executado pelo produto; 0 símbolos de rede no executável.
12. **Acessibilidade:** bateria automática do painel e dos itens esmaecidos; validação manual do fundador com o VoiceOver.
13. **Vez garantida (7.1):**
    - com o explorador pedindo listagens sem parar numa montagem saturada, o índice termina o percurso e nunca é preterido mais de 4 vezes seguidas;
    - sem pedido do índice na fila, o contador zera;
    - sem pedidos do índice esperando, nenhuma listagem do explorador espera por causa do índice.
14. **Leitura presa (7.2)**, com o método da bateria do volume parado da P8 (imagem de disco com o processo do sistema que a serve suspenso por `SIGSTOP`):
    - depois de 5 s, estado incompleto com "O volume não responde" e o aviso de resultados possivelmente desatualizados; "Tentar de novo" indisponível;
    - a vaga e os descritores continuam ocupados, e nenhuma vaga nova de índice é pedida na montagem; o explorador mantém as vagas restantes;
    - com uma listagem do explorador presa acima de 5 s, o índice não pede vaga nova na montagem; quando ela retorna e nenhuma outra operação da montagem está acima de 5 s sem retorno, o índice volta a pedir vagas, com a prioridade e a vez garantida de 7.1; com duas operações presas, o retorno de só uma não libera o índice;
    - mudanças feitas no disco durante a suspensão aparecem no índice depois do retorno, e o estado só passa a disponível depois dessa reconciliação;
    - ao retomar o volume, o percurso continua sozinho até disponível;
    - ao matar o volume, o estado vai para indisponível;
    - ao fechar o projeto com a leitura presa, o resultado é descartado no retorno e a vaga é liberada.
15. **Sem regressão:** todas as baterias existentes, rodadas uma vez no fim (E5).

## 9. Riscos

- **Fidelidade incompleta às regras do Git** em casos raros da sintaxe. Mitigação: a referência `--no-index` nos testes e a regra explicada na dica.
- **Divergência com arquivos rastreados** (Q4): um arquivo versionado pode sumir do índice. Mitigação: visível e explicado no explorador.
- **Projetos sem `.gitignore` com pastas pesadas** (`node_modules/` sem regra): o índice pode atingir o limite e ficar incompleto. A heurística (D-W22) continua aberta.
- **Memória do índice** em projetos grandes: medida na E3 antes de confirmar o limite.
- **Enxurradas em pastas excluídas** continuam chegando ao processo (Q6); descartadas cedo, mas com custo de tratamento.
- **Ordem dos resultados:** a pontuação é heurística; ajustes depois do uso real não mudam a arquitetura.
- **macOS 15 e volumes de rede:** não validados (riscos aceitos na parte 1, ADR 0006, 13.3). Nada nesta parte afirma compatibilidade com eles.

## 10. Valores provisórios

Todos ficam em `ProjectExplorerProvisional` (Swift) ou no equivalente do núcleo, e só mudam com autorização:
- 256 KiB e 10 mil padrões por `.gitignore` (Q1);
- 250 mil entradas no índice (Q7);
- 1 operação de índice por projeto (Q7);
- 4 preterições consecutivas antes da vez garantida do índice (7.1);
- 100 resultados por consulta (Q8).

O limite de lentidão de 5 s usado na seção 7.2 não é valor novo: é o da seção 7, item 6, do ADR 0006.

## 11. Etapas e pontos de parada

| Etapa | Conteúdo | Ponto de parada |
| --- | --- | --- |
| E0 | Este ADR | Aprovação do texto pelo fundador; criação da branch `bloco-8-parte-2` a partir de `355ae99` |
| E1 | Núcleo: leitura dos `.gitignore`, mecanismo de regras, sensibilidade por volume, classificação; regra dos ocultados pelo Puga no núcleo; testes de fidelidade (Q3) e de robustez | — |
| E2 | Fronteira e explorador: classificação nas mudanças da árvore, itens esmaecidos, dica, VoiceOver, reclassificação ao mudar um `.gitignore`, expansão manual de pasta excluída | Revisão visual do fundador |
| E3 | Núcleo e Swift: índice, percurso pelas vagas da P8, eventos (Q6), estados (Q11), diferencial; medições com 10 mil e 100 mil arquivos (tempo, memória, RB3) | Números do índice e confirmação do limite da Q7 pelo fundador |
| E4 | Fronteira e app: consulta com cancelamento, painel da abertura rápida, teclado, VoiceOver, estados no painel | — |
| E5 | Regressão completa uma vez, `STATE.md`, roteiro de validação manual | Validação manual do fundador |

Cada etapa concluída e validada tem um commit próprio na branch `bloco-8-parte-2`. Sem merge nem push sem autorização separada.

## 12. Consequências

**Positivas:** encontrar arquivos por nome sem navegar na árvore; pastas geradas deixam de poluir o explorador e o índice; regras, índice e estados servem à busca global (parte 3) e, mais tarde, ao LSP; nenhuma dependência nova.

**Negativas:** um mecanismo de regras próprio para manter; divergência conhecida com arquivos rastreados; o índice ocupa memória enquanto o projeto está aberto; o tratamento de eventos passa a ter dois destinos (árvore e índice); o registro de vagas ganha a prioridade com vez garantida e a regra de não alimentar montagem travada.

## 13. Relação com outros documentos

- **ADR 0006:**
  - **estendido** na seção 5.2 (Q6), só nos projetos comuns com índice; pastas amplas inalteradas;
  - itens do "Fora" da seção 2 que esta parte cobre: `.gitignore` e exclusões; índice e abertura rápida. Os demais continuam adiados;
  - D4: a regra "o Puga nunca modifica nem exclui ocultos automaticamente" continua valendo; a lista dos ocultados pelo Puga passa a ser definida no núcleo (Q5), sem mudar o comportamento.
- **ADR 0005:** sem alteração. Raízes amplas não são indexadas automaticamente; abrir não concede confiança.
- **Análise consolidada (decisões D-W):**
  - decididas aqui: D-W16 (G1), D-W17 (aplicar sem Git), D-W18 (aceitar com mitigação), D-W19 (não seguir), D-W20 (I4, mecanismo próprio), D-W21 (`git check-ignore --no-index` só nos testes), D-W24 (esmaecidos), D-W38 (nenhuma dependência);
  - parcialmente: D-W32 (só o atalho da abertura rápida);
  - adiadas para depois desta parte: D-W22, D-W28, D-W29;
  - as demais continuam abertas para as partes seguintes (busca global: D-W25 a D-W27 e D-W30; operações de arquivo: D-W8 a D-W15).
