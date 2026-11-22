//! Validação final da PoC-4 (plano v2 aprovado): T1, T2, T4, T5 e T6.
//!
//! Harness de medição, separado do harness do benchmark final (que fica
//! intacto para comparação). Não altera o mecanismo: usa a API pública da PoC
//! (`Document`, `SyntaxClient`, `SyntaxState`, `StyleView`, `shift_spans`). O
//! código de medição que não existe no mecanismo, como as duas alternativas de
//! montagem de quadro em UTF-16 do T5, é um **protótipo de medição**.
//!
//! Cada execução grava **séries brutas** (CSV, uma linha por amostra) em
//! `ORKA_VALIDATION_OUT`. Os percentis são calculados depois, a partir dos CSVs,
//! por `poc/syntax/validation/summarize.py` (posto mais próximo).
//!
//! Uso (normalmente via `poc/syntax/run-validation.sh`):
//!   ORKA_VALIDATION_MODE=t1|t2|t4|t5|t5utf16|t6  ORKA_RUN=1  cargo bench --bench validation_benchmarks
//!   T4: também ORKA_T4_SCENARIO=A..E e ORKA_T4_DOC=rust1|rust4|rust10|md1

use std::ffi::c_void;
use std::ops::Range;
use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicIsize, AtomicU64, Ordering};
use std::time::{Duration, Instant};

use crop::Rope;
use poc_syntax::generator::generate_document;
use poc_syntax::language::{LanguageId, Style, config};
use poc_syntax::styles::{StyleSpan, clip_spans, shift_spans};
use poc_syntax::syntax::SyntaxState;
use poc_syntax::text::{Document, Snapshot};
use poc_syntax::worker::{QosClass, SyntaxClient, set_current_thread_qos};
use tree_sitter::{InputEdit, Parser};

// ---------------------------------------------------------------------------
// Memória: contador do Tree-sitter, rusage do kernel e estatísticas do malloc.

unsafe extern "C" {
    fn malloc(size: usize) -> *mut c_void;
    fn calloc(count: usize, size: usize) -> *mut c_void;
    fn realloc(pointer: *mut c_void, size: usize) -> *mut c_void;
    fn free(pointer: *mut c_void);
    fn malloc_size(pointer: *const c_void) -> usize;
    fn proc_pid_rusage(pid: i32, flavor: i32, buffer: *mut c_void) -> i32;
    fn malloc_zone_statistics(zone: *mut c_void, stats: *mut MallocStatistics);
    fn malloc_zone_pressure_relief(zone: *mut c_void, goal: usize) -> usize;
}

#[repr(C)]
#[derive(Default, Clone, Copy)]
struct MallocStatistics {
    blocks_in_use: u32,
    size_in_use: usize,
    max_size_in_use: usize,
    size_allocated: usize,
}

static TS_LIVE_BYTES: AtomicIsize = AtomicIsize::new(0);

unsafe extern "C" fn counting_malloc(size: usize) -> *mut c_void {
    // SAFETY: repassa ao malloc do sistema; `malloc_size` aceita ponteiros dele.
    unsafe {
        let pointer = malloc(size);
        TS_LIVE_BYTES.fetch_add(malloc_size(pointer) as isize, Ordering::Relaxed);
        pointer
    }
}
unsafe extern "C" fn counting_calloc(count: usize, size: usize) -> *mut c_void {
    // SAFETY: idem.
    unsafe {
        let pointer = calloc(count, size);
        TS_LIVE_BYTES.fetch_add(malloc_size(pointer) as isize, Ordering::Relaxed);
        pointer
    }
}
unsafe extern "C" fn counting_realloc(pointer: *mut c_void, size: usize) -> *mut c_void {
    // SAFETY: idem; `malloc_size(NULL)` não é chamado.
    unsafe {
        let old = if pointer.is_null() { 0 } else { malloc_size(pointer) };
        let new_pointer = realloc(pointer, size);
        TS_LIVE_BYTES.fetch_add(malloc_size(new_pointer) as isize - old as isize, Ordering::Relaxed);
        new_pointer
    }
}
unsafe extern "C" fn counting_free(pointer: *mut c_void) {
    // SAFETY: idem.
    unsafe {
        if !pointer.is_null() {
            TS_LIVE_BYTES.fetch_sub(malloc_size(pointer) as isize, Ordering::Relaxed);
        }
        free(pointer);
    }
}

/// Campos usados de `rusage_info_v4` (todos `u64` depois do UUID de 16 bytes).
struct Rusage {
    phys_footprint: u64,
    lifetime_max_phys_footprint: u64,
    interval_max_phys_footprint: u64,
}

fn rusage() -> Rusage {
    let mut buffer = [0u64; 48];
    // SAFETY: RUSAGE_INFO_V4 = 4; o buffer (384 bytes) é maior que a struct (296).
    let status = unsafe { proc_pid_rusage(std::process::id() as i32, 4, buffer.as_mut_ptr().cast()) };
    assert_eq!(status, 0, "proc_pid_rusage falhou");
    // buffer[0..2] = UUID; depois, u64 na ordem de <sys/resource.h>.
    let field = |index: usize| buffer[2 + index];
    Rusage {
        phys_footprint: field(7),
        lifetime_max_phys_footprint: field(28),
        interval_max_phys_footprint: field(33),
    }
}

fn malloc_stats() -> MallocStatistics {
    let mut stats = MallocStatistics::default();
    // SAFETY: zona nula = todas as zonas; a struct segue `malloc_statistics_t`.
    unsafe { malloc_zone_statistics(std::ptr::null_mut(), &mut stats) };
    stats
}

// ---------------------------------------------------------------------------
// Saída CSV e utilidades.

struct Csv {
    path: PathBuf,
    text: String,
}

impl Csv {
    fn new(name: &str, header: &str) -> Self {
        let out = PathBuf::from(std::env::var("ORKA_VALIDATION_OUT").expect("ORKA_VALIDATION_OUT"));
        std::fs::create_dir_all(&out).unwrap();
        let path = out.join(name);
        let text = if path.exists() { String::new() } else { format!("{header}\n") };
        Self { path, text }
    }
    fn row(&mut self, line: String) {
        self.text.push_str(&line);
        self.text.push('\n');
    }
}

impl Drop for Csv {
    fn drop(&mut self) {
        use std::io::Write;
        let mut file =
            std::fs::OpenOptions::new().create(true).append(true).open(&self.path).unwrap();
        file.write_all(self.text.as_bytes()).unwrap();
    }
}

fn run_number() -> u32 {
    std::env::var("ORKA_RUN").ok().and_then(|v| v.parse().ok()).unwrap_or(1)
}

fn us(duration: Duration) -> String {
    format!("{:.1}", duration.as_secs_f64() * 1e6)
}

/// Ensaio rápido do próprio harness (desenvolvimento): só Rust, menos amostras.
/// Nunca usado nas medições finais.
fn smoke() -> bool {
    std::env::var_os("ORKA_VALIDATION_SMOKE").is_some()
}

fn languages() -> Vec<LanguageId> {
    if smoke() { vec![LanguageId::Rust, LanguageId::Markdown] } else { LanguageId::ALL_HOSTS.to_vec() }
}

fn styled_bytes(spans: &[StyleSpan]) -> usize {
    spans.iter().map(|span| span.end - span.start).sum()
}

fn style_at(spans: &[StyleSpan], byte: usize) -> Option<Style> {
    let index = spans.partition_point(|span| span.end <= byte);
    spans.get(index).filter(|span| span.start <= byte).map(|span| span.style)
}

/// Linhas `(início, fim sem \n)` de um texto.
fn line_bounds(text: &str) -> Vec<(usize, usize)> {
    let mut bounds = Vec::new();
    let mut start = 0;
    for (index, byte) in text.bytes().enumerate() {
        if byte == b'\n' {
            bounds.push((start, index));
            start = index + 1;
        }
    }
    if start < text.len() {
        bounds.push((start, text.len()));
    }
    bounds
}

