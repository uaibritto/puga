# Bloco 8, P4: adaptadores de observação e conferência periódica da raiz

- **Data:** 2026-11-26
- **Máquina:** Mac mini (Macmini9,1), macOS 26.7.3 (25G342).
- **Base:** [ADR 0006](../decisions/0006-project-explorer.md) (T3, T3-K, T4, T6, seção 6.2, C2, C4), A2 aprovado; camada Swift em [`bloco-8-p3-camada-swift.md`](bloco-8-p3-camada-swift.md).
- **Código:**
  - `app/Sources/ProjectObservation.swift`: os adaptadores;
  - `app/Sources/ProjectSession.swift`: o motor integra os adaptadores e a conferência;
  - `ffi/src/project.rs`: travas separadas e o descritor da raiz emprestado;
  - `core/src/project/{mod,root}.rs`: correções e acessos mínimos;
  - testes em `app/tests/project-observation/` e `core/tests/project.rs`.
- **Fora desta etapa:** explorador visual, interface e escolha de valores de produto.

## 1. O que foi implementado

| Parte | Como |
| --- | --- |
| **Projetos comuns: FSEvents** (T3) | Fluxo na raiz com `FileEvents`, `NoDefer`, `WatchRoot` e latência de 0,05 s, numa fila própria. Os caminhos chegam como `char*` e viram `Data` sem passar por `String`; o núcleo compara em bytes e descarta o desconhecido (§5.2). Perda (`UserDropped`, `KernelDropped`) e `RootChanged` releem o que é conhecido; `MustScanSubDirs` relê a subárvore; `RootChanged` também pede a conferência. Quando a raiz muda de caminho, o fluxo é refeito no caminho novo |
| **Pastas amplas: kqueue** (T3-K, §6.2) | Um `O_EVTONLY` por pasta que **o núcleo autorizou pelo orçamento** (`DispatchSource`, `EVFILT_VNODE`). O descritor é conferido contra o identificador da pasta. Sem descritor disponível (`EMFILE`), a pasta volta ao orçamento como "não observada", sem outro mecanismo. Recolher, expandir e "Atualizar" sincronizam os descritores |
| **Raiz** (A2, C2) | O `O_EVTONLY` do A2 é **emprestado** pelo núcleo (não é fechado aqui), com uma geração que muda quando o núcleo o troca. Numa pasta ampla, ele é o observador kqueue da raiz, sem um segundo descritor de observação. `DELETE`, `RENAME` e `REVOKE` pedem a conferência; `REVOKE` solta os descritores na hora |
| **Conferência periódica** (T6, C4) | Fila própria. **No máximo uma pendente**: enquanto houver uma, não começa outra e `checkRoot()` devolve falso, para a interface não oferecer "Tentar de novo". Passado o tempo limite: `notResponding` ("O volume não responde"). A árvore fica "verificando" e nenhuma listagem nova sai; o modelo não é apagado e nada é tratado como exclusão. Quando a raiz volta, tudo é relido |
| **Resultados da conferência** | `found` com caminho novo: o fluxo é refeito. Volume fora, não encontrada ou substituída: a observação para e nenhuma listagem nova sai (T6: deixa de listar até ser reaberto). A readoção depois de remontar é pela identidade (A2) |
| **Ritmo das releituras** (T4) | Releituras vindas de avisos são agrupadas por um intervalo mínimo, e a primeira depois de um período quieto é imediata. Pedidos da interface (expandir, Atualizar) são imediatos |
| **Encerramento** (T5) | Para a observação, depois marca encerrado, cancela e libera. Os descritores da raiz são soltos com os objetos da fronteira |

**Parâmetros sem valor de produto escolhido:** o intervalo mínimo entre releituras, o intervalo e o tempo limite da conferência, o limite de listagens simultâneas e a reserva do orçamento são de quem cria a sessão. Os testes usam 0,05 s, 0,3 s e 1,0 s. Só a latência do FSEvents (0,05 s) é valor aprovado.

## 2. Testes (`app/tests/run-project-observation-tests.sh`)

**64 verificações, 0 falhas, em 3 execuções seguidas**, com eventos reais do sistema.

