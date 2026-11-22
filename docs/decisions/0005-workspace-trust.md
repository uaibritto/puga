# ADR 0005 — Modelo de confiança de workspace

- **Status:** ACEITA
- **Data:** 2026-11-22
- **Aprovação:** fundador (D8), discutida e decidida ponto a ponto; registro autorizado em 2026-11-22
- **Proposta por:** Engenheiro Principal de Produto, com o Engenheiro de Segurança
- **Evidência:** PoC-5 (`docs/benchmarks/poc-5-final.md`, `poc-5-p6-security-review.md`, na branch `claude/poc-5-lsp-b07850`), a ser integrada em `main` mediante autorização própria
- **Relacionadas:** [ADR 0002](0002-rust-swift-boundary.md) (núcleo no mesmo processo; o lançador fica no núcleo), [ADR 0004](0004-syntax-and-style-contract.md) (destaque pelo Tree-sitter, disponível em modo restrito)

## 1. Contexto

A PoC-5 demonstrou que abrir um projeto pode **executar código desse projeto**: o `sourcekit-lsp` avalia o `Package.swift`, com os privilégios do usuário e com acesso à rede. O mesmo vale para `build.rs` e macros (Cargo), compiladores indicados pelo projeto e dependências baixadas pelas ferramentas. Também demonstrou que bloquear no núcleo, antes de iniciar qualquer processo, funciona: na P6 houve 5 de 5 recusas sem nenhuma execução, conferidas pelo log do sistema. Pela ordem de prioridades, Privacidade > Desempenho > Nativo > Navegação, nada do projeto pode executar sem uma decisão explícita e informada do usuário.

## 2. Princípio

**Confiar num projeto significa autorizar o Orka a executar código controlado por esse projeto e pelas dependências dele, com os privilégios do usuário, incluindo acesso a arquivos e à rede.** Confiança **não é** verificação de segurança nem sandbox. O diferencial do Orka é o **controle explícito sobre quando o código pode executar**, com transparência sobre os privilégios concedidos. A ausência de contenção nunca é apresentada como proteção equivalente a um sandbox.

## 3. Decisões

### 3.1 Escopo

1. A confiança vale para **a raiz do projeto aberto e todo o seu conteúdo**: subpastas, código de terceiros incorporado e dependências baixadas pelas ferramentas. A interface explica que essas dependências também podem executar código com os privilégios do usuário.
2. **Sem herança:** abrir outra pasta como raiz, seja subpasta ou pasta acima, não aproveita a confiança. Para a subpasta de um projeto confiável, há uma **confirmação simplificada**; nunca é automático.
3. **Raízes recusadas:** `/`, a pasta do usuário, a raiz de qualquer volume (inclusive removíveis e imagens montadas) e pastas contêineres de projetos, incluindo `~/Developer`. O Orka explica o motivo e orienta a abrir e confiar em cada projeto individualmente; projetos dentro dessas pastas podem ser confiáveis. A identificação técnica de outras pastas contêineres é definida na implementação, sem criar restrições além das aprovadas aqui (seção 8).
4. **Arquivo aberto sozinho:** edição, destaque e recursos locais; **nenhum servidor**, porque os servidores podem descobrir e avaliar um projeto em pastas acima. Servidores só são iniciados quando há um projeto confiável aberto.

### 3.2 Identidade

1. A identidade do projeto é composta por **UUID do volume, identificador da pasta raiz no sistema de arquivos e data de criação da pasta**. O caminho canônico, com symlinks resolvidos, é só o rótulo e não prova identidade.
2. **Mesma identidade e caminho novo** (mover ou renomear): a confiança segue automaticamente e o caminho registrado é atualizado.
3. **Identidade diferente no mesmo caminho**, cópia, restauração, outro disco ou clone novo: **não confiável**; a confiança é pedida de novo.
4. **Antes de cada execução**, a identidade da raiz é validada.
5. Com o projeto aberto, a raiz é observada **por eventos do sistema de arquivos e por uma checagem periódica a cada poucos segundos**. A checagem tem baixo custo, roda fora da thread principal e tem tempo limite: um volume que não responde é tratado como desconectado. O intervalo exato é definido tecnicamente, sem enfraquecer este compromisso. Uma substituição, movimentação para outro volume, desmontagem, remoção ou perda de conexão **encerra os processos do projeto e volta ao modo restrito imediatamente**, com os limites da seção 3.9.