/// Escolhe `count` linhas "instrução completa" a partir de `fraction` do
/// documento: não vazias, 8–120 bytes, sem começar por comentário, cerca de
/// bloco ou separador de tabela; uma a cada 4 linhas, no mínimo.
fn select_lines(text: &str, language: LanguageId, fraction: f64, count: usize) -> Vec<usize> {
    let bounds = line_bounds(text);
    let first = ((bounds.len() as f64 * fraction) as usize).min(bounds.len().saturating_sub(1));
    let mut chosen = Vec::new();
    let mut line = first;
    while chosen.len() < count && line < bounds.len() {
        let (start, end) = bounds[line];
        let content = text[start..end].trim();
        let comment = match language {
            LanguageId::Markdown | LanguageId::MarkdownInline => {
                content.starts_with("```") || content.starts_with("| ---") || content.starts_with('|')
            }
            _ => content.starts_with("//") || content.starts_with("/*") || content.starts_with('*'),
        };
        if (8..=120).contains(&content.len()) && !comment {
            chosen.push(line);
            line += 4;
        } else {
            line += 1;
        }
    }
    // Perto do fim do documento, completa olhando para trás.
    let mut line = first;
    while chosen.len() < count && line > 0 {
        line -= 1;
        let (start, end) = bounds[line];
        let content = text[start..end].trim();
        if (8..=120).contains(&content.len())
            && !content.starts_with("//")
            && !content.starts_with("```")
            && !chosen.iter().any(|&c: &usize| c.abs_diff(line) < 4)
        {
            chosen.push(line);
        }
    }
    chosen
}

/// Operação de digitação.
enum Op {
    /// Insere o texto e avança o cursor `advance` bytes.
    Insert(String, usize),
    /// Pula `n` bytes (fechamento já inserido pelos pares automáticos).
    Skip(usize),
    /// Apaga `n` bytes a partir do cursor (o cursor não anda).
    Delete(usize),
}

fn typing_ops(line: &str, auto_pair: bool) -> Vec<Op> {
    let mut expected: Vec<char> = Vec::new();
    let mut ops = Vec::new();
    for character in line.chars() {
        let len = character.len_utf8();
        if auto_pair && expected.last() == Some(&character) {
            expected.pop();
            ops.push(Op::Skip(len));
            continue;
        }
        let closer = match character {
            '"' => Some('"'),
            '(' => Some(')'),
            '[' => Some(']'),
            '{' => Some('}'),
            _ => None,
        };
        match closer.filter(|_| auto_pair) {
            Some(closer) => {
                expected.push(closer);
                ops.push(Op::Insert(format!("{character}{closer}"), len));
            }
            None => ops.push(Op::Insert(character.to_string(), len)),
        }
    }
    ops
}

/// A linha, digitada com pares automáticos, não deixa fechamentos sobrando
/// (o texto final fica idêntico ao original).
fn balanced(content: &str) -> bool {
    let mut expected: Vec<char> = Vec::new();
    for character in content.chars() {
        if expected.last() == Some(&character) {
            expected.pop();
            continue;
        }
        match character {
            '"' => expected.push('"'),
            '(' => expected.push(')'),
            '[' => expected.push(']'),
            '{' => expected.push('}'),
            _ => {}
        }
    }
    expected.is_empty()
}

/// Linhas de `select_lines` cujo conteúdo é balanceado.
fn select_balanced_lines(text: &str, language: LanguageId, fraction: f64, count: usize) -> Vec<usize> {
    let bounds = line_bounds(text);
    select_lines(text, language, fraction, count * 6)
        .into_iter()
        .filter(|&line| balanced(text[bounds[line].0..bounds[line].1].trim()))
        .take(count)
        .collect()
}

/// Operações para redigitar a linha no lugar: apagar o conteúdo e digitá-lo de
/// novo com pares automáticos. `(cursor inicial, operações)`.
fn retype_in_place(document: &Document, line: usize) -> (usize, Vec<Op>) {
    let start = document.byte_of_line(line);
    let end = document.byte_of_line(line + 1) - 1;
    let original = document.snapshot().slice_to_string(start..end);
    let indent = original.len() - original.trim_start().len();
    let content = original[indent..].to_owned();
    let mut ops = vec![Op::Delete(content.len())];
    ops.extend(typing_ops(&content, true));
    (start + indent, ops)
}

fn viewport_lines(document: &Document, first_line: usize, lines: usize) -> Range<usize> {
    document.byte_of_line(first_line)..document.byte_of_line(first_line + lines)
}

// ---------------------------------------------------------------------------
// Medição de uma edição sequencial (T1, T2).

struct EditContext<'a> {
    run: u32,
    language: LanguageId,
    doc: &'a str,
    position: &'a str,
    line: usize,
    mode: &'a str,
}

struct Measurer {
    client: SyntaxClient,
    document: Document,
    measured: usize,
    csv: Csv,
}

impl Measurer {
    fn open(language: LanguageId, text: &str, csv: Csv) -> Self {
        let document = Document::new(text);
        let viewport = 0..document.byte_of_line(60);
        let mut client = SyntaxClient::open(language, document.snapshot(), viewport);
        client.wait_for(0, Duration::from_secs(600)).expect("parse inicial");
        Self { client, document, measured: 0, csv }
    }

    /// Aplica a edição, envia e espera o resultado (sem fila). Grava uma linha.
    fn edit(&mut self, context: &EditContext, kind: &str, label: &str, range: Range<usize>, text: &str) -> InputEdit {
        let first_line = {
            let snapshot = self.document.snapshot();
            let mut low = 0;
            let mut high = self.document.line_len();
            while low < high {
                let mid = (low + high).div_ceil(2);
                if snapshot.byte_of_line(mid) <= range.start {
                    low = mid;
                } else {
                    high = mid - 1;
                }
            }
            low.saturating_sub(20)
        };
        let t0 = Instant::now();
        let edit = self.document.replace(range, text);
        let snapshot = self.document.snapshot();
        let viewport = viewport_lines(&self.document, first_line, 60);
        self.client.did_edit(snapshot, edit, viewport);
        let main = t0.elapsed();
        self.client.wait_for(self.document.revision(), Duration::from_secs(600)).expect("resultado");
        let latency = t0.elapsed();
        let displayed = self.client.displayed().unwrap();
        let timing = displayed.timing;
        let warmup = self.measured < 10;
        self.measured += 1;
        self.csv.row(format!(
            "{},{},{},{},{},{},{},{},{:?},{},{},{},{},{},{},{},{}",
            context.run,
            context.language.name(),
            context.doc,
            context.position,
            context.line,
            context.mode,
            self.measured,
            kind,
            label,
            warmup,
            us(main),
            us(latency),
            us(timing.parse_host),
            us(timing.parse_injections),
            us(timing.highlight),
            displayed.spans.len(),
            styled_bytes(&displayed.spans)
        ));
        edit
    }

    /// Apaga o conteúdo da linha e redigita, com ou sem pares automáticos.
    fn retype_line(&mut self, context: &EditContext, auto_pair: bool) -> bool {
        let snapshot = self.document.snapshot();
        let start = self.document.byte_of_line(context.line);
        let end = self.document.byte_of_line(context.line + 1) - 1;
        let original = snapshot.slice_to_string(start..end);
        let indent = original.len() - original.trim_start().len();
        let content_start = start + indent;
        let content = original[indent..].to_owned();
        self.edit(context, "apagar_linha", "", content_start..end, "");
        let mut cursor = content_start;
        for op in typing_ops(&content, auto_pair) {
            match op {
                Op::Insert(text, advance) => {
                    let label: String = text.chars().take(1).collect();
                    self.edit(context, "tecla", &label, cursor..cursor, &text);
                    cursor += advance;
                }
                Op::Skip(n) => cursor += n,
                Op::Delete(_) => unreachable!(),
            }
        }
        // Fechamentos que sobraram (pares abertos e não fechados na linha).
        let line_end = self.document.byte_of_line(context.line + 1) - 1;
        if line_end > content_start + content.len() {
            let extra = line_end - (content_start + content.len());
            self.edit(context, "limpeza", "", cursor..cursor + extra, "");
        }
        let restored = self.document.snapshot().slice_to_string(start..self.document.byte_of_line(context.line + 1) - 1);
        restored == original
    }
}

