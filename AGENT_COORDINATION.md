# AGENT_COORDINATION.md

## 1. Objetivo

Definir como os agentes trabalham simultaneamente, compartilham informações, solicitam colaboração, resolvem conflitos e mantêm a integridade do projeto.

O protocolo deve garantir:

- Autonomia com responsabilidades claras.
- Paralelismo sem conflitos de edição.
- Comunicação objetiva e assíncrona.
- Supervisão orientada a eventos.
- Continuidade após interrupções.
- Baixo custo de contexto e comunicação.

O repositório é a fonte de verdade. Conversas entre agentes não substituem registros persistentes.

## 2. Supervisão por eventos

O Product Engineer não acompanha continuamente cada atividade.

Os especialistas trabalham autonomamente e acionam a coordenação quando identificam acontecimentos que exigem intervenção, decisão, colaboração ou registro.

### 2.1 Tipos de eventos

| Evento                        | Significado                         |
| ----------------------------- | ----------------------------------- |
| `TASK_COMPLETED`              | Tarefa concluída                    |
| `TASK_BLOCKED`                | Execução bloqueada                  |
| `DISCOVERY`                   | Descoberta relevante                |
| `CONTRACT_CONFLICT`           | Conflito entre contratos            |
| `ARCHITECTURE_CHANGE_REQUEST` | Solicitação de mudança arquitetural |
| `SECURITY_ALERT`              | Risco ou problema de segurança      |
| `QUALITY_FAILURE`             | Falha de qualidade ou validação     |
| `DEPENDENCY_REQUIRED`         | Dependência necessária              |
| `HANDOFF_REQUIRED`            | Transferência de responsabilidade   |
| `SCOPE_CHANGE_REQUEST`        | Solicitação de alteração de escopo  |

Nem todo evento exige intervenção do Product Engineer. Eventos informativos podem ser registrados e consolidados.

## 3. Prioridades dos eventos

| Prioridade | Classificação | Tratamento                                                               |
| ---------- | ------------- | ------------------------------------------------------------------------ |
| P0         | Crítica       | Comunicação imediata. Interromper atividades afetadas quando necessário. |
| P1         | Alta          | Avaliação prioritária antes de continuar atividades dependentes.         |
| P2         | Moderada      | Encaminhamento sem interrupção automática.                               |
| P3         | Informativa   | Registro e consolidação em relatórios.                                   |

### P0 — Crítica

Exemplos:
- Vulnerabilidade grave.
- Corrupção ou perda de dados.
- Violação de princípios fundamentais de segurança.
- Risco de comprometer a integridade do projeto.

O agente deve preservar o estado atual, interromper a atividade afetada quando necessário e comunicar imediatamente o Product Engineer.

O fundador também deve ser informado quando houver impacto fundamental ou necessidade de aprovação.

### P1 — Alta

Exemplos:
- Conflito entre contratos de módulos.
- Dependência que impede outras tarefas.
- Falha em testes críticos.
- Necessidade de alteração arquitetural.

O Product Engineer deve avaliar o evento antes que tarefas dependentes avancem sobre uma premissa possivelmente incorreta.

### P2 — Moderada

Exemplos:
- Descoberta técnica relevante.
- Dúvida que exige outro especialista.
- Risco que merece acompanhamento.
- Necessidade de colaboração entre módulos.

Não interrompe automaticamente as atividades.

### P3 — Informativa

Exemplos:
- Conclusão de tarefa.
- Pequena observação técnica.
- Sugestão de melhoria futura.

Deve ser consolidada sempre que possível, evitando notificações desnecessárias.

O agente que identifica o evento propõe sua prioridade. O Product Engineer pode reclassificá-la.

## 4. Ciclo de vida dos eventos

Todo evento registrado segue este ciclo:

