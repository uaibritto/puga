# Bloco 8: passos 1 a 4 da conclusão (implementação e validação automatizáveis)

- **Data:** 2026-11-28
- **Máquina:** Mac mini (Macmini9,1), macOS 26.7.3 (25G342).
- **Base:** avaliação do estado do Bloco 8 e sequência aprovada pelo fundador (passos 1 a 7); [ADR 0006](../decisions/0006-project-explorer.md).

| Passo | Commit | Resultado |
| --- | --- | --- |
| 1. Lista de raízes no núcleo (§2, item 2) | `114325f` | O modelo guarda a lista de raízes; na parte 1, uma só (`ROOT`). As regras de "é a raiz" (recolher, caminhos de evento, `MustScanSubDirs`) consultam a lista. Sem mudança de comportamento. Teste novo no núcleo |
| 2. Raiz com o volume morto | `68d374d` | **Defeito não confirmado** com o motor atual: "Volume indisponível" em **22 de 22 rodadas**, metade com listagens e aberturas kqueue presas antes da morte do volume. A ocorrência da P7 foi medida com o motor anterior à P8. Código da raiz inalterado; o teste (T7R) fica como guarda |
| 3. `Puga.app` final pelo Finder | `d817bf1` | Log do sistema: **recebido 256, em uso 2.048**; pasta aberta como projeto (janela pelo servidor de janelas; 3 descritores na pasta); encerramento normal, sem relatório de queda. Roteiro: `poc/project-p9/verificar-app.sh` |
| 4. Regressão completa | este commit | Tudo verde, inclusive a **E7 (acessibilidade): 45 ok, 0 falhas**, rodada com a sessão desbloqueada |

## Regressão (passo 4)

**Terminal:**

| Bateria | Resultado |
| --- | --- |
| `cargo test --workspace` | 20 baterias ok; núcleo do projeto com 23 testes |
| Diferencial do RB1 com 300 sementes | ok |
| Clippy | sem avisos |
| Fronteira do projeto (P2) / B5.13 | 30 / 116 ok |
| Camada (P3) | 42 ok |
| Observação (P4) | 64 ok, em 9 execuções |
| Explorador | 126 ok (10 mil: 81 ms; 100 mil: pausa 79 ms) |
| Volume parado (P8; G1–G8, T1–T7, T7R) | 54 ok |
| RB3 (50 mil) | p99 desde o horário previsto: 3,3 ms com enxurrada × 3,5 ms sem projeto |
| Documentos, recuperação, busca, conveniências, linhas, visor, sintaxe, símbolos | 40, 51, 38, 67, 28, 42, 37, 21 ok |
| Edição | 129 ok e as mesmas 3 falhas de pixels anteriores à P5 |
| Acessibilidade (E7) | 45 ok, 0 falhas. Na primeira tentativa a tela estava bloqueada (as consultas de acessibilidade falham nesse estado); repetida com a sessão desbloqueada, sem repetir as demais baterias |
| Executável final | 0 símbolos de rede |

**Pelo Finder** (`poc/project-p9/run.sh`; o app eleva o limite no lançamento):

| Bateria | Resultado |
| --- | --- |
| Experimento, abertura normal | 20 ok: recebido 256, **elevado para 2.048** |
| Experimento, rígido de 1.024 | 20 ok: **não tentado**; segue com 256 |
| Camada (P3) | 42 ok |
| Observação (P4) | 64 ok |
| Explorador | 126 ok |
| Volume parado | 54 ok |
| `Puga.app` final (`verificar-app.sh`) | ok (passo 3) |

## Observações

- **P4, intermitente:**
  - Durante a validação do passo 1, uma execução falhou em duas verificações de classificação (renomeação e salvamento atômico).
  - Depois disso, **17 execuções seguidas sem falha** com o código dos passos 1 a 4 (8 no passo 1, 9 no passo 4), e 8 de 8 no commit da P9.
  - É a limitação já registrada na P8: uma mudança vista no meio de uma leitura pode ser classificada como remoção mais criação; o modelo termina igual ao disco.
  - O passo 1 não muda comportamento.
- **Imagens que sobraram:** duas execuções de reprodução que caíram (o laço das seções não aceitava zero rodadas, corrigido no passo 2) deixaram 26 imagens temporárias montadas. Elas foram desmontadas e apagadas; as execuções normais limpam tudo.
- **Efeito colateral do passo 3:** a pasta temporária aberta pelo app real entra em "Abrir recente" do Puga ("Limpar menu" a remove).

## O que falta para concluir o Bloco 8

1. **Passos 5 e 6:** validação manual e decisões de ambiente, pelo [roteiro](bloco-8-roteiro-validacao-manual.md).
2. **Passo 7:** registro de estado do bloco, ADR atualizada e regressão final. O Bloco 8 não está concluído antes disso.