### 3.3 Mudança de conteúdo

1. Quando arquivos de execução mudam **fora do Orka** (terminal, outro editor, sincronização, ou com o Orka fechado), uma nota **não bloqueante** identifica os arquivos e, quando possível, as **dependências novas e a origem delas**, com as opções **"Revisar"** e **"Continuar"**.
2. Mudanças feitas no Orka, ou por ferramentas que o Orka executou a pedido do usuário, não geram nota.
3. Não há bloqueio adicional por dependência nova.
4. O texto da nota não sugere proteção: o código alterado pode já estar rodando. O caminho para impedir é revogar.

### 3.4 Abertura e modo restrito

1. Um projeto não confiável abre **em modo restrito, sem janela modal**, com uma faixa explicativa que pode ser fechada e um **indicador de estado permanente** na janela.
2. A folha de confiança aparece ao clicar na faixa ou ao pedir uma operação que executa. Se o usuário escolher **"Continuar restrito"**, o Orka não pergunta de novo pela mesma ação naquela sessão, e o recurso fica desligado com a indicação do motivo.
3. "Continuar restrito" é lembrado por projeto, pela identidade da seção 3.2, **exceto nos volumes da seção 3.7, onde vale só para a sessão**. Quando lembrada, a faixa não reaparece, mas o indicador e o estado em Ajustes continuam. **A recusa nunca equivale a confiança nem habilita execução de forma indireta.**
4. Origem com marca de quarentena do macOS gera um texto mais forte. A ausência da marca nunca dispensa o pedido.

### 3.5 O que exige confiança

1. **Uma única permissão: "Permitir execução".** Não há permissões por recurso.
2. **Sem confiança:** abrir, editar, salvar, buscar; destaque, estrutura e navegação pelo Tree-sitter; leitura do Git com configuração endurecida (sem *hooks* e sem programas configurados pelo repositório); terminal integrado (comando explícito do usuário).
3. **Com confiança:** todos os servidores de linguagem, sem exceção por servidor ou linguagem; compilar, testar, executar, depurar; tarefas do projeto; ferramentas que carreguem código ou configuração executável do projeto; operações Git que possam disparar *hooks* (commit, checkout, merge).

### 3.6 Expiração, revogação e registros

1. A confiança **expira após 90 dias sem abrir o projeto**. O prazo é fixo na primeira versão.
2. Ao voltar a um projeto expirado: modo restrito, **sem restaurar a confiança automaticamente**, e uma folha simplificada com o **resumo das mudanças** nos arquivos de execução e das dependências novas desde o último uso.
3. **Só na expiração**, fica a **referência** necessária para o resumo: hashes dos arquivos de execução e lista de dependências. Ela é mantida por mais 275 dias, até completar **1 ano desde o último uso**, e depois apagada. Passado esse prazo, a folha informa que não há referência anterior. Nenhum histórico adicional é guardado.
4. As entradas "Continuar restrito" também expiram em 90 dias, só para reduzir os registros; o efeito é apenas a faixa voltar, nunca habilitar execução.
5. **Revogação:** a confiança, as variáveis de ambiente e as referências do projeto são **apagadas imediatamente**. O projeto volta a não confiável e, na próxima abertura, abre em modo restrito com a faixa. Se o usuário voltar a confiar, a folha informa que não há referência anterior.
6. O registro fica no armazenamento do usuário, **nunca dentro do projeto**, com integridade protegida por uma chave nas Chaves do macOS.

