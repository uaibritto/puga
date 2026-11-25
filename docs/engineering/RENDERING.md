# Desenho da renderização (R1–R5)

- **Dependências:** nenhuma nova. A feature `utf16-metric` do `crop` (sem dependências próprias, conferido no `Cargo.toml` do pacote) dá os índices UTF-16 para a exibição e a acessibilidade.
- **Base:** [ADR 0003](../decisions/0003-rendering.md) (Core Text com viewport próprio), [ADR 0002](../decisions/0002-rust-swift-boundary.md) (fronteira), [ADR 0004](../decisions/0004-syntax-and-style-contract.md) (contrato de estilos). Este documento não muda nenhuma decisão desses ADRs.
- **Decisão do fundador (R2):** **rolagem horizontal**. Sem quebra visual de linha neste bloco; a quebra visual (*soft wrap*) fica para a Fase 2.
- **Bloco 2 implementa:** exibição somente leitura, rolagem vertical e horizontal, números de linha, segmentação de linhas longas (R1) e acessibilidade básica. **R3, R4 e R5 ficam só como desenho**, implementados no bloco de edição, junto com cursor, seleção, desfazer e método de entrada.

## 1. Estrutura

- `NSScrollView` com uma view de documento que é só um **espaçador**: altura = número de linhas × altura da linha; largura = extensão horizontal conhecida até o momento (seção 3). Nada é desenhado nela.
- `TextViewport`: `NSView` do tamanho da área visível, presa ao recorte da rolagem. A cada mudança de posição, pede ao núcleo **só as linhas visíveis** e desenha cada uma com `CTLine`. O custo de um quadro depende do tamanho da janela, não do documento.
- Fonte monoespaçada do sistema (13 pt), altura de linha fixa, tabulação a cada 4 espaços. Margem com números de linha, com largura pelo número de dígitos da última linha.
- Sem cores de sintaxe neste bloco (Fase 3, ADR 0004). As cores entraram no bloco 6 (seção 5, R4).

## 2. Dados pela fronteira (ADR 0002)

- `viewport(primeira_linha, quantidade, limite_bytes_por_linha)`: uma chamada por quadro. Devolve, empacotados em bytes, o texto UTF-8 das linhas pedidas e, para cada linha, o início no pacote, o tamanho entregue, o tamanho total em bytes e o tamanho total em unidades UTF-16. Os fins de linha (`\n`, `\r\n`) não vão no pacote de exibição; o documento não muda.
- **`\r` isolado:** o núcleo entrega o byte **original, sem substituição**. Só o desenho, no Swift, o representa por um símbolo visível de caractere de controle, para não quebrar a linha nem esconder conteúdo. O documento e a acessibilidade continuam com o `\r` original.
- O custo no núcleo é proporcional ao trecho pedido: a rope localiza a primeira linha em O(log n) e copia só as linhas pedidas, cada uma limitada a `limite_bytes_por_linha`.
- `line_slice(linha, byte_inicial, tamanho)`: trecho de uma linha longa, ajustado a limites de caractere. É usado pela segmentação (seção 4).

## 3. Rolagem (R2)

- **Vertical:** posição exata, porque a altura de linha é fixa (sem quebra visual): linha = ⌊y ÷ altura⌋.
- **Horizontal, sem varredura ao abrir:** nada percorre o arquivo inteiro para achar a maior linha. A largura começa **estimada** pelas linhas do primeiro viewport (tamanho em UTF-16 × avanço da fonte) e **cresce progressivamente** a cada linha que entra num viewport: primeiro pela estimativa, depois pela largura real quando a linha é desenhada (CJK e emoji podem ser mais largos). A largura **nunca diminui** durante a sessão, para a barra de rolagem não pular. Consequência aceita: a barra horizontal só alcança uma linha longa depois que essa linha entra na tela.

## 4. Linhas longas (R1)

- Uma linha acima de 4.096 unidades UTF-16 é dividida em **segmentos** de cerca de 4.096 unidades. Cada segmento é composto como um `CTLine` próprio, e só os segmentos visíveis são desenhados.
- **Integridade:** um corte nunca separa um cluster de grafemas (emoji, acentos combinados). Ele prefere espaço ou pontuação dentro de uma janela de 256 unidades antes do limite. O texto não é alterado nem truncado. Os cortes são calculados no Swift, com o tratamento nativo de caracteres (`Character`), sobre trechos pedidos ao núcleo por `line_slice`. A feature `graphemes` do `crop` não é usada, porque traria uma dependência nova.
- **Posição exata:** a posição horizontal de um segmento é a soma das larguras **reais** dos segmentos anteriores, medidas uma vez e guardadas por linha. Rolar até o fim de uma linha muito longa mede o prefixo uma única vez; esse custo é medido e registrado.
- **Limite conhecido:** um texto bidirecional (árabe, hebraico) ou com junção entre letras, cortado à força num ponto sem espaço, pode ser composto de forma diferente da linha inteira. Isso só acontece em linhas acima do limite sem nenhum espaço na janela de corte.