const EDIT_HEADER: &str = "execucao,linguagem,documento,posicao,linha,modo,seq,tipo,caractere,aquecimento,thread_principal_us,edicao_estilos_us,reparse_us,injecoes_us,consulta_us,spans,bytes_com_estilo";

fn has_error(language: LanguageId, snapshot: &Snapshot) -> bool {
    let mut state = SyntaxState::new(language);
    state.parse(snapshot);
    state.any_error()
}

/// T1 e T2: redigitação de linhas válidas em várias posições, e apagar
/// delimitadores (só T1).
fn edit_suite(name: &str, language: LanguageId, label: &str, text: &str, fractions: &[f64], delimiters: bool, lines_csv: &mut Csv) {
    let run = run_number();
    let csv = Csv::new(&format!("{name}-edicoes.csv"), EDIT_HEADER);
    let mut measurer = Measurer::open(language, text, csv);
    let error_before = has_error(language, &measurer.document.snapshot());
    for &fraction in fractions {
        let position = format!("{:.0}%", fraction * 100.0);
        for line in select_lines(text, language, fraction, 3) {
            for (mode, auto_pair) in [("com_pares", true), ("sem_pares", false)] {
                let context = EditContext { run, language, doc: label, position: &position, line, mode };
                let restored = measurer.retype_line(&context, auto_pair);
                let valid_after = !has_error(language, &measurer.document.snapshot());
                lines_csv.row(format!(
                    "{run},{},{label},{position},{line},{mode},{error_before},{restored},{valid_after}",
                    language.name()
                ));
            }
        }
    }
    if delimiters {
        let positions: Vec<usize> =
            text.char_indices().filter(|(_, c)| matches!(c, ')' | ']' | '}')).map(|(i, _)| i).collect();
        let step = (positions.len() / 30).max(1);
        for (index, &position) in positions.iter().step_by(step).take(30).enumerate() {
            let delimiter = &text[position..position + 1];
            let context =
                EditContext { run, language, doc: label, position: "delimitador", line: index, mode: "-" };
            measurer.edit(&context, "apagar_delimitador", delimiter, position..position + 1, "");
            measurer.edit(&context, "desfazer_delimitador", delimiter, position..position, delimiter);
        }
    }
}

fn t1() {
    let run = run_number();
    let mut lines_csv = Csv::new(
        "t1-linhas.csv",
        "execucao,linguagem,documento,posicao,linha,modo,erro_antes,texto_restaurado,valida_depois",
    );
    for language in languages() {
        let text = generate_document(language, 1 << 20);
        println!("T1 execução {run}: {}", language.name());
        edit_suite("t1", language, "sintetico-1MiB", &text, &[0.01, 0.25, 0.50, 0.75, 0.99], true, &mut lines_csv);
    }
}

// ---------------------------------------------------------------------------
// T2: arquivos reais de terceiros (Rust, Markdown, Swift).

fn corpus() -> Vec<(LanguageId, String, PathBuf)> {
    let home = PathBuf::from(std::env::var("HOME").unwrap());
    let registry = std::fs::read_dir(home.join(".cargo/registry/src"))
        .unwrap()
        .filter_map(Result::ok)
        .map(|e| e.path())
        .next()
        .unwrap();
    let toolchain = std::fs::read_dir(home.join(".rustup/toolchains"))
        .unwrap()
        .filter_map(Result::ok)
        .map(|e| e.path())
        .find(|p| p.to_string_lossy().contains("1.99.1"))
        .unwrap();
    let xcode = String::from_utf8(std::process::Command::new("xcode-select").arg("-p").output().unwrap().stdout).unwrap();
    let frameworks = PathBuf::from(xcode.trim())
        .join("Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk/System/Library/Frameworks");
    let swift = |name: &str| {
        frameworks.join(format!(
            "{name}.framework/Versions/A/Modules/{name}.swiftmodule/arm64e-apple-macos.swiftinterface"
        ))
    };
    vec![
        (LanguageId::Rust, "unicode-width/tables_test.rs".into(), registry.join("unicode-width-0.2.3/src/gen/tables_test.rs")),
        (LanguageId::Rust, "windows-sys/Win32/Foundation/mod.rs".into(), registry.join("windows-sys-0.61.2/src/Windows/Win32/Foundation/mod.rs")),
        (LanguageId::Rust, "js-sys/lib.rs".into(), registry.join("js-sys-0.3.107/src/lib.rs")),
        (LanguageId::Markdown, "rust/releases.md".into(), toolchain.join("share/doc/rust/html/releases.md")),
        (LanguageId::Markdown, "libc/CHANGELOG.md".into(), registry.join("libc-0.2.191/CHANGELOG.md")),
        (LanguageId::Swift, "SwiftUI.swiftinterface".into(), swift("SwiftUI")),
        (LanguageId::Swift, "SwiftUICore.swiftinterface".into(), swift("SwiftUICore")),
    ]
}

/// Bytes cobertos por nós ERROR de nível mais alto.
fn error_bytes(node: tree_sitter::Node) -> usize {
    if node.is_error() || node.is_missing() {
        return node.byte_range().len();
    }
    if !node.has_error() {
        return 0;
    }
    let mut cursor = node.walk();
    node.children(&mut cursor).map(error_bytes).sum()
}

fn t2() {
    let run = run_number();
    let mut lines_csv = Csv::new(
        "t2-linhas.csv",
        "execucao,linguagem,documento,posicao,linha,modo,erro_antes,texto_restaurado,valida_depois",
    );
    let mut files_csv = Csv::new(
        "t2-arquivos.csv",
        "execucao,linguagem,documento,bytes,status,parse_inicial_us,memoria_arvore_bytes,fator_memoria,itens_nivel_superior,bytes_em_erro,fracao_em_erro",
    );
    let mut scroll_csv = Csv::new("t2-rolagem.csv", "execucao,linguagem,documento,seq,rolar_estilos_us,consulta_us");
    let corpus: Vec<_> = if smoke() { corpus().into_iter().step_by(3).collect() } else { corpus() };
    for (language, label, path) in corpus {
        let Ok(text) = std::fs::read_to_string(&path) else {
            files_csv.row(format!("{run},{},{label},0,ilegivel_ou_ausente,,,,,,", language.name()));
            continue;
        };
        if text.len() > 10 << 20 {
            files_csv.row(format!("{run},{},{label},{},excluido_acima_de_10MiB,,,,,,", language.name(), text.len()));
            continue;
        }
        println!("T2 execução {run}: {label} ({} bytes)", text.len());
        // C4.4 + estatísticas da árvore.
        let document = Document::new(&text);
        let before = TS_LIVE_BYTES.load(Ordering::Relaxed);
        let mut state = SyntaxState::new(language);
        let t0 = Instant::now();
        state.parse(&document.snapshot());
        let parse = t0.elapsed();
        let tree_bytes = TS_LIVE_BYTES.load(Ordering::Relaxed) - before;
        drop(state);
        let mut parser = Parser::new();
        parser.set_language(&config(language).language).unwrap();
        let tree = parser.parse(&text, None).unwrap();
        let root = tree.root_node();
        let errors = error_bytes(root);
        files_csv.row(format!(
            "{run},{},{label},{},ok,{},{tree_bytes},{:.1},{},{errors},{:.4}",
            language.name(),
            text.len(),
            us(parse),
            tree_bytes as f64 / text.len() as f64,
            root.named_child_count(),
            errors as f64 / text.len() as f64
        ));
        drop(tree);
        // C4.2 em 3 posições.
        edit_suite("t2", language, &label, &text, &[0.25, 0.50, 0.75], false, &mut lines_csv);
        // Rolagem em 20 posições.
        let mut client = SyntaxClient::open(language, document.snapshot(), 0..document.byte_of_line(60));
        client.wait_for(0, Duration::from_secs(600)).expect("parse inicial");
        let lines = document.line_len();
        for index in 0..20 {
            let first = (index * 7919) % lines.saturating_sub(61).max(1);
            let viewport = viewport_lines(&document, first, 60);
            let t0 = Instant::now();
            client.did_scroll(document.snapshot(), viewport.clone());
            loop {
                let result = client.worker.recv_timeout(Duration::from_secs(60)).expect("resultado");
                if result.viewport == viewport {
                    scroll_csv.row(format!(
                        "{run},{},{label},{index},{},{}",
                        language.name(),
                        us(t0.elapsed()),
                        us(result.timing.highlight)
                    ));
                    break;
                }
            }
        }
    }
}

