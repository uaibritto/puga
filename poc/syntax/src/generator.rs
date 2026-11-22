//! Geração determinística de documentos de teste e de edições aleatórias.
//!
//! Cada linguagem tem um modelo de código realista (~2–3 KiB), repetido com
//! identificadores numerados até o tamanho pedido. Comentários e strings têm
//! acentos, CJK e emoji, para exercitar fronteiras multibyte.

use crate::language::LanguageId;

/// Gerador xorshift64*: determinístico e sem dependências.
pub struct DeterministicRandom(u64);

impl DeterministicRandom {
    pub fn new(seed: u64) -> Self {
        Self(seed.wrapping_mul(0x9E37_79B9_7F4A_7C15) | 1)
    }

    pub fn next_u64(&mut self) -> u64 {
        let mut x = self.0;
        x ^= x >> 12;
        x ^= x << 25;
        x ^= x >> 27;
        self.0 = x;
        x.wrapping_mul(0x2545_F491_4F6C_DD1D)
    }

    pub fn below(&mut self, bound: usize) -> usize {
        (self.next_u64() % bound.max(1) as u64) as usize
    }

    pub fn chance(&mut self, percent: usize) -> bool {
        self.below(100) < percent
    }
}

const RUST_TEMPLATE: &str = r##"/// Registro de pedidos {n} — ação, configuração, 漢字 e 🦀.
#[derive(Debug, Clone, PartialEq)]
pub struct Pedido{n}<'a> {
    pub id: u64,
    pub cliente: &'a str,
    pub itens: Vec<Item{n}>,
    pub desconto: Option<f64>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Estado{n} {
    Aberto,
    Pago { valor_centavos: u64 },
    Cancelado(&'static str),
}

pub const LIMITE_{n}: usize = 1_024;

impl<'a> Pedido{n}<'a> {
    pub fn total(&self) -> f64 {
        let bruto: f64 = self.itens.iter().map(|item| item.preco * item.quantidade as f64).sum();
        match self.desconto {
            Some(fator) if fator > 0.0 => bruto * (1.0 - fator),
            _ => bruto,
        }
    }

    pub fn descrever(&self, saida: &mut impl std::fmt::Write) -> std::fmt::Result {
        // Comentário com emoji 🎉 e texto em português: “aspas” e ç.
        writeln!(saida, "pedido #{} de {}: {:.2}", self.id, self.cliente, self.total())?;
        for (indice, item) in self.itens.iter().enumerate() {
            write!(saida, "  {indice}: {} × {}\n", item.quantidade, item.nome)?;
        }
        Ok(())
    }
}

fn processar_{n}<T: AsRef<str> + ?Sized>(entrada: &T, limite: usize) -> Result<Vec<String>, String> {
    let texto = entrada.as_ref();
    if texto.len() > limite {
        return Err(format!("entrada grande demais: {} > {limite}", texto.len()));
    }
    let mut linhas = Vec::with_capacity(16);
    'externo: for linha in texto.lines() {
        let linha = linha.trim();
        if linha.starts_with('#') || linha.is_empty() {
            continue 'externo;
        }
        let campos: Vec<&str> = linha.split(',').map(str::trim).collect();
        linhas.push(campos.join(" | "));
    }
    unsafe { std::hint::assert_unchecked(linhas.len() <= limite) };
    Ok(linhas)
}

#[cfg(test)]
mod testes_{n} {
    use super::*;

    #[test]
    fn total_com_desconto() {
        let pedido = Pedido{n} { id: {n}, cliente: "Ana", itens: vec![], desconto: Some(0.1) };
        assert_eq!(pedido.total(), 0.0, "sem itens: {:?}", pedido);
        let estado = Estado{n}::Pago { valor_centavos: 0x1F };
        assert!(matches!(estado, Estado{n}::Pago { .. }));
    }
}

"##;

const TYPESCRIPT_TEMPLATE: &str = r##"/** Serviço de pedidos {n} — ação, configuração, 漢字 e 🚀. */
export interface Pedido{n} {
  readonly id: number;
  cliente: string;
  itens: Array<Item{n}>;
  desconto?: number | null;
}

export type Estado{n} = "aberto" | { pago: number } | { cancelado: string };

export enum Prioridade{n} { Baixa = 1, Media, Alta = 10 }

const LIMITE_{n}: number = 1_024;

export class Repositorio{n}<T extends { id: number }> implements Iterable<T> {
  private readonly itens = new Map<number, T>();
  static criados = 0;