| Cenário | Resultado |
| --- | --- |
| Criação numa pasta expandida (FSEvents, sem marcação manual) | refletida em **13 ms** (critério 5: até ~1 s) |
| Renomear, apagar, salvar atômico | modelo igual ao disco; renomeação pelo identificador; salvamento atômico como substituição |
| Pasta conhecida movida entre pastas conhecidas | o mesmo nó; a expansão abaixo acompanha |
| Mudança numa pasta não expandida | evento descartado; **nenhuma releitura** |
| **Enxurrada de 5 mil arquivos** | 4.900–5.000 eventos → **7–8 rodadas de releitura**; modelo igual ao disco em 0,32–0,38 s; **maior pausa da thread principal: 4,2–5,2 ms** |
| Eventos sintéticos: marcador "removido" num arquivo que existe, duplicados, caminho de fora | a releitura decide; nada é aceito pelo marcador |
| Perda (`UserDropped`) e `MustScanSubDirs` sintéticos | tudo o que é conhecido relido; subárvore relida |
| Raiz movida | `RootChanged` → conferência → caminho novo; observação continua no caminho novo |
| **Raiz apagada depois de movida** (o FSEvents não avisa) | "Pasta não encontrada" pela conferência periódica |
| Raiz substituída | "A pasta foi substituída"; nada da pasta nova é listado |
| **Volume que não responde** (conferência presa por um gancho de teste) | uma conferência só; `checkRoot()` recusado enquanto pendente; "O volume não responde" depois do tempo limite; árvore verificando; modelo mantido; nenhuma listagem nova; quando a raiz volta, tudo é relido |
| Raiz de volume (pasta ampla, imagem APFS), orçamento 3 | raiz + 2 pastas com descritor, a terceira "não observada"; descritores: o do A2 + a pasta conferida + 2 pastas |
| kqueue: criação numa pasta observada e na raiz | percebidas |
| Pastas não observadas ou não expandidas | nenhum aviso, nenhuma leitura |
| Recolher; "Atualizar" com descritor livre | descritor fechado e devolvido ao orçamento; a pasta passa a ser observada e é relida |
| Pasta observada renomeada | o mesmo nó; o descritor acompanha a pasta |
| **Descritores esgotados** (o teste ocupa todos) | a listagem dá erro (nunca lista vazia); de volta, "Atualizar" lista |
| **Ejetar sem forçar com o projeto aberto e observado** | ejeção aceita; "Volume indisponível"; descritores fechados; **modelo mantido** |
| Volume remontado | raiz readotada pela identidade; observação refeita; tudo relido; observação funcionando |
| Encerrar tudo | orçamento em 0; descritores do processo de volta ao início; nada entregue depois |

**Regressões:**

| Bateria | Resultado |
| --- | --- |
| Camada (P3) | 42 ok |
| Fronteira do projeto (P2) | 30 ok |
| Fronteira anterior (B5.13) | 116 ok |
| `cargo test --workspace` | 20 baterias ok; núcleo do projeto com 19 testes |
| Diferencial do RB1 com 300 sementes | ok |
| Clippy | sem avisos |
| App | compila |
| Executável final | 0 símbolos de rede, 0 de `select`/`poll` |

## 3. Problemas encontrados e corrigidos

1. **Núcleo: "não encontrada" de uma pasta só movida derrubava as subpastas expandidas** quando chegava antes do lote da pasta pai. Agora as subpastas ficam até a releitura da pai decidir, e essa releitura é pedida.
2. **Núcleo: depois de ejetar, o ponto de montagem vazio era tomado por "pasta substituída".** Agora, depois de um `REVOKE`, uma pasta de outro volume no caminho (ou nada no caminho) continua "volume indisponível" até o volume original voltar.
3. **Núcleo: "volume indisponível" apagava a última listagem e as subpastas**, o que contraria C4. Agora a última listagem fica, marcada pelo erro (nunca apresentada como atual), e as subpastas também ficam.
4. **Fronteira: uma conferência presa travava as listagens**, que dividiam a mesma trava. Agora as travas são separadas: listagens e consultas nunca esperam a conferência.
5. **Fronteira: sem descritor para copiar a pasta conferida**, a pasta ficava "verificando" para sempre. Agora é um erro aplicável.
6. **Camada:** recolher e expandir não sincronizavam os observadores kqueue, e encerrar não soltava os descritores da raiz.

Cada correção do núcleo tem teste:
- `volume_indisponivel_nao_apaga_o_modelo`;
- o teste de erro em lote anterior, ajustado;
- os cenários de ejeção da P4.

## 4. Limitações que permanecem

- **Valores de produto em aberto:** o intervalo entre releituras (a T4 deixou os 250 ms a confirmar; os testes usam 50 ms), o intervalo e o tempo limite da conferência, os limites de concorrência e a reserva. **O limite de descritores do processo não é elevado:** o orçamento usa o limite efetivo, e 2.048 continua candidato.
- **Atividade de metadados depois de enxurradas:** o sistema (por exemplo, a indexação) gera eventos nos arquivos novos por alguns segundos, e a pasta é relida, agrupada (cerca de 1 rodada por segundo). Os marcadores não são usados para descartar esses eventos (T4). O custo é pequeno, mas a pasta fica "suja" por instantes.
- **A raiz usa 2 descritores:** o do A2, que é também o observador kqueue da raiz e conta uma vez no orçamento, e a pasta conferida, base das listagens. Nos projetos comuns, o FSEvents com `WatchRoot` acrescenta profundidade + 4 descritores (P1).
- **"Não responde" foi simulado** por um gancho que prende a conferência. Um volume de rede real que não responde não foi testado (sem servidor). Antes do tempo limite, uma listagem pode ficar presa numa vaga da fila de listagens.
- **SMB e outros volumes de rede:** sem garantia. A pasta ampla foi testada em imagem APFS; exFAT não foi testado nesta etapa.
- **Interface:** a camada já entrega os estados, mas mostrá-los é das partes seguintes:
  - "verificando" depois de 300 ms;
  - "O volume não responde";
  - "possivelmente desatualizada" com "Atualizar";
  - o erro sobre a última listagem num volume indisponível.
- **Uma máquina**, macOS 26.7.3; macOS 15 não testado.