### 3.7 Volumes sem identidade confiável

1. Em volumes sem identificadores persistentes (exFAT, FAT, compartilhamentos de rede) e em **imagens de disco montadas, mesmo em APFS**, a confiança vale **só para a sessão**.
2. Nesses mesmos volumes, a escolha **"Continuar restrito" também vale só para a sessão**. Esta regra **prevalece sobre a persistência da seção 3.4**.
3. Em compartilhamentos de rede, a folha avisa que outras pessoas ou máquinas podem alterar o conteúdo enquanto o projeto estiver aberto.
4. Desmontagem, remoção ou perda de conexão seguem a seção 3.2, item 5.

### 3.8 Várias janelas, várias raízes e contexto

1. Janelas do mesmo projeto compartilham a confiança; a revogação vale para todas.
2. Numa janela com várias raízes, cada raiz tem confiança própria; operações que envolvam mais de uma raiz exigem a confiança de todas as envolvidas.
3. **Toda execução carrega o contexto da raiz que a originou.** Não existe confiança global nem herdada da janela. Ferramentas e extensões futuras executam **só pelo lançador do núcleo**.
4. Arquivos fora da raiz nunca são enviados aos servidores daquele projeto.

### 3.9 Revogação: efeitos e limites

1. A revogação **bloqueia imediatamente qualquer nova execução** do projeto e interrompe as operações em andamento.
2. O Orka **encerra os processos que ele mesmo iniciou** e **tenta encerrar** os serviços que o sistema atribui a eles.
3. **Limite, identificado na PoC-5:** serviços como o `SourceKitService` podem ser iniciados pelo macOS **fora da árvore de processos controlada pelo Orka e sem sandbox próprio**. O Orka **não promete** que a revogação encerra todos os serviços iniciados direta ou indiretamente pelo projeto, nem processos que o projeto tenha destacado deliberadamente.
4. A interface informa quantos processos foram encerrados e que **efeitos já produzidos não podem ser desfeitos, e serviços ou processos iniciados fora do controle do Orka podem continuar rodando**. A documentação descreve esse limite com a mesma clareza.

### 3.10 Limite de segurança e higiene de processos

1. Esta declaração aparece **na folha de confiança, na lista de projetos confiáveis em Ajustes e na documentação**: *"Confiar não é uma verificação de segurança. O código deste projeto, e o das dependências dele, roda com os seus privilégios: pode ler e alterar seus arquivos e acessar a rede. O Orka não consegue limitar isso."*
2. **Higiene obrigatória, também com confiança:**
   - processos sem shell, com argumentos explícitos;
   - ambiente por lista de permitidas;
   - encerramento da árvore de processos ao fechar ou revogar, com os limites da seção 3.9;
   - o Orka não faz conexões de rede em nome do projeto: qualquer acesso à rede durante a execução vem do código do projeto ou das ferramentas que ele aciona.
3. **Variáveis de ambiente adicionais:**
   - cadastradas pelo usuário, por projeto, **só pela interface**, nunca lidas de arquivos do projeto;
   - mostradas na folha de confiança;
   - valores guardados nas Chaves do macOS, com escopo individual por projeto;
   - apagadas com a confiança, na revogação ou na expiração.

   O ambiente completo do usuário nunca é herdado.
4. **A primeira versão é lançada sem contenção adicional**, desde que os limites sejam comunicados com clareza e toda a higiene seja implementada. A pesquisa de contenção real é uma linha separada e não bloqueia a primeira versão.

## 4. Parâmetros

| Parâmetro | Valor | Quem altera |
| --- | --- | --- |
| Expiração da confiança e do "Continuar restrito" | 90 dias sem uso, fixo na primeira versão | Fundador |
| Retenção da referência após a expiração | Até 1 ano desde o último uso | Fundador |
| Checagem periódica da identidade da raiz | A cada poucos segundos; intervalo exato definido tecnicamente; baixo custo, fora da thread principal, com tempo limite | Engenharia, sem enfraquecer o compromisso da seção 3.2 |