  constructor(private readonly nome: string, protected limite = LIMITE_{n}) {
    Repositorio{n}.criados += 1;
  }

  salvar(item: T): void {
    if (this.itens.size >= this.limite) {
      throw new Error(`repositório ${this.nome} cheio: ${this.itens.size}`);
    }
    this.itens.set(item.id, item);
  }

  async buscar(id: number, sinal?: AbortSignal): Promise<T | undefined> {
    await new Promise((resolver) => setTimeout(resolver, 0));
    if (sinal?.aborted) return undefined;
    return this.itens.get(id) ?? undefined;
  }

  *[Symbol.iterator](): Iterator<T> {
    for (const [, valor] of this.itens) yield valor;
  }
}

export function total{n}(pedido: Pedido{n}): number {
  // Comentário com emoji 🎉 e texto em português: “aspas” e ç.
  const bruto = pedido.itens.reduce((soma, item) => soma + item.preco * item.quantidade, 0);
  const fator = pedido.desconto ?? 0;
  return fator > 0 ? bruto * (1 - fator) : bruto;
}

export const processar{n} = (entrada: string, limite = 64): string[] => {
  const linhas: string[] = [];
  for (const linha of entrada.split(/\r?\n/)) {
    const limpa = linha.trim();
    if (limpa.startsWith("#") || limpa.length === 0) continue;
    linhas.push(limpa.split(",").map((campo) => campo.trim()).join(" | "));
  }
  return linhas.slice(0, limite) as const satisfies readonly string[];
};

"##;

const SWIFT_TEMPLATE: &str = r##"/// Serviço de pedidos {n} — ação, configuração, 漢字 e 🍎.
public struct Pedido{n}: Equatable, Sendable {
    public let id: Int
    public var cliente: String
    public var itens: [Item{n}]
    public var desconto: Double?

    public var total: Double {
        let bruto = itens.reduce(0.0) { $0 + $1.preco * Double($1.quantidade) }
        guard let fator = desconto, fator > 0 else { return bruto }
        return bruto * (1 - fator)
    }
}

public enum Estado{n}: Hashable {
    case aberto
    case pago(valorCentavos: Int)
    case cancelado(motivo: String)
}

let limite{n} = 1_024

@MainActor
final class Repositorio{n}<T: Identifiable> where T.ID == Int {
    private var itens: [Int: T] = [:]
    static var criados = 0

    init(nome: String, limite: Int = limite{n}) {
        Self.criados += 1
    }

    func salvar(_ item: T) throws {
        if itens.count >= limite{n} {
            throw ErroRepositorio.cheio(quantidade: itens.count)
        }
        itens[item.id] = item
    }

    func buscar(id: Int) async -> T? {
        // Comentário com emoji 🎉 e texto em português: “aspas” e ç.
        try? await Task.sleep(nanoseconds: 1_000)
        return itens[id]
    }
}

func processar{n}(_ entrada: String, limite: Int = 64) -> [String] {
    var linhas: [String] = []
    for linha in entrada.split(separator: "\n") {
        let limpa = linha.trimmingCharacters(in: .whitespaces)
        if limpa.hasPrefix("#") || limpa.isEmpty { continue }
        linhas.append(limpa.split(separator: ",").map { String($0) }.joined(separator: " | "))
    }
    switch linhas.count {
    case 0: return ["vazio: \(entrada.count)"]
    case let n where n > limite: return Array(linhas.prefix(limite))
    default: return linhas
    }
}

"##;

const MARKDOWN_TEMPLATE: &str = r##"# Capítulo {n}: pedidos — ação, 漢字 e 📘

Este parágrafo tem **negrito**, *ênfase*, `código inline` e um [link](https://example.com/{n}).
A segunda linha continua o mesmo parágrafo, com emoji 🎉 e “aspas”.

## Exemplo em Rust

```rust
pub fn total_{n}(itens: &[(f64, u32)]) -> f64 {
    // soma ponderada
    itens.iter().map(|(preco, quantidade)| preco * *quantidade as f64).sum()
}

#[derive(Debug)]
struct Pedido{n} { id: u64, cliente: String }
```

- item um com `marcação`
- item dois
  - subitem com **destaque**

> Citação com _ênfase_ e uma referência[^nota{n}].

1. Primeiro passo
2. Segundo passo

```swift
let limite{n} = 1_024
func dobro(_ x: Int) -> Int { x * 2 }
```

| Coluna | Valor |
| ------ | ----- |
| a      | {n}   |

[^nota{n}]: Nota de rodapé.

"##;

pub fn template(language: LanguageId) -> &'static str {
    match language {
        LanguageId::Rust => RUST_TEMPLATE,
        LanguageId::TypeScript => TYPESCRIPT_TEMPLATE,
        LanguageId::Swift => SWIFT_TEMPLATE,
        LanguageId::Markdown | LanguageId::MarkdownInline => MARKDOWN_TEMPLATE,
    }
}