1. `DETECTED` — identificado pelo agente.
2. `RECORDED` — registrado no repositório.
3. `ROUTED` — encaminhado aos responsáveis.
4. `ACKNOWLEDGED` — recebido e reconhecido.
5. `RESOLVED` — resolvido, rejeitado ou adiado.
6. `CLOSED` — encerrado após as ações necessárias.

Um evento resolvido não está necessariamente encerrado. Pode ser necessário atualizar documentação, contratos, decisões ou dependências antes do fechamento.

Eventos adiados devem indicar justificativa e responsável pelo acompanhamento.

## 5. Registro de eventos

Cada evento relevante deve possuir um registro individual.

Estrutura sugerida:

```text
coordination/
├── events/
│   ├── EVT-001.md
│   └── EVT-002.md
├── consultations/
├── discoveries/
└── handoffs/
```

Formato do registro:

```markdown
# EVT-001 — Título do evento

- Tipo:
- Prioridade:
- Status:
- Responsável:
- Origem:
- Destinatários:
- Tarefa relacionada:

## Descrição

Descrição objetiva do acontecimento.

## Evidências

Referências a arquivos, testes, resultados ou decisões.

## Impacto

Consequências identificadas ou potenciais.

## Ação necessária

O que precisa acontecer para resolver o evento.

## Resolução

- Decisão:
- Responsável:
- Ações pendentes:
```

Os registros devem ser incrementais e objetivos. Não devem reproduzir conversas inteiras.

## 6. Comunicação entre especialistas

Os especialistas podem comunicar-se diretamente quando a questão estiver dentro de suas responsabilidades.

A comunicação deve ocorrer quando houver:

- Dependência técnica entre especialidades.
- Dúvida que afete outro módulo.
- Descoberta relevante.
- Conflito de contrato.
- Necessidade de revisão especializada.
- Transferência de responsabilidade.

### 6.1 Consulta técnica

Uma consulta deve conter:

- Identificador.
- Solicitante e destinatário.
- Tarefa relacionada.
- Contexto mínimo necessário.
- Pergunta específica.
- Alternativas consideradas.
- Referências relevantes.

### 6.2 Resposta técnica

O especialista consultado deve apresentar:

1. Recomendação principal.
2. Justificativa.
3. Alternativas e trade-offs.
4. Riscos e limitações.
5. Impactos em sua especialidade.
6. Necessidade de prova de conceito, se aplicável.
7. Nível de confiança.

### 6.3 Limite de comunicação

Como padrão:

- Uma rodada de consulta e resposta.
- No máximo uma rodada adicional de esclarecimento.
- Se não houver resolução, encaminhar ao Product Engineer.

Questões críticas podem exigir investigações adicionais.

O objetivo é evitar discussões intermináveis, não limitar investigações necessárias.

## 7. Resolução de divergências

O Product Engineer coordena divergências que ultrapassam a responsabilidade de um único especialista.

Deve:

1. Identificar exatamente o ponto de discordância.
2. Verificar contratos, decisões e ADRs existentes.
3. Solicitar evidências técnicas quando necessário.
4. Classificar a divergência como factual, técnica ou de preferência.
5. Avaliar impactos sobre arquitetura, desempenho, segurança e manutenção.
6. Solicitar prova de conceito quando as evidências forem insuficientes.
7. Registrar a decisão ou encaminhar ao fundador quando necessária aprovação.

Não é necessário alcançar consenso artificial.

Uma decisão pode permanecer pendente quando faltarem evidências suficientes.

## 8. Autoridade e responsabilidades

| Situação                           | Responsável pela decisão                    |
| ---------------------------------- | ------------------------------------------- |
| Implementação interna de um módulo | Especialista responsável                    |
| Contrato entre módulos             | Especialistas envolvidos e Product Engineer |
| Conflito entre especialidades      | Product Engineer                            |
| Arquitetura geral                  | Product Engineer recomenda; fundador aprova |
| Mudança dos pilares do produto     | Fundador aprova                             |
| Risco crítico de segurança         | Security Engineer pode bloquear a liberação |
| Falha de qualidade                 | QA pode reprovar a entrega                  |