// ---------------------------------------------------------------------------
// T4: memória. Um cenário por processo (o pico do kernel é o pico da vida do
// processo, logo é o pico do cenário).

struct Sampler {
    max: Arc<AtomicU64>,
    stop: Arc<AtomicBool>,
    handle: Option<std::thread::JoinHandle<()>>,
}

impl Sampler {
    fn start() -> Self {
        let max = Arc::new(AtomicU64::new(0));
        let stop = Arc::new(AtomicBool::new(false));
        let (m, s) = (Arc::clone(&max), Arc::clone(&stop));
        let handle = std::thread::spawn(move || {
            while !s.load(Ordering::Relaxed) {
                m.fetch_max(rusage().phys_footprint, Ordering::Relaxed);
                std::thread::sleep(Duration::from_millis(1));
            }
        });
        Self { max, stop, handle: Some(handle) }
    }
    /// Máximo amostrado desde a última leitura (e zera).
    fn take(&self) -> u64 {
        self.max.swap(0, Ordering::Relaxed)
    }
}

impl Drop for Sampler {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::Relaxed);
        if let Some(handle) = self.handle.take() {
            let _ = handle.join();
        }
    }
}

struct MemoryLog {
    csv: Csv,
    run: u32,
    doc: String,
    scenario: String,
    text_bytes: usize,
    baseline: u64,
}

impl MemoryLog {
    fn record(&mut self, event: &str, sampler: &Sampler, relief: Option<usize>, extra_us: Option<Duration>) {
        let usage = rusage();
        let stats = malloc_stats();
        self.csv.row(format!(
            "{},{},{},{},{},{},{},{},{},{},{},{},{},{},{}",
            self.run,
            self.doc,
            self.scenario,
            event,
            self.text_bytes,
            self.baseline,
            usage.phys_footprint,
            usage.lifetime_max_phys_footprint,
            usage.interval_max_phys_footprint,
            sampler.take(),
            TS_LIVE_BYTES.load(Ordering::Relaxed),
            stats.size_in_use,
            stats.size_allocated,
            relief.map(|r| r.to_string()).unwrap_or_default(),
            extra_us.map(us).unwrap_or_default()
        ));
    }
}

fn type_lines(client: &mut SyntaxClient, document: &mut Document, language: LanguageId, count: usize) {
    // Redigita no lugar linhas balanceadas do meio do documento, com pares
    // automáticos; o texto volta exatamente ao original a cada linha.
    let lines = select_balanced_lines(&document.text(), language, 0.5, 8);
    let mut typed = 0;
    'outer: for &line in lines.iter().cycle() {
        let (mut cursor, ops) = retype_in_place(document, line);
        for op in ops {
            let (range, text, advance) = match op {
                Op::Delete(n) => (cursor..cursor + n, String::new(), 0),
                Op::Insert(text, advance) => (cursor..cursor, text, advance),
                Op::Skip(n) => {
                    cursor += n;
                    continue;
                }
            };
            let edit = document.replace(range, &text);
            client.did_edit(document.snapshot(), edit, 0..0);
            client.wait_for(document.revision(), Duration::from_secs(600)).expect("resultado");
            cursor += advance;
            typed += 1;
            if typed >= count {
                break 'outer;
            }
        }
    }
}

fn t4() {
    let run = run_number();
    let scenario = std::env::var("ORKA_T4_SCENARIO").expect("ORKA_T4_SCENARIO");
    let doc = std::env::var("ORKA_T4_DOC").expect("ORKA_T4_DOC");
    let (language, bytes) = match doc.as_str() {
        "rust1" => (LanguageId::Rust, 1 << 20),
        "rust4" => (LanguageId::Rust, 4 << 20),
        "rust10" => (LanguageId::Rust, 10 << 20),
        "md1" => (LanguageId::Markdown, 1 << 20),
        other => panic!("documento desconhecido: {other}"),
    };
    // Consultas compiladas antes da linha de base (custo fixo por processo).
    let _ = config(language);
    if language == LanguageId::Markdown {
        let _ = config(LanguageId::Rust);
        let _ = config(LanguageId::Swift);
        let _ = config(LanguageId::MarkdownInline);
    }
    let text = generate_document(language, bytes);
    let text_bytes = text.len();
    let mut document = Document::new(&text);
    drop(text);
    let sampler = Sampler::start();
    std::thread::sleep(Duration::from_millis(50));
    let baseline = rusage().phys_footprint;
    let mut log = MemoryLog {
        csv: Csv::new(
            "t4-memoria.csv",
            "execucao,documento,cenario,evento,bytes_texto,linha_de_base,phys_footprint,pico_vida_kernel,pico_intervalo_kernel,max_amostrado_1ms,arvores_vivas_ts,malloc_em_uso,malloc_obtido_do_sistema,devolvido_pela_chamada,duracao_us",
        ),
        run,
        doc: doc.clone(),
        scenario: scenario.clone(),
        text_bytes,
        baseline,
    };
    log.record("linha_de_base", &sampler, None, None);
    let open = |document: &Document| {
        let t0 = Instant::now();
        let mut client = SyntaxClient::open(language, document.snapshot(), 0..document.byte_of_line(60));
        client.wait_for(0, Duration::from_secs(600)).expect("parse inicial");
        (client, t0.elapsed())
    };
    let close_and_relieve = |client: SyntaxClient, log: &mut MemoryLog, sampler: &Sampler, label: &str| {
        drop(client);
        std::thread::sleep(Duration::from_millis(100));
        log.record(&format!("{label}fechado"), sampler, None, None);
        // SAFETY: zona nula = todas as zonas; objetivo 0 = devolver o máximo possível.
        let returned = unsafe { malloc_zone_pressure_relief(std::ptr::null_mut(), 0) };
        std::thread::sleep(Duration::from_millis(100));
        log.record(&format!("{label}apos_liberacao"), sampler, Some(returned), None);
        // Devolução tardia: o alocador pode devolver páginas livres depois.
        std::thread::sleep(Duration::from_secs(2));
        log.record(&format!("{label}apos_2s"), sampler, None, None);
    };
    match scenario.as_str() {
        "A" => {
            let (client, parse) = open(&document);
            log.record("aberto", &sampler, None, Some(parse));
            drop(client);
        }
        "B" => {
            let (mut client, parse) = open(&document);
            log.record("aberto", &sampler, None, Some(parse));
            type_lines(&mut client, &mut document, language, 200);
            log.record("editado_200", &sampler, None, None);
        }
        "C" => {
            let (mut client, parse) = open(&document);
            log.record("aberto", &sampler, None, Some(parse));
            let position = document.byte_of_line(2);
            let fragment = if language == LanguageId::Markdown { "<!--" } else { "/*" };
            let t0 = Instant::now();
            let edit = document.replace(position..position, fragment);
            client.did_edit(document.snapshot(), edit, 0..document.byte_of_line(60));
            client.wait_for(document.revision(), Duration::from_secs(600)).expect("resultado");
            log.record("reparse_abrir", &sampler, None, Some(t0.elapsed()));
            let t0 = Instant::now();
            let edit = document.replace(position..position + fragment.len(), "");
            client.did_edit(document.snapshot(), edit, 0..document.byte_of_line(60));
            client.wait_for(document.revision(), Duration::from_secs(600)).expect("resultado");
            log.record("reparse_desfazer", &sampler, None, Some(t0.elapsed()));
        }
        "D" => {
            let (mut client, parse) = open(&document);
            log.record("aberto", &sampler, None, Some(parse));
            type_lines(&mut client, &mut document, language, 200);
            log.record("editado_200", &sampler, None, None);
            close_and_relieve(client, &mut log, &sampler, "");
        }
        "E" => {
            for cycle in 1..=5 {
                let (mut client, _) = open(&document);
                type_lines(&mut client, &mut document, language, 50);
                close_and_relieve(client, &mut log, &sampler, &format!("ciclo{cycle}_"));
            }
        }
        other => panic!("cenário desconhecido: {other}"),
    }
    log.record("fim", &sampler, None, None);
}

