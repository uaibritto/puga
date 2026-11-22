# Bloco 1 — Auditoria de dependências e revisão da fronteira

- **Data:** 2026-11-22. **Branch:** `bloco-1-esqueleto`. **Critério:** B5.15.
- **Método:** `cargo metadata --offline` e `cargo tree --offline` sobre o `Cargo.lock` versionado, sem acesso à rede. Licença conforme declarada pelo pacote; origem e checksum conforme o `Cargo.lock` (o Cargo confere o checksum ao extrair cada pacote).

## Resumo

| Item | Resultado |
| --- | --- |
| Pacotes de terceiros | 82, todos de crates.io, todos com checksum no `Cargo.lock` |
| Sem licença ou sem origem verificável | **Nenhum** |
| Licenças | Todas permissivas (MIT, Apache-2.0, Unlicense, Unicode-3.0, ou opção entre elas), exceto **MPL-2.0 nos 8 pacotes do UniFFI**, exceção aprovada (D19, ADR 0002), usados sem modificação |
| Licença com opção copyleft | `r-efi` (MIT OR Apache-2.0 OR LGPL-2.1-or-later): usado sob MIT/Apache; e só existe para UEFI, não é compilado no macOS |
| O que entra no binário do app | Grafo da biblioteca (21 pacotes de terceiros); com `-dead_strip`, o binário não contém símbolos de `tempfile`, `getrandom`, `rustix`, `fastrand`, `anyhow` nem `indexmap`, nem nenhum símbolo de rede (`socket`, `connect`) |
| Só ferramentas de build | Macros e scripts de build (21) e o gerador de bindings (34): não entram no app |

## Revisão da fronteira (Engenheiro de Segurança)

1. **Sem `unsafe` em `orka-ffi`**; o único `unsafe` está em `core/src/sys.rs` (declarações diretas de `fcntl`, `fsync`, `copyfile`, `listxattr`, `getxattr`, `setxattr`), com `CString` válidos, descritores vivos e buffers do tamanho informado pelo sistema. Revisado.
2. **Entradas:** só o caminho escolhido pelo usuário (`String`); o núcleo o resolve (`canonicalize`), confere o tipo antes de abrir e nunca executa nada. Nenhum shell.
3. **Saídas:** resumo, bytes do conteúdo e erros tipados. Mensagens de erro contêm caminhos e textos do sistema e ficam só na interface local; nada é enviado para fora.
4. **Pânicos:** `Mutex` envenenado tratado sem pânico; em release, `panic = "abort"` impede pânico atravessando a fronteira. Um aborto não corrompe arquivos: o salvamento é atômico.
5. **Feature de testes:** `fault-injection` ausente da build do app (0 símbolos), conferido.
6. **Isolamento dos tipos gerados:** só `app/Sources/CoreBridge.swift` usa tipos do UniFFI (ADR 0002); bindings gerados no build, fora do Git, nunca editados.
7. **Observação para blocos seguintes:** `contents()` copia o arquivo inteiro pela fronteira; o app ainda não a usa. Para exibir texto (bloco 3) a leitura deve ser por viewport (ADR 0002/0003), não pelo arquivo inteiro.

**Resultado:** sem achados bloqueantes nem importantes para o bloco 1.

## Pacotes de terceiros


### No grafo da biblioteca do app (21)