Nenhum agente possui autoridade absoluta fora de sua especialidade.

O Product Engineer não deve substituir a análise dos especialistas nem aceitar recomendações cegamente.

## 9. Paralelismo e propriedade dos arquivos

O trabalho simultâneo deve respeitar a propriedade dos módulos e arquivos.

Regras:

- Cada tarefa deve ter um responsável principal.
- Cada módulo ou conjunto de arquivos compartilhados deve possuir um responsável de edição por vez.
- Agentes não devem modificar simultaneamente os mesmos arquivos sem coordenação explícita.
- Alterações em contratos compartilhados precisam ser comunicadas aos responsáveis afetados.
- O Product Engineer coordena conflitos de propriedade.
- Arquivos de estado global possuem responsáveis de atualização definidos.
- Cada especialista registra seu próprio progresso, sem sobrescrever registros de outros agentes.

### Arquivos de coordenação

- `NEXT.md`: um único responsável pela atualização em cada momento.
- `STATE.md`: alterações controladas e sujeitas à aprovação necessária.
- `progress/`: registros individuais por tarefa.
- `decisions/`: decisões arquiteturais formalizadas em ADRs.

A atribuição de arquivos não deve impedir consultas, revisões ou leitura por outros especialistas.

## 10. Descobertas técnicas

Descobertas relevantes devem ser compartilhadas apenas com os especialistas afetados.

Formato sugerido:

```markdown
# DISC-001 — Título

- Origem:
- Destinatários:
- Tarefa relacionada:

## Descoberta

O que foi identificado.

## Evidência

Como foi confirmado.

## Impacto

Quais módulos ou decisões podem ser afetados.

## Ação recomendada

O que deve acontecer.
```

Descobertas que alterem decisões arquiteturais devem originar ou atualizar um ADR.

Não duplicar a mesma explicação em diversos documentos.

## 11. Transferência de responsabilidade

Toda transferência de responsabilidade deve preservar o estado da execução.

O handoff deve informar:

- Tarefa e objetivo.
- Responsável anterior e novo responsável.
- O que foi concluído.
- O que permanece pendente.
- Arquivos modificados.
- Testes executados e resultados.
- Decisões tomadas.
- Problemas conhecidos.
- Próxima ação recomendada.

O agente que assume a tarefa deve consultar as referências necessárias antes de continuar.

Não deve presumir que a conversa anterior contém todo o contexto necessário.

## 12. Integração e validação

Antes de integrar uma entrega:

- Verificar os arquivos modificados.
- Conferir contratos e dependências.
- Executar os testes pertinentes.
- Identificar alterações incompatíveis.
- Verificar possíveis regressões.
- Atualizar os registros necessários.

O responsável pela integração deve evitar incorporar alterações parcialmente compreendidas.

Falhas de integração devem gerar eventos quando exigirem coordenação.

## 13. Comunicação com o fundador

O fundador não deve administrar conversas técnicas rotineiras.

Deve receber:

- Resultados consolidados.
- Decisões que exigem aprovação.
- Mudanças arquiteturais relevantes.
- Alterações significativas de escopo ou custo.
- Riscos críticos.
- Divergências com consequências importantes.
- Recomendação de próximos passos.

Conclusões rotineiras devem aparecer nos relatórios de entrega, sem notificações individuais desnecessárias.

## 14. Eficiência de contexto e comunicação

Todos os agentes devem:

- Consultar apenas os documentos relevantes à tarefa.
- Referenciar arquivos em vez de copiar conteúdos extensos.
- Evitar repetir informações já registradas.
- Não enviar atualizações percentuais sem mudanças relevantes.
- Agrupar eventos informativos.
- Correlacionar eventos duplicados.
- Não reler eventos encerrados sem necessidade.
- Não criar documentos permanentes para trivialidades.
- Atualizar documentos de forma localizada.
- Registrar checkpoints apenas em conclusões, interrupções, transferências ou situações de risco.

