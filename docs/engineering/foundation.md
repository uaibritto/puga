# Base técnica da Fase 1 (Passo 4 compacto)

**Base aprovada pelo fundador:** os ADRs 0001 a 0005 e a sequência de fases da [avaliação de viabilidade](feasibility-review.md) (seção 6). Os demais itens do Passo 4 do `AGENT.md` entram quando forem necessários. Processo: seção 23 de `AGENT_COORDINATION.md`.

## Estrutura e responsabilidades

| Caminho | Responsabilidade |
| --- | --- |
| `core/` (`orka-core`) | Núcleo em Rust: documento sobre a rope `crop` (ADR 0001); abrir e salvar com segurança; chamadas ao sistema só em `core/src/sys.rs` |
| `ffi/` (`orka-ffi`) | Fronteira UniFFI (ADR 0002): só conversão de tipos, sem regra de negócio; conteúdo em bytes, erros tipados |
| `ffi/bindgen/` | Ferramenta de build que gera os bindings Swift; não entra no app |
| `app/` | App AppKit (macOS 15). Só `CoreBridge.swift` conhece os tipos do UniFFI |
| `scripts/build-app.sh` | Monta e assina (ad hoc) o `target/app/Orka.app` |
| `poc/` | Provas de conceito descartáveis; nunca importadas pelo produto |

## Compilar e testar (tudo offline)

- App: `scripts/build-app.sh`
- Núcleo: `cargo test --offline -p orka-core`; os testes longos (disco cheio real, 100 MiB): `cargo test --offline --release -p orka-core -- --ignored`
- Fronteira Swift → Rust → Swift: `ffi/tests/run-boundary-tests.sh`
- Regras: dependências só do `Cargo.lock` versionado; nenhuma dependência nova sem justificativa e auditoria ([auditoria do bloco 1](bloco-1-auditoria.md)).

## Limitações aceitas (bloco 1)

1. Só UTF-8, com ou sem BOM; as demais codificações são recusadas, sem conversão.
2. Hard links deixam de compartilhar o conteúdo depois de salvar (substituição atômica).
3. O identificador e a data de criação do arquivo mudam ao salvar.
4. A data de último acesso pode ser atualizada pelo macOS ao abrir.
5. **Condição de corrida:** uma alteração externa entre a verificação e a troca pode ser sobrescrita; a janela é mínima, mas não é nula.
6. **Durabilidade:** completa só com `F_FULLFSYNC`; com o `fsync` alternativo é reduzida e informada. O `fsync` da pasta depois da troca tem garantia menor; se falhar, o arquivo novo já está no lugar e o original não pode mais ser preservado.
7. O macOS acrescenta por conta própria o atributo `com.apple.provenance` aos arquivos criados; o Orka não regrava atributos que já estejam iguais.
8. **Não testados aqui:** perda real de energia, `F_FULLFSYNC` sem suporte num volume real (testado só por injeção), volumes de rede e exFAT.