// ---------------------------------------------------------------------------
// T5: ritmo humano (tecla → estilos visíveis, desatualização, C4.1).

struct SavedFrame {
    revision: u64,
    snapshot: Snapshot,
    viewport: Range<usize>,
    displayed: Vec<StyleSpan>,
}

/// Calcula, para cada quadro salvo, o destaque correto da revisão daquele
/// quadro, repetindo as edições num estado-oráculo incremental.
fn correct_spans_for(
    language: LanguageId,
    original: &str,
    edits: &[(Range<usize>, String)],
    frames: &[SavedFrame],
) -> Vec<Vec<StyleSpan>> {
    let mut document = Document::new(original);
    let mut state = SyntaxState::new(language);
    state.parse(&document.snapshot());
    let mut applied = 0usize;
    let mut order: Vec<usize> = (0..frames.len()).collect();
    order.sort_by_key(|&i| frames[i].revision);
    let mut result = vec![Vec::new(); frames.len()];
    for index in order {
        let frame = &frames[index];
        if (applied as u64) < frame.revision {
            while (applied as u64) < frame.revision {
                let (range, text) = &edits[applied];
                let edit = document.replace(range.clone(), text);
                state.edit(&edit);
                applied += 1;
            }
            state.parse(&document.snapshot());
        }
        result[index] = state.highlight(&frame.snapshot, frame.viewport.clone());
    }
    result
}

/// Bytes não brancos do viewport cujo estilo exibido difere do correto, e
/// quantos deles estão sem estilo quando deveriam ter.
fn compare_frame(frame: &SavedFrame, correct: &[StyleSpan]) -> (usize, usize, usize) {
    let text = frame.snapshot.slice_to_string(frame.viewport.clone());
    let base = frame.viewport.start;
    let (mut total, mut stale, mut missing) = (0, 0, 0);
    for (offset, byte) in text.bytes().enumerate() {
        if byte.is_ascii_whitespace() || (byte & 0xC0) == 0x80 {
            continue;
        }
        total += 1;
        let position = base + offset;
        let shown = style_at(&frame.displayed, position);
        let right = style_at(correct, position);
        if shown != right {
            stale += 1;
            if shown.is_none() && right.is_some() {
                missing += 1;
            }
        }
    }
    (total, stale, missing)
}

fn t5() {
    let run = run_number();
    let mut keys_csv = Csv::new(
        "t5-teclas.csv",
        "execucao,linguagem,documento,cadencia_ms,seq,thread_principal_us,tecla_estilos_visiveis_us",
    );
    let mut frames_csv = Csv::new(
        "t5-quadros.csv",
        "execucao,linguagem,documento,cadencia_ms,quadro,atraso_revisoes,custo_quadro_us,salvo,bytes_avaliados,bytes_desatualizados,bytes_sem_estilo_indevido",
    );
    let large = if smoke() { vec![] } else { vec![LanguageId::Rust, LanguageId::TypeScript, LanguageId::Swift] };
    let configs: Vec<(LanguageId, usize)> = languages()
        .into_iter()
        .map(|l| (l, 1usize << 20))
        .chain(large.into_iter().map(|l| (l, 10usize << 20)))
        .collect();
    for (language, bytes) in configs {
        for cadence_ms in [30u64, 100] {
            let doc = format!("sintetico-{}MiB", bytes >> 20);
            println!("T5 execução {run}: {} {doc} {cadence_ms} ms", language.name());
            let original = generate_document(language, bytes);
            let mut document = Document::new(&original);
            // Viewport: 60 linhas em volta da linha digitada (meio do documento).
            let lines = select_balanced_lines(&original, language, 0.5, 4);
            let first_line = lines[0].saturating_sub(20);
            let mut viewport = viewport_lines(&document, first_line, 60);
            let mut client = SyntaxClient::open(language, document.snapshot(), viewport.clone());
            client.wait_for(0, Duration::from_secs(600)).expect("parse inicial");
            let keys = if smoke() { 20 } else if cadence_ms == 30 { 150 } else { 80 };
            let mut edits: Vec<(Range<usize>, String)> = Vec::new();
            let mut key_times: Vec<(u64, Instant, Duration)> = Vec::new(); // (revisão, instante, custo)
            let mut covered = 0usize;
            let mut frames: Vec<SavedFrame> = Vec::new();
            let mut frame_rows: Vec<(usize, u64, Duration, Option<usize>)> = Vec::new();
            let mut frame_index = 0usize;
            let mut frame_buffer = Vec::new();
            let frame_period = Duration::from_micros(8333);
            let start = Instant::now();
            let mut next_frame = start;
            let mut typed = 0usize;
            let mut line_cursor = 0usize;
            let mut pending_ops: std::collections::VecDeque<Op> = std::collections::VecDeque::new();
            let mut cursor = 0usize;
            let mut next_key = start + Duration::from_millis(cadence_ms);
            let mut draw = |client: &mut SyntaxClient,
                            document: &Document,
                            viewport: &Range<usize>,
                            key_times: &[(u64, Instant, Duration)],
                            covered: &mut usize,
                            frames: &mut Vec<SavedFrame>,
                            frame_rows: &mut Vec<(usize, u64, Duration, Option<usize>)>,
                            frame_index: &mut usize,
                            keys_rows: &mut Vec<(usize, Duration, Duration)>| {
                client.poll();
                let now = Instant::now();
                let shown = client.view.displayed_revision().unwrap_or(0);
                while *covered < key_times.len() && key_times[*covered].0 <= shown {
                    let (_, at, cost) = key_times[*covered];
                    keys_rows.push((*covered, cost, now - at));
                    *covered += 1;
                }
                let t = Instant::now();
                client.view.viewport_spans(viewport, &mut frame_buffer);
                let cost = t.elapsed();
                let saved = if (*frame_index).is_multiple_of(5) {
                    frames.push(SavedFrame {
                        revision: document.revision(),
                        snapshot: document.snapshot(),
                        viewport: viewport.clone(),
                        displayed: frame_buffer.clone(),
                    });
                    Some(frames.len() - 1)
                } else {
                    None
                };
                frame_rows.push((*frame_index, document.revision() - shown, cost, saved));
                *frame_index += 1;
            };
            let mut keys_rows: Vec<(usize, Duration, Duration)> = Vec::new();
            loop {
                let now = Instant::now();
                if now >= next_frame {
                    draw(&mut client, &document, &viewport, &key_times, &mut covered, &mut frames, &mut frame_rows, &mut frame_index, &mut keys_rows);
                    next_frame += frame_period;
                }
                if typed < keys && Instant::now() >= next_key {
                    // Próxima tecla (pula fechamentos sem custo de tecla).
                    loop {
                        if pending_ops.is_empty() {
                            // Redigita no lugar a próxima linha balanceada.
                            let line = lines[line_cursor % lines.len()];
                            line_cursor += 1;
                            let (start, ops) = retype_in_place(&document, line);
                            cursor = start;
                            pending_ops.extend(ops);
                        }
                        let (range, text, advance) = match pending_ops.pop_front().unwrap() {
                            Op::Skip(n) => {
                                cursor += n;
                                continue;
                            }
                            Op::Delete(n) => (cursor..cursor + n, String::new(), 0),
                            Op::Insert(text, advance) => (cursor..cursor, text, advance),
                        };
                        let t0 = Instant::now();
                        let edit = document.replace(range.clone(), &text);
                        viewport.end = (viewport.end + edit.new_end_byte) - edit.old_end_byte;
                        client.did_edit(document.snapshot(), edit, viewport.clone());
                        let cost = t0.elapsed();
                        edits.push((range, text));
                        key_times.push((document.revision(), t0, cost));
                        cursor += advance;
                        typed += 1;
                        break;
                    }
                    next_key += Duration::from_millis(cadence_ms);
                }
                if typed >= keys && covered >= key_times.len() {
                    break;
                }
                let wake = if typed < keys { next_frame.min(next_key) } else { next_frame };
                let now = Instant::now();
                if wake > now {
                    std::thread::sleep(wake - now);
                }
            }
            drop(client);
            // Pós-processamento: destaque correto de cada quadro salvo.
            let correct = correct_spans_for(language, &original, &edits, &frames);
            for (index, cost, latency) in &keys_rows {
                keys_csv.row(format!(
                    "{run},{},{doc},{cadence_ms},{index},{},{}",
                    language.name(),
                    us(*cost),
                    us(*latency)
                ));
            }
            for (index, lag, cost, saved) in frame_rows {
                let (total, stale, missing) = match saved {
                    Some(i) => compare_frame(&frames[i], &correct[i]),
                    None => (0, 0, 0),
                };
                frames_csv.row(format!(
                    "{run},{},{doc},{cadence_ms},{index},{lag},{},{},{total},{stale},{missing}",
                    language.name(),
                    us(cost),
                    saved.is_some()
                ));
            }
        }
    }
}