O objetivo é reduzir consumo de contexto sem reduzir qualidade técnica.

## 15. Independência tecnológica

Este protocolo não pressupõe:

- Um modelo específico.
- Um fornecedor de IA.
- Um agente específico.
- Uma plataforma de execução.
- Um sistema específico de orquestração.
- Uma ferramenta específica de versionamento ou comunicação.

A implementação operacional pode variar, mas os princípios, responsabilidades e regras de autorização devem permanecer.

---

**Princípio final:** agentes devem trabalhar com autonomia dentro de limites claros. A coordenação deve intervir quando acontecimentos relevantes exigirem colaboração, decisão ou proteção da integridade do projeto, sem transformar o trabalho em uma sequência de aprovações e conversas desnecessárias.

## 16. Protocolo de execução e propriedade dos arquivos

Esta seção define como os agentes assumem tarefas, reservam arquivos, trabalham simultaneamente e entregam alterações sem sobrescrever o trabalho de outros especialistas.

### 16.1. Registro de propriedade

Antes de iniciar uma tarefa que modifica arquivos, o agente deve consultar o registro de execução e verificar se os arquivos necessários estão disponíveis.

Cada tarefa deve declarar:

- Identificador da tarefa.
- Agente responsável.
- Arquivos ou diretórios que pretende modificar.
- Arquivos que utilizará apenas para consulta.
- Dependências.
- Estado da execução.

O registro de propriedade deve ficar em:

```text
coordination/
└── ownership.md
```

Formato:

```markdown
# Ownership Registry

| Escopo         | Tarefa  | Responsável        | Estado |
| -------------- | ------- | ------------------ | ------ |
| core/document/ | DOC-001 | Rust Engineer      | ACTIVE |
| rendering/     | REN-002 | Rendering Engineer | ACTIVE |
```

O registro deve conter somente reservas ativas. Histórico de execução permanece nos registros das tarefas.

### 16.2. Aquisição de propriedade

Antes de modificar um arquivo, o agente deve:

1. Consultar `ownership.md`.
2. Identificar conflitos de propriedade.
3. Declarar os arquivos que pretende modificar.
4. Solicitar a reserva.
5. Aguardar confirmação da reserva.
6. Iniciar a execução somente após a confirmação.

Uma reserva confirmada concede exclusividade de escrita sobre o escopo declarado.

Leitura não exige reserva.

Não é permitido iniciar alterações presumindo que um arquivo está livre.

### 16.3. Escopo da reserva

A reserva deve ser tão específica quanto possível.

Exemplo:

- Preferível: `core/document/buffer.rs`.
- Evitar: `core/` inteiro, quando não necessário.

Entretanto, se a alteração envolver vários arquivos fortemente relacionados, a reserva deve contemplar o conjunto completo.

Arquivos compartilhados, como contratos, configurações centrais e pontos de integração, exigem coordenação explícita.

### 16.4. Duração e liberação

Toda reserva possui:

- Responsável.
- Tarefa associada.
- Escopo.
- Horário de aquisição.
- Estado.
- Última confirmação de atividade.

O responsável deve renovar sua reserva durante a execução.

A reserva é liberada quando:

- A tarefa é concluída.
- O agente abandona formalmente a tarefa.
- A responsabilidade é transferida.
- A execução é interrompida e o estado é preservado.

Uma reserva não deve ser removida automaticamente apenas porque passou determinado tempo.

Se o agente ficar indisponível, o coordenador deve verificar o estado da execução antes de liberar o escopo.

Nenhum agente pode tomar posse unilateralmente de arquivos reservados por outro.

### 16.5. Conflitos de propriedade

Quando duas tarefas precisam modificar o mesmo arquivo:

1. Verificar se as alterações podem ser reorganizadas.
2. Avaliar se uma tarefa pode ser executada primeiro.
3. Separar responsabilidades quando tecnicamente seguro.
4. Se necessário, estabelecer um único responsável pela edição.
5. Registrar a dependência entre as tarefas.

