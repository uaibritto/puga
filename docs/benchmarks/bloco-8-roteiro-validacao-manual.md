# Bloco 8: roteiro de validação manual (passos 5 e 6)

- **Para:** o fundador.
- **Base:** [ADR 0006](../decisions/0006-project-explorer.md), seção 9 (critérios de aceitação) e seção 10 (pontos de parada).
- **App:** o `Puga.app` final, montado por `scripts/build-app.sh` (em `target/app/Puga.app`) e **aberto pelo Finder**. No lançamento, ele eleva o limite flexível de descritores para 2.048, o que dá para conferir no Console.app pelo subsistema `dev.orka.Orka`, categoria `descritores`.
- **Como registrar:** em cada item, marque **Aprovado** ou **Com observação** e escreva o que viu. Uma observação não bloqueia os outros itens.

## Passo 5: validação manual

### M1. VoiceOver numa pasta de 100 mil itens (RB2, critério 9)

**Preparação:** no Terminal, crie a pasta:

```bash
mkdir -p ~/orka-v100k/grande && cd ~/orka-v100k/grande && for i in $(seq 1 100000); do : > "item-$i.rs"; done
```

**Passos:**
1. Abra `~/orka-v100k` no Puga, pelo painel Abrir (⌘O, escolhendo a pasta).
2. Ligue o VoiceOver (⌘F5).
3. Leve o foco à barra lateral e expanda "grande" (→).
4. Percorra algumas linhas com as setas; vá ao fim com Fn+⌥+→, ou VO+End.
5. Recolha (←) e expanda de novo.

**Esperado:**
- cada linha é lida com nome, tipo e estado (por exemplo, "item-1.rs, arquivo");
- a pasta é lida como "grande, pasta";
- durante a expansão de 100 mil itens, **nenhuma pausa perceptível na interface**; a medida automática foi de até ~96 ms;
- o VoiceOver não trava.

**Registro:** [x] Aprovado ☐ Com observação: ________

### M2. Isolamento de abas entre projetos (D1, critério 8)

**Passos:**
1. Abra duas pastas diferentes como projetos (A e B).
2. Em cada uma, abra dois arquivos pela barra lateral (cada um vira uma aba do projeto).
3. Abra também um arquivo solto, fora de projeto (⌘O num arquivo).
4. Use **Janela → Combinar todas as janelas**.

**Esperado:**
- antes do "Combinar", as abas de A ficam juntas, as de B juntas, e o arquivo solto fica fora delas;
- **anote o que o "Combinar todas as janelas" faz**: se junta projetos diferentes numa janela só, isso vira observação (o critério 8 diz que as abas não se misturam **sozinhas**; o "Combinar" é um pedido explícito).

**Registro:** **Não validado** (registro definitivo do fundador, 2026-11-28; não é reprovação nem defeito confirmado). Nota do fundador: "Não sei se foi eu que não consegui replicar o teste, ou realmente não funcionou."

### M3. Abrir pasta pelo Dock, arrastando para a janela e pelo Abrir recente (critério 1)

**Passos:**
1. Fixe o Puga no Dock e arraste uma pasta para o ícone.
2. Arraste outra pasta para uma janela do Puga.
3. Use **Arquivo → Abrir recente** e escolha uma pasta aberta antes.

**Esperado:** cada pasta abre como projeto, na própria janela, com a barra lateral; abrir a mesma pasta de novo traz a janela dela para a frente.

**Registro:** [x] Aprovado ☐ Com observação: ________

### M4. Pastas protegidas pelo macOS (D7; ponto de parada da P3)

**Preparação, opcional:** para ver os diálogos como na primeira vez, zere as permissões do Puga:

```bash
tccutil reset All dev.orka.Orka
```

**Passos:**
1. Abra a pasta de usuário (`~`) como projeto (pasta ampla).
2. Expanda **Desktop**, **Documentos**, **Downloads** e **Biblioteca**.
3. Se o sistema pedir acesso, recuse em uma das pastas e permita em outra.

