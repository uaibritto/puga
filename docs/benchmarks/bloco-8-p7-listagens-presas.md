# Bloco 8, P7: listagens presas num volume que não responde

- **Data:** 2026-11-27
- **Máquina:** Mac mini (Macmini9,1), macOS 26.7.3 (25G342).
- **Pergunta:** a seção 7, item 6, ponto 2 da [ADR 0006](../decisions/0006-project-explorer.md) pede que "Tentar de novo" comece uma listagem nova numa thread nova e que valha o resultado mais recente. Antes de implementar: o que uma chamada realmente presa custa, o que ela impede e o que uma nova tentativa consegue fazer.
- **Código de medição (descartável):**
  - `poc/project-p7/main.swift`: chamadas diretas;
  - `poc/project-p7/sessao.swift`: a sessão real do projeto, com núcleo, fronteira, camada e observação;
  - para executar: `poc/project-p7/run.sh` (cerca de 2 minutos, sem sudo, sem rede).
- **Nada foi alterado no Puga.** Os parâmetros provisórios não mudaram, exceto onde a tabela diz qual valor a medição usou.

## 1. Como o volume deixa de responder de verdade

Uma imagem de disco (`hdiutil`, `-nobrowse`, sem sudo) é servida por um processo do próprio usuário, o `diskimages-helper`. Com `SIGSTOP` nesse processo, a E/S do volume fica pendente:

- uma leitura de pasta fora do cache fica presa no kernel em espera não interrompível (`ps` mostra o estado `UN`);
- com `SIGCONT`, ela volta.

Nada é simulado no Puga: são chamadas reais bloqueadas no sistema.

Volume usado: imagem APFS de 64 MB, com 40 pastas de 50 arquivos na raiz, mais uma cópia em `comum/`.

## 2. Resultados

### 2.1. Chamadas diretas (`openat` + `readdir`, como a T1; uma thread por chamada)

| Chamadas | Presas depois de 2 s | Threads | Descritores | Memória | Pasta em cache e `stat` na raiz | Depois de `SIGCONT` |
| --- | --- | --- | --- | --- | --- | --- |
| 1 pasta | 1 | +1 | +1 | +0,1 MB | respondem | volta em 13 ms, completa |
| 8 pastas | 5 | +5 | +5 | +0,2 MB | respondem | 10 ms, 8 de 8 completas |
| 32 pastas | 17 | +17 | +17 | +0,5 MB | respondem | 10 ms, 32 de 32 completas |
| **8 tentativas na mesma pasta** | **8** | **+8** | **+8** | +0,1 MB | respondem | 13 ms, 8 de 8 completas |

- **Custo de cada chamada presa:** uma thread e um descritor, presos até o volume responder. Memória desprezível. Nenhuma chamada é interrompida nem desiste sozinha.
- **Pastas presas:** nem todas as pastas "frias" ficam presas (5 de 8; 17 de 32). Parte dos blocos continua no cache do sistema depois de montar de novo. Uma pasta em cache e o `stat` na raiz continuam respondendo.
- **Retomada:** quando o volume volta, todas as chamadas terminam em cerca de 10 ms, com o resultado completo, e threads e descritores voltam ao início.
- **Nova tentativa:** é só mais uma thread e mais um descritor presos. Ela não termina antes da primeira.

### 2.2. Riscos fora da listagem

| Situação, com chamadas presas | Resultado |
| --- | --- |
| **Sair do processo** (`exit(0)`) | **O processo não termina** |
| **`SIGKILL`** no processo | **O processo não termina** enquanto o volume não responder; termina na hora depois de `SIGCONT` |
| Ejetar (`hdiutil detach`) | Não terminou em 10 s (em outra execução, recusou na hora com código 16, ocupado) |
| Ejetar forçado (`detach -force`) | Não terminou em 10 s |
| O processo da imagem morre (`SIGKILL`) | As chamadas voltam em ~11 ms e o volume é desmontado. **`readdir` devolve leituras parciais sem erro** (52, 42, 3 e 21 entradas, de 52) |

### 2.3. A sessão real do projeto (8 listagens simultâneas, o valor provisório)

**Projeto comum** (FSEvents; a raiz é uma pasta do volume):

- **Fila esgotada:** 12 pastas expandidas com o volume parado dão 8 listagens presas e 4 na fila.
- **Pastas em cache também esperam:** expandidas depois, ficam na fila atrás das presas e não são listadas em 3 s, embora o sistema as listasse na hora.
- **A conferência da raiz responde "encontrada"**, porque a raiz está em cache. Por isso "O volume não responde" (C4) **não aparece**, mesmo com tudo preso.
- **"Atualizar" numa pasta presa** acrescenta mais um pedido à fila (de 6 para 7). Não ajuda.
- **Retomada:** as 12 pastas são listadas, completas.
- **Volume morto:** se o processo da imagem morre com 8 listagens presas, as 8 terminam em "Volume indisponível", nas 3 execuções. **O núcleo não aceita a leitura parcial**, porque a conferência depois da leitura (`read_verified`) a recusa.

**Pasta ampla** (kqueue; a raiz é a raiz do volume):