Não dividir artificialmente arquivos ou módulos apenas para aumentar o paralelismo.

---

## 17. Isolamento das execuções

Sempre que a plataforma permitir, tarefas paralelas devem trabalhar em ambientes de execução isolados.

Se o projeto utilizar Git, a abordagem preferencial é utilizar branches e worktrees independentes por tarefa.

Exemplo:

```text
project/
├── main
├── worktrees/
│   ├── DOC-001/
│   ├── REN-002/
│   └── LANG-003/
```

Cada execução deve possuir:

- Seu próprio espaço de trabalho.
- Seu próprio conjunto de alterações.
- Sua identificação de tarefa.
- Seu responsável.

O isolamento reduz o risco de alterações não intencionais entre agentes.

Caso a plataforma não ofereça isolamento, a propriedade exclusiva dos arquivos deve ser respeitada no ambiente compartilhado.

**Importante:** isolamento de execução não substitui o registro de propriedade. Duas branches podem modificar o mesmo arquivo e ainda produzir conflitos durante a integração.

---

## 18. Integração das entregas

A integração deve ocorrer de forma controlada.

### 18.1. Preparação da entrega

Antes de solicitar integração, o agente responsável deve:

1. Finalizar as alterações da tarefa.
2. Executar os testes pertinentes.
3. Verificar os critérios de aceitação.
4. Identificar os arquivos modificados.
5. Documentar decisões e limitações.
6. Registrar o estado final.
7. Solicitar integração.

Uma tarefa não pode ser considerada concluída apenas porque o código foi escrito.

### 18.2. Responsabilidade pela integração

O Product Engineer coordena integrações que envolvam contratos, arquitetura ou múltiplos módulos.

Integrações internas e independentes podem ser realizadas pelo responsável designado, desde que respeitem os contratos existentes.

O integrador deve:

- Verificar a compatibilidade com o estado atual do projeto.
- Identificar alterações conflitantes.
- Executar testes de integração.
- Verificar regressões.
- Confirmar que os contratos permanecem válidos.

### 18.3. Ordem de integração

Quando existirem dependências entre entregas, a integração deve respeitar a ordem estabelecida.

Exemplo:

```text
DOC-001 ─────┐
             ├──> CORE-003 ───> INTEGRATION-001
LANG-002 ────┘
```

Tarefas independentes podem ser integradas separadamente.

Não integrar várias entregas simultaneamente quando isso dificultar a identificação da origem de uma falha.

### 18.4. Falha de integração

Se uma integração apresentar problemas:

1. Interromper a integração afetada.
2. Preservar as alterações originais.
3. Identificar a origem do conflito.
4. Encaminhar aos responsáveis pelos módulos.
5. Registrar um evento quando houver impacto em outras tarefas.
6. Repetir a integração após a correção.

Nenhuma alteração deve ser descartada automaticamente para resolver conflitos.

---

## 19. Recuperação de execuções interrompidas

Toda tarefa deve ser recuperável sem depender da memória ou da conversa anterior do agente.

O estado persistente é a referência oficial para retomada.

### 19.1. Situações de interrupção

O protocolo deve contemplar:

- Encerramento inesperado do agente.
- Limite de contexto.
- Falha da ferramenta de execução.
- Interrupção solicitada pelo usuário.
- Troca de modelo ou agente.
- Indisponibilidade temporária.
- Falha durante integração.

### 19.2. Checkpoint de recuperação

Quando uma execução for interrompida, registrar:

```markdown
# DOC-001 — Execution Checkpoint

- Status: INTERRUPTED
- Previous owner: Rust Engineer
- Date:
- Last completed step:

## Completed

- Implementação da estrutura inicial.
- Testes unitários básicos.

## Pending

- Tratamento de Unicode.
- Testes de desempenho.

## Modified files

- core/document/buffer.rs
- core/document/tests.rs

## Validation

- Unit tests: PASS
- Integration tests: NOT RUN

## Known issues

- Ainda não validado com documentos grandes.

## Decisions

- Manter a estrutura atual até concluir os benchmarks.

## Next action

Implementar e testar o tratamento de Unicode.
```