## 5. Desenho para o bloco de edição

- **R3, renderização incremental:** uma edição invalida só as linhas afetadas no cache de `CTLine` e redesenha só a área suja. A rolagem reaproveita o que já foi rasterizado. Meta do ADR 0003: tecla abaixo de 2 ms (p99).
  - **Implementação (bloco 3, decisão do fundador):** camadas internas da mesma `NSView`, com o Core Text desenhando o texto e sem Metal (`app/Sources/TextLayers.swift`). O texto de cada linha é dividido em ladrilhos de 256 pt, e cada ladrilho guarda os glifos que lhe cabem. A cada ciclo, a view compara o plano de cada linha (peças, posição, cores) com o anterior e só redesenha os ladrilhos cujos glifos mudaram. Rolar, Enter e apagar quebras só movem camadas já desenhadas. Seleção, cursor, números e margem têm camadas próprias.
  - **Fidelidade:** um teste compara pixel a pixel a tela com um desenho de referência independente (um contexto por etapa, composição nova a partir do texto do núcleo), com tolerância de 1 nível de cor.
  - **Destaque das ocorrências da busca (bloco 4, D3):** uma camada por linha visível com ocorrências, num contêiner próprio, atrás da seleção e do texto (ordem: destaque, seleção, texto, texto marcado, cursor, margem, números). Cada camada cobre a largura da linha e é **opaca**: pinta o fundo e, por cima, os retângulos das ocorrências na cor de destaque do sistema (`findHighlightColor`, 45% de opacidade), para a mistura da cor translúcida acontecer no próprio desenho, como no desenho direto; numa camada transparente, a composição mudaria a cor. Entra na reconciliação do plano como as demais: só é redesenhada se os retângulos, a posição ou as cores mudam. O destaque só é desenhado na revisão do documento em que a busca foi feita; depois de uma edição, some até a busca nova terminar, e nunca aparece no lugar errado. As ocorrências visíveis são achadas por busca binária na lista do núcleo, sem percorrer o documento. O teste de pixels inclui 5 cenas com destaque (com acentos e CRLF, sob a seleção, atravessando a quebra de linha e na aparência escura).
- **R4, destaque preservado:** os estilos chegam do núcleo por linha visível, em UTF-16 (ADR 0004). Durante a composição, os estilos anteriores são mantidos deslocados até o resultado novo chegar.
  - **Implementação (bloco 6, S2):** `app/Sources/TextSyntax.swift`.
    - **Cores por trecho sem recompor:** a `CTLine` continua composta sem cor. Cada ladrilho divide os glifos pela categoria de estilo (índice UTF-16 de cada glifo no run) e pinta cada grupo com a cor dele. A posição dos glifos não depende das cores, então o cursor, a seleção, os ladrilhos e a medição das linhas longas continuam iguais; um resultado novo só redesenha os ladrilhos cujas cores mudaram (os estilos entram no plano da linha).
    - **Estilos:** pedidos ao núcleo por linha visível (`syntax_lines`) ou por segmento de linha longa (`syntax_runs`), em cache até a próxima edição ou o próximo resultado aceito.
    - **Agendamento:** cada edição e cada mudança da área visível pedem um destaque; os pedidos do mesmo ciclo viram um só. O parse roda numa fila serial de fundo; o resultado volta à thread principal, que o entrega ao núcleo (só o mais novo, deslocado pelas edições feitas depois dele) e redesenha. O viewport do pedido é a faixa de bytes visível; numa linha longa, só os segmentos visíveis (R1).
    - **Composição:** o texto marcado fica fora do núcleo (E6), então nada é pedido durante a composição. A peça da linha com o texto marcado usa os estilos da linha deslocados: o texto antes continua igual, o depois é deslocado, e o texto marcado herda o estilo do trecho em que entra (dentro dele ou colado ao fim). Ao confirmar, o núcleo desloca os estilos da mesma forma até o resultado novo chegar.
    - **Modos:** a barra de estado avisa quando o destaque está degradado (janela por tamanho ou por latência, desligado, ou parcial). No modo janela por latência, um temporizador manda um pedido depois do tempo ocioso que o núcleo informa, para a nova tentativa do modo completo.
    - **Cores:** tabela fixa categoria → cor, com variantes clara e escura e contraste de pelo menos 4,5:1 sobre o fundo do texto (não é um tema configurável).