## 5. Consequências

**Positivas**
- Nada do projeto executa sem decisão do usuário.
- A confiança resiste à troca de pasta no mesmo caminho.
- O modo restrito é útil de verdade: leitura, edição, destaque e navegação básica.
- Os pedidos são poucos (uma vez por projeto), preservando a atenção para a pergunta importante.
- Os registros têm prazo de vida, e a revogação não deixa rastro.

**Negativas**
- Mais pedidos em cópias, *worktrees*, restaurações e volumes de sessão.
- Projetos na raiz de volumes precisam ser movidos para uma subpasta.
- Pastas contêineres nunca são confiáveis.
- Commit pelo Orka exige confiança.
- Depois de uma revogação, voltar a confiar não mostra o que mudou.
- A revogação não garante o encerramento de serviços iniciados fora do controle do Orka.
- Na primeira versão, um projeto confiável não tem contenção.

## 6. Riscos residuais aceitos

1. Intervalo entre checagens periódicas da identidade da raiz.
2. O aviso de mudança de conteúdo não impede a execução.
3. Serviços iniciados pelo macOS fora da árvore do Orka e sem sandbox próprio, como o `SourceKitService`, e processos destacados deliberadamente podem continuar rodando depois da revogação.
4. Efeitos já produzidos não são desfeitos.
5. Sem contenção na primeira versão.
6. Programas maliciosos já rodando como o usuário têm caminhos além do registro de confiança.

## 7. Alternativas rejeitadas

| Alternativa | Motivo |
| --- | --- |
| Herança para subpastas ou "locais confiáveis" | Um clone num local confiável executaria sem decisão |
| Identidade só pelo caminho | Trocar a pasta no mesmo caminho herdaria a confiança |
| Marcador ou configuração de confiança dentro do projeto | Controlado pelo próprio projeto |
| Identidade pelo repositório remoto | Dado alterável pelo projeto; forks compartilham histórico |
| Permissões por recurso | O servidor de linguagem sozinho já executa código; seria falsa segurança |
| Pedir confiança de novo a cada mudança de conteúdo, ou a cada dependência nova | Fadiga; desgasta a pergunta da primeira abertura |
| Pergunta modal ao abrir | Interrompe quem só quer ler; treina o clique automático |
| Expiração por prazo fixo desde a concessão | Interromperia projetos ativos |
| Manter a referência após a revogação, ou perguntar no momento da revogação | Guarda dados contra a vontade expressa do usuário, ou acrescenta uma escolha sem informação suficiente |
| Persistir confiança ou "Continuar restrito" em volumes sem identidade estável ou em imagens de disco | Reabriria a troca no mesmo caminho, ou permitiria cópias com identidade igual |
| Confiança na raiz de volumes ou em pastas contêineres | Equivale a confiar em tudo o que for colocado ali depois |
| Contenção como pré-requisito da primeira versão | Bloquearia o produto por uma pesquisa de resultado incerto |

## 8. Dependências e sequência

- Este ADR **não autoriza** código de produção; segue a sequência da fundação e de `AGENT_COORDINATION.md`.
- A interface (textos finais, folha, Ajustes) passa por design antes da implementação, preservando o conteúdo obrigatório das seções 3.9 e 3.10.
- **Detalhe de implementação:** o critério técnico para reconhecer pastas contêineres além das citadas na seção 3.1, item 3. Ele não pode criar restrições além das aprovadas neste ADR.
- **Fora do escopo deste ADR:** o modelo de concorrência do cliente LSP, que é uma decisão separada e pendente.
- A **pesquisa de contenção** é uma linha separada e não bloqueia a primeira versão.
- A verificação de que servidores descobrem projetos em pastas acima de um arquivo aberto sozinho (seção 3.1, item 4) é feita na implementação. A regra já vale independentemente do resultado.