| Pacote | Versão | Licença | Origem | Checksum (início) |
| --- | --- | --- | --- | --- |
| `anyhow` | 1.0.104 | MIT OR Apache-2.0 | crates.io | `330a5ed07fa5` |
| `bitflags` | 2.13.2 | MIT OR Apache-2.0 | crates.io | `3ded4057c258` |
| `bytes` | 1.12.2 | MIT | crates.io | `776dfebd015e` |
| `cfg-if` | 1.0.5 | MIT OR Apache-2.0 | crates.io | `4e7648175b45` |
| `crop` | 0.4.3 | MIT | crates.io | `2fa28d21af90` |
| `equivalent` | 1.0.3 | Apache-2.0 OR MIT | crates.io | `00d174d5400e` |
| `errno` | 0.3.15 | MIT OR Apache-2.0 | crates.io | `e35d6e78f4ce` |
| `fastrand` | 2.5.0 | Apache-2.0 OR MIT | crates.io | `da7c62ceae20` |
| `getrandom` | 0.4.3 | MIT OR Apache-2.0 | crates.io | `300e883d756b` |
| `hashbrown` | 0.17.1 | MIT OR Apache-2.0 | crates.io | `ed5909b6e89a` |
| `heck` | 0.5.0 | MIT OR Apache-2.0 | crates.io | `2304e00983f8` |
| `indexmap` | 2.14.2 | Apache-2.0 OR MIT | crates.io | `cc4e190f5d26` |
| `libc` | 0.2.191 | MIT OR Apache-2.0 | crates.io | `65cd87c9a6d6` |
| `once_cell` | 1.21.4 | MIT OR Apache-2.0 | crates.io | `9f7c3e4beb33` |
| `rustix` | 1.1.6 | Apache-2.0 WITH LLVM-exception OR Apache-2.0 OR MIT | crates.io | `e5e76742e529` |
| `static_assertions` | 1.1.0 | MIT OR Apache-2.0 | crates.io | `a2eb9349b644` |
| `str_indices` | 0.4.4 | MIT OR Apache-2.0 | crates.io | `d08889ec5408` |
| `tempfile` | 3.27.0 | MIT OR Apache-2.0 | crates.io | `32497e9a4c7b` |
| `uniffi` | 0.32.2 | MPL-2.0 | crates.io | `76407f5f396a` |
| `uniffi_core` | 0.32.2 | MPL-2.0 | crates.io | `f7530ae8efea` |
| `uniffi_pipeline` | 0.32.2 | MPL-2.0 | crates.io | `d00f5c044b4a` |

### Só compilação (macro ou script de build) (21)

| Pacote | Versão | Licença | Origem | Checksum (início) |
| --- | --- | --- | --- | --- |
| `autocfg` | 1.5.1 | Apache-2.0 OR MIT | crates.io | `f2032f911046` |
| `camino` | 1.2.6 | MIT OR Apache-2.0 | crates.io | `bbbad30e4b4c` |
| `fs-err` | 3.3.2 | MIT OR Apache-2.0 | crates.io | `b5c95b673b8f` |
| `proc-macro2` | 1.0.107 | MIT OR Apache-2.0 | crates.io | `985e7ec9bb74` |
| `quote` | 1.0.47 | MIT OR Apache-2.0 | crates.io | `1fbf4db142a4` |
| `serde` | 1.0.229 | MIT OR Apache-2.0 | crates.io | `4148590afeba` |
| `serde_core` | 1.0.229 | MIT OR Apache-2.0 | crates.io | `67dca2c9c51e` |
| `serde_derive` | 1.0.229 | MIT OR Apache-2.0 | crates.io | `e7a5d71263a5` |
| `serde_spanned` | 1.1.3 | MIT OR Apache-2.0 | crates.io | `9c187e0a3694` |
| `siphasher` | 1.0.4 | MIT OR Apache-2.0 | crates.io | `33f4fe9184a6` |
| `syn` | 2.0.119 | MIT OR Apache-2.0 | crates.io | `872831b642d1` |
| `syn` | 3.0.10 | MIT OR Apache-2.0 | crates.io | `4ae9ccbea3a7` |
| `toml` | 1.2.2+spec-1.1.0 | MIT OR Apache-2.0 | crates.io | `5426cb1b9646` |
| `toml_datetime` | 1.1.3+spec-1.1.0 | MIT OR Apache-2.0 | crates.io | `173f25c883cd` |
| `toml_parser` | 1.1.6+spec-1.1.0 | MIT OR Apache-2.0 | crates.io | `e6769c452d71` |
| `toml_writer` | 1.2.0+spec-1.1.0 | MIT OR Apache-2.0 | crates.io | `009dbb7700f1` |
| `unicode-ident` | 1.0.27 | (MIT OR Apache-2.0) AND Unicode-3.0 | crates.io | `a2c754d6c337` |
| `uniffi_internal_macros` | 0.32.2 | MPL-2.0 | crates.io | `0f4bad017164` |
| `uniffi_macros` | 0.32.2 | MPL-2.0 | crates.io | `5b855a58da15` |
| `uniffi_meta` | 0.32.2 | MPL-2.0 | crates.io | `af0c88664a9c` |
| `winnow` | 1.0.5 | MIT | crates.io | `8c3b93199df0` |

### Só gerador de bindings (ferramenta) (34)