// ---------------------------------------------------------------------------
// T5 (UTF-16): as duas alternativas de montagem do quadro, completas.

/// Edição em unidades UTF-16 absolutas (alternativa a).
#[derive(Clone, Copy)]
struct Edit16 {
    start: usize,
    old_end: usize,
    new_end: usize,
    continues_word: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct Span16 {
    start: usize,
    end: usize,
    style: Style,
}

/// Mesmas regras de `shift_spans`, em unidades UTF-16 (função monótona das
/// posições, logo equivalente).
fn shift_spans16(spans: &mut Vec<Span16>, edit: &Edit16) {
    let (start, old_end, new_end) = (edit.start, edit.old_end, edit.new_end);
    spans.retain_mut(|span| {
        let original = *span;
        span.start = if original.start < start {
            original.start
        } else if original.start >= old_end {
            original.start - old_end + new_end
        } else {
            new_end
        };
        span.end = if original.end <= start {
            if edit.continues_word && original.end == start && original.start < start {
                new_end
            } else {
                original.end
            }
        } else if original.end >= old_end {
            original.end - old_end + new_end
        } else {
            start
        };
        span.start < span.end
    });
}

/// Saída comum das duas alternativas: por linha do viewport, triplas
/// `[início UTF-16 relativo à linha, comprimento, categoria]`.
#[derive(Default, PartialEq, Eq, Debug)]
struct Frame {
    words: Vec<u32>, // [linha, início16, comprimento16, estilo] achatado
    text_bytes: usize,
}

/// Alternativa (b): spans em bytes, deslocados em bytes; conversão por linha
/// depois do deslocamento, percorrendo o texto da linha já lido.
fn assemble_b(rope: &Rope, base: &[StyleSpan], pending: &[InputEdit], first_line: usize, lines: usize, scratch: &mut Vec<StyleSpan>, clipped: &mut Vec<StyleSpan>) -> Frame {
    scratch.clear();
    scratch.extend_from_slice(base);
    for edit in pending {
        shift_spans(scratch, edit);
    }
    let mut frame = Frame::default();
    for line in first_line..(first_line + lines).min(rope.line_len()) {
        let line_start = rope.byte_of_line(line);
        let text = rope.line(line).to_string();
        frame.text_bytes += text.len();
        let range = line_start..line_start + text.len();
        clip_spans(scratch, &range, clipped);
        let bytes = text.as_bytes();
        let (mut byte, mut unit) = (0usize, 0usize);
        let advance = |target: usize, byte: &mut usize, unit: &mut usize| {
            while *byte < target {
                let lead = bytes[*byte];
                let (width, units) = match lead {
                    0x00..=0x7F => (1, 1),
                    0xC0..=0xDF => (2, 1),
                    0xE0..=0xEF => (3, 1),
                    _ => (4, 2),
                };
                *byte += width;
                *unit += units;
            }
        };
        for span in clipped.iter().filter(|span| span.start < span.end) {
            advance(span.start - line_start, &mut byte, &mut unit);
            let start16 = unit;
            advance(span.end - line_start, &mut byte, &mut unit);
            frame.words.extend([(line - first_line) as u32, start16 as u32, (unit - start16) as u32, span.style as u32]);
        }
    }
    frame
}

/// Alternativa (a): spans em UTF-16 absoluto (convertidos no worker), edições
/// convertidas para UTF-16 na tecla, deslocamento em UTF-16; por linha, a
/// posição UTF-16 do início da linha vem do índice da rope.
fn assemble_a(rope: &Rope, base16: &[Span16], pending16: &[Edit16], first_line: usize, lines: usize, scratch: &mut Vec<Span16>) -> Frame {
    scratch.clear();
    scratch.extend_from_slice(base16);
    for edit in pending16 {
        shift_spans16(scratch, edit);
    }
    let mut frame = Frame::default();
    for line in first_line..(first_line + lines).min(rope.line_len()) {
        let line_start = rope.byte_of_line(line);
        let text = rope.line(line).to_string();
        frame.text_bytes += text.len();
        let start16 = rope.utf16_code_unit_of_byte(line_start);
        let end16 = rope.utf16_code_unit_of_byte(line_start + text.len());
        let first = scratch.partition_point(|span| span.end <= start16);
        for span in &scratch[first..] {
            if span.start >= end16 {
                break;
            }
            let s = span.start.max(start16);
            let e = span.end.min(end16);
            if s >= e {
                continue;
            }
            frame.words.extend([(line - first_line) as u32, (s - start16) as u32, (e - s) as u32, span.style as u32]);
        }
    }
    frame
}

/// Conversão do worker na alternativa (a): spans do resultado (bytes) para
/// UTF-16 absoluto, com uma consulta ao índice e uma passada pelo texto.
fn worker_to_utf16(rope: &Rope, viewport: &Range<usize>, spans: &[StyleSpan]) -> Vec<Span16> {
    let text = rope.byte_slice(viewport.clone()).to_string();
    let base16 = rope.utf16_code_unit_of_byte(viewport.start);
    let bytes = text.as_bytes();
    let (mut byte, mut unit) = (0usize, 0usize);
    let mut out = Vec::with_capacity(spans.len());
    let advance = |target: usize, byte: &mut usize, unit: &mut usize| {
        while *byte < target {
            let (width, units) = match bytes[*byte] {
                0x00..=0x7F => (1, 1),
                0xC0..=0xDF => (2, 1),
                0xE0..=0xEF => (3, 1),
                _ => (4, 2),
            };
            *byte += width;
            *unit += units;
        }
    };
    for span in spans {
        advance(span.start - viewport.start, &mut byte, &mut unit);
        let start = base16 + unit;
        advance(span.end - viewport.start, &mut byte, &mut unit);
        out.push(Span16 { start, end: base16 + unit, style: span.style });
    }
    out
}

/// Referência lenta e independente: converte com `encode_utf16` caractere a caractere.
fn reference_frame(rope: &Rope, shifted: &[StyleSpan], first_line: usize, lines: usize) -> Frame {
    let mut frame = Frame::default();
    for line in first_line..(first_line + lines).min(rope.line_len()) {
        let line_start = rope.byte_of_line(line);
        let text = rope.line(line).to_string();
        frame.text_bytes += text.len();
        let to16 = |byte: usize| text[..byte].encode_utf16().count();
        for span in shifted {
            let s = span.start.max(line_start);
            let e = span.end.min(line_start + text.len());
            if s < e {
                let (s16, e16) = (to16(s - line_start), to16(e - line_start));
                frame.words.extend([(line - first_line) as u32, s16 as u32, (e16 - s16) as u32, span.style as u32]);
            }
        }
    }
    frame
}

fn t5_utf16() {
    let run = run_number();
    let mut csv = Csv::new(
        "t5-utf16.csv",
        "execucao,linguagem,edicoes_pendentes,seq,alternativa,custo_tecla_us,custo_quadro_us,custo_worker_us,bytes_texto_lidos,iguais_entre_si,igual_referencia",
    );
    for language in languages() {
        println!("T5-UTF16 execução {run}: {}", language.name());
        let original = generate_document(language, 1 << 20);
        let lines_to_type = select_lines(&original, language, 0.5, 30);
        let first_line = lines_to_type[0].saturating_sub(10);
        for pending_target in [0usize, 1, 5, 20] {
            let mut document = Document::new(&original);
            let mut rope = Rope::from(original.as_str());
            let mut state = SyntaxState::new(language);
            let deliver = |state: &mut SyntaxState, document: &Document, rope: &Rope| {
                let snapshot = document.snapshot();
                state.parse(&snapshot);
                let viewport = document.byte_of_line(first_line)..document.byte_of_line(first_line + 60);
                let spans = state.highlight(&snapshot, viewport.clone());
                let t = Instant::now();
                let spans16 = worker_to_utf16(rope, &viewport, &spans);
                (spans, spans16, t.elapsed())
            };
            let (mut base, mut base16, mut worker_cost) = deliver(&mut state, &document, &rope);
            let mut pending: Vec<InputEdit> = Vec::new();
            let mut pending16: Vec<Edit16> = Vec::new();
            let (mut scratch, mut clipped, mut scratch16) = (Vec::new(), Vec::new(), Vec::new());
            let samples_wanted = if smoke() { 10 } else { 100 };
            let mut samples = 0usize;
            let mut seq = 0usize;
            let bounds = line_bounds(&original);
            let mut ops: std::collections::VecDeque<Op> = std::collections::VecDeque::new();
            let mut cursor = 0usize;
            let mut next_line = 0usize;
            while samples < samples_wanted {
                // Próxima edição de digitação (nova linha + cópia com pares).
                let (range, text) = loop {
                    if ops.is_empty() {
                        let line = lines_to_type[next_line % lines_to_type.len()];
                        next_line += 1;
                        let (s, e) = bounds[line];
                        let content = original[s..e].trim().to_owned();
                        let indent = original[s..e].len() - original[s..e].trim_start().len();
                        cursor = document.byte_of_line(first_line + 30) - 1;
                        ops.push_back(Op::Insert(format!("\n{}", " ".repeat(indent)), 1 + indent));
                        ops.extend(typing_ops(&content, true));
                    }
                    match ops.pop_front().unwrap() {
                        Op::Skip(n) => cursor += n,
                        Op::Delete(_) => unreachable!(),
                        Op::Insert(text, advance) => {
                            let range = cursor..cursor;
                            cursor += advance;
                            break (range, text);
                        }
                    }
                };
                // Tecla. (a) converte a edição para UTF-16 antes/depois de aplicar.
                let t = Instant::now();
                let start16 = rope.utf16_code_unit_of_byte(range.start);
                let old_end16 = rope.utf16_code_unit_of_byte(range.end);
                let key_a_before = t.elapsed();
                let edit = document.replace(range.clone(), &text);
                if range.is_empty() {
                    rope.insert(range.start, &text);
                } else {
                    rope.replace(range.clone(), &text);
                }
                let t = Instant::now();
                let new_end16 = rope.utf16_code_unit_of_byte(edit.new_end_byte);
                let key_a = key_a_before + t.elapsed();
                state.edit(&edit);
                let is_insertion = edit.old_end_byte == edit.start_byte && edit.new_end_byte > edit.start_byte;
                let continues_word = is_insertion && edit.new_end_position.row == edit.start_position.row;
                pending.push(edit);
                pending16.push(Edit16 { start: start16, old_end: old_end16, new_end: new_end16, continues_word });
                seq += 1;
                if pending.len() == pending_target || pending_target == 0 {
                    if pending_target == 0 {
                        let delivered = deliver(&mut state, &document, &rope);
                        base = delivered.0;
                        base16 = delivered.1;
                        worker_cost = delivered.2;
                        pending.clear();
                        pending16.clear();
                    }
                    // Quadro com exatamente `pending_target` edições pendentes.
                    let t = Instant::now();
                    let frame_b = assemble_b(&rope, &base, &pending, first_line, 60, &mut scratch, &mut clipped);
                    let cost_b = t.elapsed();
                    let t = Instant::now();
                    let frame_a = assemble_a(&rope, &base16, &pending16, first_line, 60, &mut scratch16);
                    let cost_a = t.elapsed();
                    let reference = reference_frame(&rope, &scratch, first_line, 60);
                    let equal = frame_a == frame_b;
                    let equal_reference = frame_b == reference;
                    if !equal_reference && std::env::var_os("ORKA_DEBUG_UTF16").is_some() {
                        let i = frame_b.words.iter().zip(&reference.words).position(|(x, y)| x != y);
                        eprintln!("diferença em {:?}: b={:?} ref={:?} (tamanhos {} {})", i,
                            i.map(|i| &frame_b.words[i - i % 4..(i - i % 4 + 8).min(frame_b.words.len())]),
                            i.map(|i| &reference.words[i - i % 4..(i - i % 4 + 8).min(reference.words.len())]),
                            frame_b.words.len(), reference.words.len());
                    }
                    csv.row(format!(
                        "{run},{},{pending_target},{seq},b,0.0,{},0.0,{},{equal},{equal_reference}",
                        language.name(),
                        us(cost_b),
                        frame_b.text_bytes
                    ));
                    csv.row(format!(
                        "{run},{},{pending_target},{seq},a,{},{},{},{},{equal},{equal_reference}",
                        language.name(),
                        us(key_a),
                        us(cost_a),
                        us(worker_cost),
                        frame_a.text_bytes
                    ));
                    samples += 1;
                    if pending_target > 0 {
                        let delivered = deliver(&mut state, &document, &rope);
                        base = delivered.0;
                        base16 = delivered.1;
                        worker_cost = delivered.2;
                        pending.clear();
                        pending16.clear();
                    }
                }
            }
        }
    }
}

// ---------------------------------------------------------------------------
// T6: modelo de viewport em linhas (não é o AppKit).

struct T6Run<'a> {
    language: LanguageId,
    doc: &'a str,
    document: Document,
    client: SyntaxClient,
    first_line: usize,
    edits: Vec<(Range<usize>, String)>,
    frames: Vec<SavedFrame>,
    frame_meta: Vec<(String, usize, usize)>, // (evento, repetição, quadro no evento)
    results_csv: &'a mut Csv,
    run: u32,
}