- **Um descritor de observação preso para a sessão inteira.** Abrir o descritor kqueue de uma pasta expandida (`open` com `O_EVTONLY`, em `syncFolderWatchers`) roda na **fila de trabalho** da sessão e fica preso no kernel. A amostra das pilhas mostra `syncFolderWatchers` → `projectOpenFolder` → `__open`.
- **Tudo o que usa essa fila para:** novas rodadas de listagem (só 1 listagem saiu para 12 pastas), a aplicação dos resultados e a batida da conferência da raiz. **Nenhuma conferência produziu resultado**, e "O volume não responde" nunca aparece.
- **Encerrar** é imediato para a interface (0,0 ms) e nada é entregue depois. As threads presas só são liberadas quando o volume responde.
- **Volume morto:**
  - em 2 de 3 execuções, as 8 pastas ficaram **sem listagem e sem erro**, ou seja, "Carregando…" sem fim, sob o cabeçalho "Volume indisponível";
  - em 1 de 3, a raiz foi classificada como **"A pasta foi substituída"**, quando o certo seria "Volume indisponível": o ponto de montagem vazio apareceu antes de o núcleo saber que o volume tinha saído.

## 3. Diagnóstico

1. **"Tentar de novo" numa listagem presa não recupera nada.** A chamada presa não pode ser interrompida, e uma tentativa nova na mesma pasta fica presa do mesmo jeito (8 de 8). Cada tentativa só acumula uma thread e um descritor. Quando o volume volta, a chamada original termina em ~10 ms, completa. **Medido, não há caso em que a nova tentativa termine antes da original.**
2. **O dano real de uma chamada presa não é a pasta dela: é o que ela bloqueia em volta.**
   - **Fila do projeto:** 8 chamadas presas ocupam todas as vagas, e o resto do projeto para, inclusive pastas que responderiam na hora.
   - **Pasta ampla:** um único descritor de observação preso para a fila de trabalho e, com ela, a conferência da raiz.
3. **A detecção de "O volume não responde" (C4) não cobre o caso medido.** No projeto comum, a conferência passa pelo cache. Na pasta ampla, ela nem roda.
4. **Riscos que nenhuma tentativa resolve (limite do sistema):** com uma chamada presa, **o Puga não consegue sair** (nem por `SIGKILL`), e **ejetar falha ou trava**.
5. **O que já protege:** o núcleo recusa a leitura parcial quando o volume morre (`read_verified`); o `readdir` sozinho a apresentaria como completa. O encerramento não entrega nada depois (T5). Threads e descritores voltam ao normal quando o volume volta.

## 4. Proposta mínima (para aprovação; nada implementado)

Para fechar a pendência sem mudar decisões consolidadas:

| # | Proposta | Fundamento |
| --- | --- | --- |
| **A** | **No máximo uma listagem pendente por pasta**, a mesma regra da conferência da raiz (T6, C4). Enquanto a anterior não volta, a pasta mostra "Demorando…" **sem "Tentar de novo"**. Quando ela volta com erro, "Tentar de novo" é o "Atualizar" que já existe. Isso substitui o ponto 2 do item 6 ("nova thread, vale o mais recente") | Seção 3, item 1: a tentativa nova nunca termina antes e só acumula threads e descritores |
| **B** | **A observação kqueue e a batida da conferência saem da fila de trabalho**: abrir o descritor de uma pasta passa a rodar fora dela, e a batida ganha uma fila própria. Uma chamada presa deixa de parar a sessão e a detecção do C4 | Seção 2.3, pasta ampla |
| **C** | **Uma listagem presa além do limite de lentidão (5 s, já aprovado) libera a vaga dela na fila**: a thread continua presa, mas outra listagem do projeto pode começar. Com um teto de listagens presas por projeto, **cujo valor fica para o fundador decidir** | Seção 2.3: pastas em cache esperam atrás das presas |
| **D** | **Decisão do fundador:** uma listagem presa além do limite deve aplicar o efeito "O volume não responde" (C4) ao projeto, já que a conferência pelo cache não percebe? | Seção 3, item 3 |
| **E** | **Registrar como limitação conhecida:** com uma chamada presa, o Puga não sai e o volume não é ejetado até o sistema responder. A regra A evita piorar isso (sem acumular tentativas) | Seção 2.2 |

Fora desta pendência, achados para correção à parte (seção 2.3, pasta ampla com o volume morto):
- a raiz classificada como "substituída" em vez de "Volume indisponível";
- pastas que ficam sem listagem e sem erro.

## 5. Limites desta investigação

- **Tipo de volume:** um tipo só, imagem de disco com o processo suspenso. NFS e SMB (sem garantia de suporte) podem se comportar diferente: montagens NFS `soft` ou `intr` devolvem erro depois de um tempo. Sem servidor de rede, não foram medidos.
- **Cache do sistema:** depois de montar de novo, parte das pastas "frias" continuou no cache. Por isso as contagens de chamadas presas variam entre execuções; as conclusões não dependem disso.
- **Ejetar sem forçar:** variou entre execuções (recusa imediata com código 16, ou espera além de 10 s).
- **Cobertura:** uma máquina só, macOS 26.7.3.