| Pacote | Versão | Licença | Origem | Checksum (início) |
| --- | --- | --- | --- | --- |
| `anstyle` | 1.0.14 | MIT OR Apache-2.0 | crates.io | `940b3a0ca603` |
| `askama` | 0.16.1 | MIT OR Apache-2.0 | crates.io | `6024d73179f4` |
| `askama_derive` | 0.16.1 | MIT OR Apache-2.0 | crates.io | `071ee5ebf213` |
| `askama_macros` | 0.16.1 | MIT OR Apache-2.0 | crates.io | `643e1c7cbb6a` |
| `askama_parser` | 0.16.1 | MIT OR Apache-2.0 | crates.io | `2c5ae7577227` |
| `basic-toml` | 0.1.10 | MIT OR Apache-2.0 | crates.io | `ba62675e8242` |
| `cargo-platform` | 0.3.3 | MIT OR Apache-2.0 | crates.io | `dd0061da7399` |
| `cargo_metadata` | 0.23.1 | MIT | crates.io | `ef987d17b0a1` |
| `clap` | 4.6.9 | MIT OR Apache-2.0 | crates.io | `844c5c0b65be` |
| `clap_builder` | 4.6.7 | MIT OR Apache-2.0 | crates.io | `ec0797fb7aeb` |
| `clap_derive` | 4.6.9 | MIT OR Apache-2.0 | crates.io | `b4c174f11f94` |
| `clap_lex` | 1.1.2 | MIT OR Apache-2.0 | crates.io | `e0921b3876b3` |
| `glob` | 0.3.4 | MIT OR Apache-2.0 | crates.io | `e4eba85ea1d0` |
| `goblin` | 0.8.2 | MIT | crates.io | `1b363a30c165` |
| `itoa` | 1.0.19 | MIT OR Apache-2.0 | crates.io | `3bd1574e617a` |
| `log` | 0.4.35 | MIT OR Apache-2.0 | crates.io | `5d15f86d12da` |
| `memchr` | 2.8.3 | Unlicense OR MIT | crates.io | `cf8baf1c55e6` |
| `minimal-lexical` | 0.2.1 | MIT/Apache-2.0 | crates.io | `68354c5c6bd3` |
| `nom` | 7.1.3 | MIT | crates.io | `d273983c5a65` |
| `plain` | 0.2.3 | MIT/Apache-2.0 | crates.io | `b4596b6d070b` |
| `rustc-hash` | 2.1.3 | Apache-2.0 OR MIT | crates.io | `6b1e7f9a4285` |
| `scroll` | 0.12.0 | MIT | crates.io | `6ab8598aa408` |
| `scroll_derive` | 0.12.1 | MIT | crates.io | `1783eabc4146` |
| `semver` | 1.0.28 | MIT OR Apache-2.0 | crates.io | `8a7852d02fc8` |
| `serde_json` | 1.0.154 | MIT OR Apache-2.0 | crates.io | `e7e9cc8b1b85` |
| `smawk` | 0.3.3 | MIT | crates.io | `e8e2fb0f499a` |
| `strsim` | 0.11.1 | MIT | crates.io | `7da8b5736845` |
| `textwrap` | 0.16.4 | MIT | crates.io | `6ecfad6c3abc` |
| `thiserror` | 2.0.21 | MIT OR Apache-2.0 | crates.io | `09e52cb86a36` |
| `thiserror-impl` | 2.0.21 | MIT OR Apache-2.0 | crates.io | `fe5197923287` |
| `uniffi_bindgen` | 0.32.2 | MPL-2.0 | crates.io | `3df3ced8f0ed` |
| `uniffi_udl` | 0.32.2 | MPL-2.0 | crates.io | `55dfd9c778d6` |
| `weedle2` | 5.0.0 | MIT | crates.io | `998d2c24ec09` |
| `zmij` | 1.0.23 | MIT | crates.io | `29666d0abbfa` |

### Outra plataforma (não compilado no macos) (6)

| Pacote | Versão | Licença | Origem | Checksum (início) |
| --- | --- | --- | --- | --- |
| `linux-raw-sys` | 0.12.1 | Apache-2.0 WITH LLVM-exception OR Apache-2.0 OR MIT | crates.io | `32a66949e030` |
| `percent-encoding` | 2.3.2 | MIT OR Apache-2.0 | crates.io | `9b4f627cb1b2` |
| `r-efi` | 6.0.0 | MIT OR Apache-2.0 OR LGPL-2.1-or-later | crates.io | `f8dcc9c7d52a` |
| `unicode-width` | 0.2.3 | MIT OR Apache-2.0 | crates.io | `ca7184718769` |
| `windows-link` | 0.2.1 | MIT OR Apache-2.0 | crates.io | `f0805222e57f` |
| `windows-sys` | 0.61.2 | MIT OR Apache-2.0 | crates.io | `ae137229bcbd` |