impl T6Run<'_> {
    fn viewport(&self) -> Range<usize> {
        viewport_lines(&self.document, self.first_line, 60)
    }

    fn apply(&mut self, range: Range<usize>, text: &str) {
        let edit = self.document.replace(range.clone(), text);
        self.edits.push((range, text.to_owned()));
        let viewport = self.viewport();
        self.client.did_edit(self.document.snapshot(), edit, viewport);
    }

    /// Desenha quadros a cada 8,3 ms até a revisão atual estar exibida e mais
    /// `extra` quadros (ou até `max` quadros), salvando todos.
    fn frames_until_current(&mut self, event: &str, rep: usize, extra: usize, max: usize) {
        let target = self.document.revision();
        let mut frame = Vec::new();
        let mut after = 0usize;
        let mut last_spans = usize::MAX;
        for index in 0..max {
            let t0 = Instant::now();
            if self.client.poll()
                && let Some(result) = self.client.displayed()
            {
                let spans = styled_bytes(&result.spans);
                self.results_csv.row(format!(
                    "{},{},{},{event},{rep},{},{},{},{}",
                    self.run,
                    self.language.name(),
                    self.doc,
                    result.revision,
                    result.spans.len(),
                    spans,
                    if last_spans == usize::MAX { String::new() } else { last_spans.to_string() }
                ));
                last_spans = spans;
            }
            let viewport = self.viewport();
            self.client.view.viewport_spans(&viewport, &mut frame);
            self.frames.push(SavedFrame {
                revision: self.document.revision(),
                snapshot: self.document.snapshot(),
                viewport,
                displayed: frame.clone(),
            });
            self.frame_meta.push((event.to_owned(), rep, index));
            if self.client.view.displayed_revision() == Some(target) {
                after += 1;
                if after > extra {
                    break;
                }
            }
            let elapsed = t0.elapsed();
            if elapsed < Duration::from_micros(8333) {
                std::thread::sleep(Duration::from_micros(8333) - elapsed);
            }
        }
    }
}