- **R5, método de entrada:** os segmentos e sublinhados vêm dos atributos de `setMarkedText`, com o segmento ativo em destaque. O `firstRect` usa a geometria dos segmentos (seção 4) e o deslocamento horizontal (seção 3), para a janela de candidatos ficar junto ao cursor também em linhas longas.
  - **Implementação (bloco 3, E6):** `app/Sources/TextComposition.swift`.
    - **Fora do núcleo:** o texto marcado fica fora do núcleo até ser confirmado, como na PoC-1. A view desenha a linha do cursor com o texto marcado inserido (a linha inteira, ou o segmento de uma linha longa, com os seguintes deslocados). Ela responde ao método de entrada em coordenadas virtuais: o documento com o texto marcado.
    - **Sublinhados:** cada segmento (`NSMarkedClauseSegment`) tem o seu, numa camada própria; o ativo é grosso, e a cor e o estilo duplo vêm dos atributos.
    - **Desfazer:** a composição inteira é uma unidade, incluindo a seleção substituída no início. Cancelar não deixa rastro.
    - **Confirmação:** um clique, salvar, fechar, sair, perder o foco, copiar, recortar, colar, selecionar tudo e qualquer comando não tratado pelo método de entrada confirmam o texto marcado. Desfazer e refazer o descartam.
  - **R4:** com o destaque do bloco 6, os estilos são mantidos deslocados durante a composição (ver R4 acima).

## 6. Acessibilidade

- **Bloco 2 (básica):** a superfície é uma área de texto **somente leitura** para o VoiceOver, que lê as linhas visíveis. São expostos o número de caracteres, o intervalo visível, o texto de um intervalo, a linha de um índice, o intervalo de uma linha e os limites na tela de um intervalo visível. Tudo é consultado ao núcleo sob demanda, sem montar o documento inteiro como texto.
- **Bloco de edição:** a bateria completa da PoC-1 (R6), com cursor, seleção e linhas longas.
  - **Implementação (bloco 3, E7):** `app/Sources/TextAccessibility.swift`.
    - **Expõe:** área de texto editável, com cursor e seleção (leitura e escrita, ajustados a limites de caractere), texto selecionado (leitura e substituição como uma unidade de desfazer) e linha do cursor.
    - **Por índice e por ponto:** caractere (grafema) por índice e por ponto, calculado numa janela de texto em volta do índice; estilo único.
    - **Limites na tela:** precisão de caractere, também em linhas longas, pelos segmentos.
    - **Notificações:** valor e seleção alterados, com as informações de movimento e edição que o NSTextView e o WebKit enviam ao VoiceOver (granularidade, direção, tipo de edição e texto). Essas chaves não têm constante pública no AppKit e são usadas pelo nome.
    - **Mantido do bloco 2:** o `AXValue` continua sendo o texto visível; o documento inteiro não é montado.
  - **Bateria:** `app/tests/run-accessibility-tests.sh`, sucessora da PoC-1 (AX, NAV, SEL, LL, mais 100 MiB e método de entrada). Usa a API de acessibilidade do sistema no próprio processo e precisa da permissão de acessibilidade para quem a executa.

## 7. Critérios do bloco 2

| Critério | Verificação |
| --- | --- |
| Viewport proporcional ao trecho pedido, sem copiar o documento | Testes do núcleo; latência registrada (p50 e p95) em arquivos de 1 MiB e 100 MiB, no início, no meio e no fim |
| Interface não bloqueia | Quadros de rolagem medidos em 100 MiB (p50, p95, máximo) |
| Abertura sem varredura de largura | Tempo de abertura de 100 MiB igual ao do bloco 1, dentro da variação da medição; largura horizontal cresce só com as linhas vistas e nunca diminui (teste) |
| `\r` isolado | Byte original preservado no documento e na acessibilidade; símbolo só no desenho (teste) |
| Linha de 100 mil caracteres | Latência do primeiro desenho e da rolagem horizontal registrada; texto idêntico ao original, conferido por segmento |
| Integridade da exibição | Segmentos concatenados = linha original, byte a byte; nenhum cluster cortado |
| Acessibilidade básica | Leitura das linhas visíveis pela API de acessibilidade, verificada por teste |
| Sem regressões | Testes do bloco 1, compilação sem avisos, nenhum símbolo de rede |