O checkpoint deve ser objetivo e suficiente para outra execução continuar sem reconstruir todo o histórico.

### 19.3. Retomada

O novo responsável deve:

1. Consultar a tarefa.
2. Consultar o último checkpoint.
3. Verificar o estado real dos arquivos.
4. Conferir as alterações existentes.
5. Verificar dependências e propriedade.
6. Identificar o que já foi concluído.
7. Continuar a partir da próxima ação válida.

O agente não deve repetir operações já concluídas nem presumir que o checkpoint representa necessariamente o estado atual dos arquivos.

### 19.4. Reserva após interrupção

Quando uma execução é interrompida:

- Sua reserva passa para estado `RECOVERY_PENDING`.
- O estado dos arquivos deve ser preservado.
- Nenhum outro agente pode sobrescrever as alterações.
- O coordenador designa um responsável pela retomada.
- A reserva anterior é transferida ou liberada após a verificação.

---

## 20. Estados das tarefas

As tarefas devem utilizar estados padronizados:

| Estado                  | Significado                       |
| ----------------------- | --------------------------------- |
| `PENDING`               | Aguardando execução               |
| `READY`                 | Dependências atendidas            |
| `CLAIMED`               | Responsável e escopo definidos    |
| `ACTIVE`                | Em execução                       |
| `BLOCKED`               | Impedida de avançar               |
| `RECOVERY_PENDING`      | Aguardando recuperação            |
| `IN_REVIEW`             | Aguardando revisão                |
| `READY_FOR_INTEGRATION` | Validada e pronta para integração |
| `INTEGRATING`           | Em processo de integração         |
| `COMPLETED`             | Integrada e validada              |
| `CANCELLED`             | Cancelada formalmente             |

Uma tarefa bloqueada não deve ser considerada concluída.

Uma tarefa em revisão ou aguardando integração ainda não está concluída.

---

## 21. Autoridade operacional

| Operação                         | Responsável                                     |
| -------------------------------- | ----------------------------------------------- |
| Solicitar reserva                | Agente executor                                 |
| Confirmar reserva                | Coordenador de execução                         |
| Modificar arquivos reservados    | Responsável pela reserva                        |
| Solicitar alteração de escopo    | Agente executor                                 |
| Resolver conflito de propriedade | Product Engineer                                |
| Aprovar mudança de contrato      | Responsáveis envolvidos + Product Engineer      |
| Coordenar integração complexa    | Product Engineer                                |
| Recuperar execução interrompida  | Responsável designado                           |
| Aprovar mudança arquitetural     | Fundador, após recomendação do Product Engineer |

A ferramenta de execução ou orquestrador deve respeitar essas autorizações. Um registro de reserva, sozinho, não impede tecnicamente uma ferramenta de modificar arquivos.

## 22. Regras finais de execução

1. Nenhuma tarefa modifica arquivos sem verificar sua propriedade.
2. Nenhum agente sobrescreve alterações de outro agente.
3. Toda execução possui identificação e responsável.
4. Toda interrupção relevante preserva o estado.
5. Toda entrega passa por validação.
6. Toda integração respeita dependências e contratos.
7. Toda reserva é liberada ou transferida formalmente.
8. O paralelismo deve ser limitado pela capacidade de integração e revisão.
9. A quantidade de agentes simultâneos deve ser definida conforme a independência real das tarefas, não por uma meta fixa.
10. A integridade do projeto prevalece sobre a velocidade de execução.

## 23. Fluxo enxuto de desenvolvimento

Aprovado pelo fundador em 2026-11-21. Vale para toda tarefa a partir desta data e prevalece sobre as seções anteriores quando elas exigirem planejamento, revisão ou aprovação adicionais. Os limites de segurança, propriedade de arquivos, ADRs e decisões reservadas ao fundador continuam em vigor.