fn t6() {
    let run = run_number();
    let mut frames_csv = Csv::new(
        "t6-quadros.csv",
        "execucao,linguagem,documento,evento,repeticao,quadro,revisao,bytes_avaliados,bytes_sem_estilo_indevido,bytes_desatualizados",
    );
    let mut results_csv = Csv::new(
        "t6-resultados.csv",
        "execucao,linguagem,documento,evento,repeticao,revisao,spans,bytes_com_estilo,bytes_com_estilo_anterior",
    );
    let mut configs: Vec<(LanguageId, usize)> = languages().into_iter().map(|l| (l, 1usize << 20)).collect();
    if !smoke() {
        configs.push((LanguageId::Rust, 10 << 20));
    }
    for (language, bytes) in configs {
        let doc = format!("sintetico-{}MiB", bytes >> 20);
        println!("T6 execução {run}: {} {doc}", language.name());
        let original = generate_document(language, bytes);
        let document = Document::new(&original);
        let lines = select_lines(&original, language, 0.5, 4);
        let first_line = lines[0].saturating_sub(20);
        let viewport = viewport_lines(&document, first_line, 60);
        let mut client = SyntaxClient::open(language, document.snapshot(), viewport);
        client.wait_for(0, Duration::from_secs(600)).expect("parse inicial");
        let mut state = T6Run {
            language,
            doc: &doc,
            document,
            client,
            first_line,
            edits: Vec::new(),
            frames: Vec::new(),
            frame_meta: Vec::new(),
            results_csv: &mut results_csv,
            run,
        };
        let reps = if smoke() { 2 } else { 20 };
        let code = language != LanguageId::Markdown;
        for rep in 0..reps {
            // (a) apagar a quebra de linha do meio do viewport (puxa uma linha
            // nova por baixo) e desfazer.
            let line = state.first_line + 30;
            let newline = state.document.byte_of_line(line + 1) - 1;
            state.apply(newline..newline + 1, "");
            state.frames_until_current("a_apagar_quebra", rep, 2, 120);
            state.apply(newline..newline, "\n");
            state.frames_until_current("a_desfazer", rep, 2, 120);

            // (c) redigitar no lugar uma linha balanceada no fim do viewport.
            if rep < 5 {
                let text = state.document.text();
                let bounds = line_bounds(&text);
                let candidate = (state.first_line + 50..state.first_line + 60)
                    .rev()
                    .find(|&l| balanced(text[bounds[l].0..bounds[l].1].trim()) && !text[bounds[l].0..bounds[l].1].trim().is_empty());
                if let Some(line) = candidate {
                    let (mut cursor, ops) = retype_in_place(&state.document, line);
                    for op in ops {
                        match op {
                            Op::Delete(n) => state.apply(cursor..cursor + n, ""),
                            Op::Insert(text, advance) => {
                                state.apply(cursor..cursor, &text);
                                cursor += advance;
                            }
                            Op::Skip(n) => {
                                cursor += n;
                                continue;
                            }
                        }
                        state.frames_until_current("c_digitar_fim_do_viewport", rep, 0, 120);
                    }
                }
            }

            // (b) desfazer um `/*` no início (reparse longo) e rolar uma página
            // logo em seguida; depois voltar.
            if code && rep < 5 {
                let position = state.document.byte_of_line(2);
                state.apply(position..position, "/*");
                state.frames_until_current("b_preparar", rep, 0, 1200);
                state.apply(position..position + 2, "");
                state.first_line += 60;
                let viewport = state.viewport();
                state.client.did_scroll(state.document.snapshot(), viewport);
                state.frames_until_current("b_desfazer_e_rolar", rep, 2, 1200);
                state.first_line -= 60;
                let viewport = state.viewport();
                state.client.did_scroll(state.document.snapshot(), viewport);
                state.frames_until_current("b_voltar", rep, 2, 1200);
            }

            // (d) abrir `/*` e `"` sem fechamento dentro do viewport e desfazer.
            if code && rep < 5 {
                for (name, fragment) in [("d_abrir_comentario", "/*"), ("d_abrir_string", "\"")] {
                    let line = state.first_line + 30;
                    let position = state.document.byte_of_line(line);
                    state.apply(position..position, fragment);
                    state.frames_until_current(name, rep, 2, 1200);
                    state.apply(position..position + fragment.len(), "");
                    state.frames_until_current(&format!("{name}_desfazer"), rep, 2, 1200);
                }
            }
        }
        let T6Run { client, edits, frames, frame_meta, .. } = state;
        drop(client);
        let correct = correct_spans_for(language, &original, &edits, &frames);
        for (index, frame) in frames.iter().enumerate() {
            let (total, stale, missing) = compare_frame(frame, &correct[index]);
            let (event, rep, number) = &frame_meta[index];
            frames_csv.row(format!(
                "{run},{},{doc},{event},{rep},{number},{},{total},{missing},{stale}",
                language.name(),
                frame.revision
            ));
        }
    }
}

fn main() {
    // SAFETY: antes de qualquer chamada ao Tree-sitter; funções da mesma família.
    unsafe {
        tree_sitter::set_allocator(Some(tree_sitter::Allocator {
            malloc: counting_malloc,
            calloc: counting_calloc,
            realloc: counting_realloc,
            free: counting_free,
        }));
    }
    set_current_thread_qos(QosClass::UserInteractive);
    match std::env::var("ORKA_VALIDATION_MODE").as_deref() {
        Ok("t1") => t1(),
        Ok("t2") => t2(),
        Ok("t4") => t4(),
        Ok("t5") => t5(),
        Ok("t5utf16") => t5_utf16(),
        Ok("t6") => t6(),
        Ok(other) => panic!("modo desconhecido: {other}"),
        Err(_) => println!("defina ORKA_VALIDATION_MODE (t1, t2, t4, t5, t5utf16, t6)"),
    }
}