**Esperado:**
- o pedido aparece em nome do Puga, e a escolha é sua;
- a pasta recusada mostra **"Sem permissão"** (neutro), nunca pasta vazia, e o Puga não pergunta de novo em laço;
- nenhum texto sugere conceder Acesso Total ao Disco;
- **anote** em quais pastas o sistema pediu acesso e em quais devolveu erro direto.

**Registro:** [x] Aprovado ☐ Com observação: ________

### M5. Uso geral do explorador (sua validação, §10)

Num projeto real seu (por exemplo, este repositório):
1. Expanda pastas, abra arquivos pela barra lateral (clique, Return), use ⇧⌘J ("Revelar na barra lateral") e "Mostrar no Finder".
2. Mostre e oculte os itens ocultados pelo Puga (⇧⌘.).
3. Renomeie, crie e apague arquivos pelo Finder com as pastas expandidas.
4. Feche o projeto pelo **Arquivo → Fechar projeto**, com um documento alterado.

**Esperado:**
- ordem igual à do Finder, com as pastas primeiro;
- mudanças externas aparecem em cerca de 1 s;
- seleção e rolagem preservadas;
- "Fechar projeto" pergunta pelo documento não salvo;
- nada de estado estranho na barra lateral.

**Registro:** [x] Aprovado ☐ Com observação: ________

### M6. Desempenho percebido (critérios 3 e 4)

Na pasta do M1 e numa pasta de cerca de 10 mil itens:

**Esperado:**
- 10 mil itens: as primeiras linhas aparecem sem atraso perceptível (medido: 74–98 ms);
- 100 mil itens: a interface não congela (medido: pausa de até ~96 ms).

Se perceber travamento, anote. A T7 já prevê, como plano B, dividir a aplicação.

**Registro:** **Não validado** (registro definitivo do fundador, 2026-11-28; não é reprovação nem defeito confirmado). Nota do fundador: "Não consegui replicar o teste para dar um parecer verdadeiro"

## Passo 6: decisão sobre o que o ambiente não permitiu medir

Para cada item, escolha uma opção. A decisão vai para a ADR 0006 no passo 7.

| #   | Limitação                                                     | Opção A: medir                                                                                                                                                            | Opção B: aceitar o risco                                              |
| --- | ------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------- |
| A1  | **macOS 15** (mínimo do app; tudo foi medido no macOS 26.7.3) | Você providencia uma máquina virtual (Virtualization.framework) ou outra máquina com macOS 15; eu rodo as baterias e a verificação pelo Finder nela                       | Registrar "não validado no macOS 15" como risco aceito para a parte 1 |
| A2  | **Volumes de rede** (RB4 em rede; NFS/SMB)                    | Você liga o Compartilhamento de Arquivos (SMB) nos Ajustes; eu monto o compartilhamento local e meço a coexistência de NFC e NFD e o comportamento de volume sem resposta | Manter a decisão vigente: **SMB sem garantia**; RB4 em rede pendente  |
| A3  | **Uma máquina só** (margens de desempenho)                    | As medições de M6 na sua máquina servem como segunda medição                                                                                                              | Aceitar as margens medidas aqui                                       |

**Registro (fundador, 2026-11-28):** A1: **B**, risco aceito (não validado no macOS 15) · A2: **B**, SMB sem garantia e RB4 em rede pendente · A3: **B**, valem as medições desta máquina.

## Depois do roteiro

**Situação (2026-11-28):** registros feitos e levados à [ADR 0006, seção 13](../decisions/0006-project-explorer.md).

Com os itens registrados, o passo 7 faz o fechamento:
- registro de estado do bloco;
- ADR 0006 atualizada com as decisões do passo 6 e o status "parte 1 concluída";
- regressão final.

O merge continua dependendo de autorização separada.
