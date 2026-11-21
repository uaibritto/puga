//! Geração determinística de texto e de edições para testes e benchmarks.
//!
//! Sem dependência de `rand`: um xorshift basta e deixa os resultados
//! reproduzíveis entre máquinas.

pub struct DeterministicRandom {
    state: u64,
}

impl DeterministicRandom {
    pub fn new(seed: u64) -> Self {
        Self { state: seed.max(1) }
    }

    pub fn next_u64(&mut self) -> u64 {
        let mut x = self.state;
        x ^= x << 13;
        x ^= x >> 7;
        x ^= x << 17;
        self.state = x;
        x
    }

    /// Número em `[0, upper_bound)`.
    pub fn below(&mut self, upper_bound: usize) -> usize {
        (self.next_u64() % upper_bound.max(1) as u64) as usize
    }
}

/// Linhas parecidas com código-fonte. Uma em cada oito contém texto não ASCII
/// (acentos de 2 bytes, CJK de 3 bytes, emojis de 4 bytes que viram pares
/// substitutos em UTF-16), para exercitar as conversões de offset.
const SAMPLE_LINES: &[&str] = &[
    "fn calculate_document_line_count(document: &Document) -> usize {",
    "    let current_document_revision = document.revision();",
    "    for (line_index, line) in document.lines().enumerate() {",
    "        if line.is_empty() { continue; }",
    "    }",
    "}",
    "",
    "// Comentário com acentuação: edição, revisão, operação, coração.",
    "    let message = \"Olá, mundo! 你好，世界 🚀✨👩‍💻\";",
    "struct DocumentRevision { identifier: u64, parent: Option<u64> }",
    "    return Err(EditError::OutOfBounds { offset, length });",
    "impl TextBuffer for Rope { type Snapshot = Rope; }",
    "    // 日本語のコメント: 編集とスナップショット",
    "    match token.kind { Kind::Identifier => {}, _ => unreachable!() }",
    "    let emoji_family = \"👨‍👩‍👧‍👦\"; let flag = \"🇧🇷\";",
    "    assert_eq!(buffer.byte_length(), expected.len());",
];

/// Texto com pelo menos `minimum_bytes` bytes, sempre terminado em `\n`.
pub fn generate_source_text(minimum_bytes: usize, seed: u64) -> String {
    let mut random = DeterministicRandom::new(seed);
    let mut text = String::with_capacity(minimum_bytes + 128);
    while text.len() < minimum_bytes {
        text.push_str(SAMPLE_LINES[random.below(SAMPLE_LINES.len())]);
        text.push('\n');
    }
    text
}

/// Fragmentos curtos usados nas edições aleatórias, incluindo quebras de linha
/// e caracteres de vários tamanhos.
pub const EDIT_FRAGMENTS: &[&str] = &["a", "x", " ", "\n", "é", "你", "🚀", "let x = 1;", "\n    ", "👩‍💻"];

/// Ajusta um offset para trás até cair em uma fronteira de caractere.
pub fn floor_char_boundary(text: &str, mut offset: usize) -> usize {
    while !text.is_char_boundary(offset) {
        offset -= 1;
    }
    offset
}