/// Documento com pelo menos `target_bytes` bytes, feito de blocos completos.
pub fn generate_document(language: LanguageId, target_bytes: usize) -> String {
    let template = template(language);
    let mut text = String::with_capacity(target_bytes + template.len() * 2);
    let mut n = 0usize;
    while text.len() < target_bytes {
        text.push_str(&template.replace("{n}", &n.to_string()));
        n += 1;
    }
    text
}

/// Arquivo TypeScript pequeno com uma linha de `chars` caracteres no meio (o
/// caso de código minificado). Devolve o texto e o intervalo de bytes da linha.
pub fn generate_long_line_document(chars: usize) -> (String, std::ops::Range<usize>) {
    let mut text = String::from("// Arquivo com uma linha muito longa (minificado)\nimport { a } from \"./a\";\n");
    let line_start = text.len();
    text.push_str("export const tabela = [");
    let mut index = 0usize;
    while text.len() - line_start < chars {
        match index % 4 {
            0 => text.push_str(&format!("{index}, ")),
            1 => text.push_str(&format!("\"item{index}\", ")),
            2 => text.push_str(&format!("{{ k: {index}, v: a(\"ç\") }}, ")),
            _ => text.push_str(&format!("f{index}(x => x + {index}), ")),
        }
        index += 1;
    }
    text.push_str("0];");
    let line_end = text.len();
    text.push_str("\nexport default tabela;\n");
    (text, line_start..line_end)
}

/// Fragmentos de edição por linguagem: digitação comum e trechos que mudam a
/// estrutura (abrir bloco, string ou comentário sem fechar).
pub fn edit_fragments(language: LanguageId) -> &'static [&'static str] {
    match language {
        LanguageId::Rust => &[
            "a", "x", "_", " ", "\n", "(", ")", "{", "}", ";", "\"", "'", "//", "/*", "*/",
            "fn f() {}", "let x = 1;", "é", "漢", "🦀", "::", "<T>", "#[test]", "match x {", "=>",
        ],
        LanguageId::TypeScript => &[
            "a", "x", "_", " ", "\n", "(", ")", "{", "}", ";", "\"", "'", "`", "//", "/*",
            "*/", "const a = 1;", "=> ", "<T>", "é", "漢", "🚀", "${", "async ", "interface I {",
        ],
        LanguageId::Swift => &[
            "a", "x", "_", " ", "\n", "(", ")", "{", "}", "\"", "//", "/*", "*/", "let a = 1",
            "func f() {}", "\\(", "é", "漢", "🍎", "guard ", "case ", "@MainActor ", "->",
        ],
        LanguageId::Markdown | LanguageId::MarkdownInline => &[
            "a", " ", "\n", "\n\n", "#", "## ", "*", "**", "_", "`", "```", "```rust\n",
            "\n```\n", "- ", "> ", "[", "](", ")", "fn f() {}", "é", "漢", "📘", "| a |",
        ],
    }
}

/// Uma edição aleatória: (intervalo a substituir, texto novo). Posições sempre em
/// fronteira de caractere.
pub fn random_edit(
    random: &mut DeterministicRandom,
    text: &str,
    language: LanguageId,
) -> (std::ops::Range<usize>, String) {
    let fragments = edit_fragments(language);
    let floor = |mut byte: usize| {
        byte = byte.min(text.len());
        while !text.is_char_boundary(byte) {
            byte -= 1;
        }
        byte
    };
    let start = floor(random.below(text.len() + 1));
    match random.below(10) {
        // 60%: inserção
        0..=5 => (start..start, fragments[random.below(fragments.len())].to_owned()),
        // 30%: remoção curta
        6..=8 => {
            let end = floor(start + 1 + random.below(12)).max(start);
            (start..end, String::new())
        }
        // 10%: substituição
        _ => {
            let end = floor(start + random.below(40)).max(start);
            (start..end, fragments[random.below(fragments.len())].to_owned())
        }
    }
}