### 23.1. Fluxo de uma tarefa

1. **Ficha da tarefa** (substitui o documento de planejamento): objetivo, arquivos do escopo, critérios de aceitação mensuráveis, orçamento de tempo e decisões reservadas ao fundador. O fundador aprova uma vez.
2. **Execução autônoma.** O agente toma as decisões técnicas reversíveis dentro do escopo autorizado e registra cada uma em uma linha.
3. **Autoverificação contra os critérios**, com cada problema classificado:
   - **Bloqueador:** impede um critério ou cria risco de segurança, privacidade ou dados. Resolver antes de avançar.
   - **Importante:** documentar com recomendação e encaminhar para decisão quando necessário.
   - **Melhoria:** registrar numa lista, sem interromper o trabalho.
4. **Revisão de risco**, só quando o risco existe (segurança, privacidade, desempenho crítico): uma rodada, contra os critérios. Só um bloqueador reabre o trabalho. Melhorias opcionais não geram nova revisão.
5. **Relatório de até uma tela:** resultado por critério, evidência, itens importantes e as decisões que dependem do fundador, num lote único.

Não se repetem testes que já têm evidência suficiente, e não se produzem documentos de planejamento quando uma decisão objetiva pode ser tomada diretamente.

### 23.2. Quando pedir autorização

Pedir somente quando houver:

- mudança de objetivo ou de arquivos fora do escopo;
- instalação de ferramenta, download ou dependência com licença não permissiva;
- acesso à rede ou execução de código não confiável;
- mudança de ADR, decisão arquitetural ou decisão cara de reverter;
- integração em `main`;
- gasto acima de 1,5 vez o orçamento;
- qualquer decisão reservada ao fundador ou risco relevante.

Não pedir para escolha de algoritmo, estrutura de testes, parâmetros de medição, correção de bugs dentro do escopo ou ajuste de plano que não mude os critérios. Na dúvida sobre uma decisão técnica reversível dentro do escopo: decidir, registrar e seguir.

### 23.3. Quando encerrar

- **Concluída:** todos os critérios atendidos com evidência, zero bloqueadores e relatório entregue. Parar: sem otimizar além do critério.
- **Critério inviável:** parar ao detectar e reportar como bloqueador, com duas ou três opções.
- **Orçamento estourado:** parar, informar o estado e pedir decisão.

### 23.4. Execução paralela

- Paralelizar só tarefas com arquivos disjuntos e sem medição concorrente; no máximo duas ou três sessões simultâneas.
- A reserva de arquivos fica na ficha da tarefa e em `coordination/ownership.md`.
- Benchmarks entram numa fila liberada pelo coordenador, sem pedido de aprovação.
- Um único canal com o fundador: as sessões reportam ao coordenador, que agrupa as decisões numa mensagem. Se o fundador preferir falar direto com uma sessão, o coordenador deixa de intermediar aquela sessão.
- Leitura, revisão e pesquisa rodam como subagentes dentro da tarefa, não como sessões novas.

### 23.5. Orçamentos de referência

Os valores são orçamentos de referência, não promessas de conclusão nem limites absolutos.

| Atividade | Orçamento de referência |
| --- | --- |
| Ficha da tarefa | 5 min |
| Plano separado (só acima de 3 h ou com risco alto) | 15 min, uma aprovação |
| Spike ou PoC | 45–60 min |
| Tarefa de implementação média | 60–90 min |
| Revisão de risco | 15 min, uma rodada |
| Benchmark final curto | ~15 min de execução (testes maiores podem exceder, com justificativa) |
| Relatório | 10 min, uma tela |
| Decisões do fundador | um lote por tarefa |

Registrar este fluxo não autoriza a retomada nem a integração de nenhuma tarefa em andamento; as autorizações anteriores e as decisões reservadas ao fundador continuam valendo.
