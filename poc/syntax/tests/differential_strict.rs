//! T7 — Correção estrita do incremental (validação final da PoC-4).
//!
//! Mesmo gerador, mesmas sementes e mesma redigitação de `differential.rs`, com
//! um oráculo **localizado**: fora da região de erro (nós ERROR/MISSING e seus
//! descendentes, das duas árvores, ampliada a linhas inteiras), a árvore
//! incremental e o parse do zero têm de ser idênticos, nó a nó, e o destaque
//! também. Cada divergência é registrada e classificada:
//!
//! - **E** (esperada): tudo o que diverge está dentro da região de erro, e as
//!   duas versões da camada contêm erro: recuperação de erro do Tree-sitter;
//! - **I** (indeterminada): dentro da região de erro, mas só uma das versões da
//!   camada contém erro; conta como D até ser explicada;
//! - **D** (efetiva): divergência fora da região de erro, ou falta de
//!   convergência quando o texto volta a ser válido.
//!
//! Nenhuma divergência é corrigida aqui. Com `ORKA_VALIDATION_OUT=<pasta>`, o
//! registro vai para `<pasta>/t7-divergencias.csv` e o resumo para
//! `<pasta>/t7-resumo.txt`.

use std::collections::BTreeSet;
use std::fmt::Write as _;
use std::sync::Mutex;

use poc_syntax::generator::{DeterministicRandom, generate_document, random_edit};
use poc_syntax::language::{LanguageId, Style};
use poc_syntax::syntax::{ParseOutcome, SyntaxState};
use poc_syntax::styles::StyleSpan;
use poc_syntax::text::{Document, Snapshot};

/// Um nó do dump estrutural.
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
struct Node {
    kind: String,
    start: usize,
    end: usize,
    error: bool,
}

/// Uma camada do dump: rótulo (linguagem + intervalo), se tem erro, e os nós
/// com a marca "dentro de erro" (o próprio nó ou um ancestral é ERROR/MISSING).
struct Layer {
    label: String,
    has_error: bool,
    nodes: Vec<(Node, bool)>,
}

fn parse_dump(dump: &str) -> Vec<Layer> {
    let mut layers: Vec<Layer> = Vec::new();
    // Pilha de (profundidade, dentro_de_erro) dos ancestrais.
    let mut stack: Vec<(usize, bool)> = Vec::new();
    for line in dump.lines() {
        if let Some(header) = line.strip_prefix("# ") {
            let has_error = header.ends_with("(com erro)");
            let label = header.trim_end_matches(" (com erro)").to_owned();
            layers.push(Layer { label, has_error, nodes: Vec::new() });
            stack.clear();
            continue;
        }
        let depth = line.len() - line.trim_start().len();
        let rest = line.trim_start();
        let (body, error) = if let Some(body) = rest.strip_suffix(" ERROR") {
            (body, true)
        } else if let Some(body) = rest.strip_suffix(" MISSING") {
            (body, true)
        } else {
            (rest, false)
        };
        // Tipos anônimos com espaço em branco (ex.: "\n") quebram a linha do
        // dump; os fragmentos são ignorados igualmente nas duas versões.
        let Some((kind, range)) = body.rsplit_once(' ') else { continue };
        let Some((start, end)) = range.split_once("..") else { continue };
        let (Ok(start), Ok(end)) = (start.parse::<usize>(), end.parse::<usize>()) else { continue };
        while stack.last().is_some_and(|(d, _)| *d >= depth) {
            stack.pop();
        }
        let inside = error || stack.last().is_some_and(|(_, inside)| *inside);
        stack.push((depth, inside));
        let node = Node {
            kind: kind.to_owned(),
            start,
            end,
            error,
        };
        if let Some(layer) = layers.last_mut() {
            layer.nodes.push((node, inside));
        }
    }
    layers
}

/// Intervalos de bytes "em erro" de uma camada (nós ERROR/MISSING), já
/// ampliados para linhas inteiras do texto.
fn error_regions(layer: &Layer, text: &str) -> Vec<(usize, usize)> {
    layer
        .nodes
        .iter()
        .filter(|(node, _)| node.error)
        .map(|(node, _)| widen_to_lines(text, node.start, node.end))
        .collect()
}

fn widen_to_lines(text: &str, start: usize, end: usize) -> (usize, usize) {
    let start = text[..start.min(text.len())].rfind('\n').map_or(0, |i| i + 1);
    let end = text[end.min(text.len())..].find('\n').map_or(text.len(), |i| end + i);
    (start, end)
}

fn inside_regions(regions: &[(usize, usize)], start: usize, end: usize) -> bool {
    regions.iter().any(|&(a, b)| start >= a && end <= b.max(a))
}

fn overlaps_regions(regions: &[(usize, usize)], start: usize, end: usize) -> bool {
    regions.iter().any(|&(a, b)| start < b.max(a + 1) && end.max(start + 1) > a)
}

fn style_at(spans: &[StyleSpan], byte: usize) -> Option<Style> {
    let index = spans.partition_point(|span| span.end <= byte);
    spans.get(index).filter(|span| span.start <= byte).map(|span| span.style)
}

#[derive(Default)]
struct Totals {
    comparisons: usize,
    comparisons_both_clean: usize,
    comparisons_with_any_error: usize,
    equal: usize,
    class_e: usize,
    class_i: usize,
    class_d: usize,
    converged_lines: usize,
}

static RECORDS: Mutex<Vec<String>> = Mutex::new(Vec::new());
static SUMMARY: Mutex<Vec<String>> = Mutex::new(Vec::new());

/// Compara e, se divergir, classifica e registra. Devolve a classe ("=" se igual).
fn compare(
    scenario: &str,
    language: LanguageId,
    step: usize,
    state: &mut SyntaxState,
    snapshot: &Snapshot,
    totals: &mut Totals,
) -> char {
    let text = snapshot.text();
    let mut fresh = SyntaxState::new(language);
    fresh.parse(snapshot);
    let (incremental_dump, fresh_dump) = (state.dump(), fresh.dump());
    totals.comparisons += 1;
    let any_error = state.any_error() || fresh.any_error();
    if any_error {
        totals.comparisons_with_any_error += 1;
    } else {
        totals.comparisons_both_clean += 1;
    }
    let whole = 0..snapshot.byte_len();
    let (inc_spans, fresh_spans) =
        (state.highlight(snapshot, whole.clone()), fresh.highlight(snapshot, whole));
    if incremental_dump == fresh_dump && inc_spans == fresh_spans {
        totals.equal += 1;
        return '=';
    }

    let (a, b) = (parse_dump(&incremental_dump), parse_dump(&fresh_dump));
    // Região de erro: união das duas árvores, todas as camadas.
    let mut regions: Vec<(usize, usize)> = Vec::new();
    for layer in a.iter().chain(&b) {
        regions.extend(error_regions(layer, &text));
    }
    let mut class = 'E';
    let mut notes = Vec::new();
    let mut divergent_range: Option<(usize, usize)> = None;
    let mut first_inc = String::new();
    let mut first_fresh = String::new();

    let labels_a: BTreeSet<&str> = a.iter().map(|l| l.label.as_str()).collect();
    let labels_b: BTreeSet<&str> = b.iter().map(|l| l.label.as_str()).collect();
    if labels_a != labels_b {
        // Camadas diferentes: um trecho injetado existe só numa das versões.
        for label in labels_a.symmetric_difference(&labels_b) {
            let inside = label
                .rsplit_once(' ')
                .and_then(|(_, r)| r.split_once(".."))
                .map(|(s, e)| (s.parse::<usize>().unwrap(), e.parse::<usize>().unwrap()))
                .is_some_and(|(s, e)| inside_regions(&regions, s, e));
            if !inside {
                class = 'D';
            }
            notes.push(format!("camada só numa versão: {label}"));
        }
    }
    for layer_a in &a {
        let Some(layer_b) = b.iter().find(|l| l.label == layer_a.label) else { continue };
        let clean = |layer: &Layer| -> BTreeSet<Node> {
            layer
                .nodes
                .iter()
                .filter(|(node, inside)| !inside && !overlaps_regions(&regions, node.start, node.end))
                .map(|(node, _)| node.clone())
                .collect()
        };
        let all = |layer: &Layer| -> BTreeSet<Node> {
            layer.nodes.iter().map(|(node, _)| node.clone()).collect()
        };
        let (all_a, all_b) = (all(layer_a), all(layer_b));
        if all_a == all_b && layer_a.has_error == layer_b.has_error {
            continue;
        }
        let diff: Vec<&Node> = all_a.symmetric_difference(&all_b).collect();
        if let Some(first) = diff.first() {
            let range = diff.iter().fold((first.start, first.end), |(s, e), n| (s.min(n.start), e.max(n.end)));
            divergent_range = Some(match divergent_range {
                Some((s, e)) => (s.min(range.0), e.max(range.1)),
                None => range,
            });
            if first_inc.is_empty() {
                first_inc = all_a.difference(&all_b).next().map(|n| format!("{} {}..{}", n.kind, n.start, n.end)).unwrap_or_default();
                first_fresh = all_b.difference(&all_a).next().map(|n| format!("{} {}..{}", n.kind, n.start, n.end)).unwrap_or_default();
            }
        }
        let (clean_a, clean_b) = (clean(layer_a), clean(layer_b));
        if clean_a != clean_b {
            class = 'D';
            let outside = clean_a.symmetric_difference(&clean_b).next().unwrap();
            notes.push(format!(
                "{}: nó fora da região de erro diverge: {} {}..{}",
                layer_a.label, outside.kind, outside.start, outside.end
            ));
        } else if class != 'D' && layer_a.has_error != layer_b.has_error {
            class = 'I';
            notes.push(format!(
                "{}: erro só na versão {}",
                layer_a.label,
                if layer_a.has_error { "incremental" } else { "do zero" }
            ));
        }
    }

    // Destaque: bytes com estilo diferente e distância até a região de erro.
    let mut divergent_bytes = 0usize;
    let mut outside_bytes = 0usize;
    let mut max_distance = 0usize;
    let mut categories = BTreeSet::new();
    let span_bounds = |spans: &[StyleSpan]| -> Vec<usize> {
        spans.iter().flat_map(|s| [s.start, s.end]).collect()
    };
    let mut cuts: Vec<usize> = span_bounds(&inc_spans);
    cuts.extend(span_bounds(&fresh_spans));
    cuts.push(0);
    cuts.push(snapshot.byte_len());
    cuts.sort_unstable();
    cuts.dedup();
    for window in cuts.windows(2) {
        let (start, end) = (window[0], window[1]);
        let (x, y) = (style_at(&inc_spans, start), style_at(&fresh_spans, start));
        if x != y {
            divergent_bytes += end - start;
            categories.insert(format!("{x:?}->{y:?}"));
            if !inside_regions(&regions, start, end) {
                outside_bytes += end - start;
                let distance = regions
                    .iter()
                    .map(|&(a, b)| if end <= a { a - end } else { start.saturating_sub(b) })
                    .min()
                    .unwrap_or(usize::MAX);
                max_distance = max_distance.max(distance);
            }
        }
    }
    if outside_bytes > 0 {
        class = 'D';
        notes.push(format!("{outside_bytes} bytes de destaque divergentes fora da região de erro"));
    }
    match class {
        'E' => totals.class_e += 1,
        'I' => totals.class_i += 1,
        _ => totals.class_d += 1,
    }
    let (range_start, range_end) = divergent_range.unwrap_or((0, 0));
    let line_of = |byte: usize| text[..byte.min(text.len())].matches('\n').count() + 1;
    let mut record = String::new();
    let _ = write!(
        record,
        "{scenario},{},{step},{range_start},{range_end},{},{},{},{},{divergent_bytes},{outside_bytes},{},{class},\"{}\"",
        language.name(),
        line_of(range_start),
        line_of(range_end),
        first_inc.replace(',', ";"),
        first_fresh.replace(',', ";"),
        if outside_bytes > 0 { max_distance.to_string() } else { "0".into() },
        format!("{} | categorias: {}", notes.join("; "), categories.into_iter().collect::<Vec<_>>().join(" ")).replace('"', "'")
    );
    RECORDS.lock().unwrap().push(record);
    class
}

/// Edições aleatórias, como em `differential.rs` (mesma sequência de sorteios).
fn run_random(language: LanguageId, seed: u64, edits: usize) -> Totals {
    let mut mirror = generate_document(language, 48 * 1024);
    let mut document = Document::new(&mirror);
    let mut random = DeterministicRandom::new(seed);
    let mut state = SyntaxState::new(language);
    state.parse(&document.snapshot());
    let mut totals = Totals::default();
    let mut parsed;
    let scenario = format!("aleatorio-semente-{seed}");
    for step in 0..edits {
        let (range, text) = random_edit(&mut random, &mirror, language);
        mirror.replace_range(range.clone(), &text);
        let edit = document.replace(range, &text);
        state.edit(&edit);
        parsed = false;
        if random.chance(75) {
            let snapshot = document.snapshot();
            let cancel_now = random.chance(20);
            let limit = if cancel_now { random.below(4) } else { 0 };
            if cancel_now {
                let mut calls = 0;
                let mut cancel = || {
                    calls += 1;
                    calls > limit
                };
                let _ = matches!(state.parse_cancellable(&snapshot, &mut cancel), ParseOutcome::Cancelled);
            }
            state.parse(&snapshot);
            parsed = true;
        }
        if step % 10 == 9 || step + 1 == edits {
            let snapshot = document.snapshot();
            if !parsed {
                state.parse(&snapshot);
            }
            compare(&scenario, language, step, &mut state, &snapshot, &mut totals);
        }
    }
    totals
}

/// Redigitação tecla a tecla (como `run_typing` de `differential.rs`), com a
/// exigência de convergência ao fim de cada linha.
fn run_typing(language: LanguageId) -> Totals {
    let mut mirror = generate_document(language, 32 * 1024);
    let mut document = Document::new(&mirror);
    let mut random = DeterministicRandom::new(42);
    let mut state = SyntaxState::new(language);
    state.parse(&document.snapshot());
    let mut totals = Totals::default();
    let lines = if cfg!(debug_assertions) { 6 } else { 40 };
    let mut step = 0usize;
    for _ in 0..lines {
        let line = random.below(document.line_len().saturating_sub(1));
        let start = document.byte_of_line(line);
        let end = document.byte_of_line(line + 1) - 1;
        let original = mirror[start..end].to_owned();
        if original.trim().is_empty() {
            continue;
        }
        mirror.replace_range(start..end, "");
        state.edit(&document.replace(start..end, ""));
        state.parse(&document.snapshot());
        let mut cursor = start;
        for character in original.chars() {
            let mut buffer = [0u8; 4];
            let typed = character.encode_utf8(&mut buffer);
            mirror.insert_str(cursor, typed);
            state.edit(&document.replace(cursor..cursor, typed));
            cursor += typed.len();
            let snapshot = document.snapshot();
            state.parse(&snapshot);
            compare("digitacao", language, step, &mut state, &snapshot, &mut totals);
            step += 1;
        }
        // Convergência: texto de volta ao original, sem erro no parse do zero.
        let snapshot = document.snapshot();
        let mut fresh = SyntaxState::new(language);
        fresh.parse(&snapshot);
        if !fresh.any_error() {
            if state.dump() == fresh.dump() {
                totals.converged_lines += 1;
            } else {
                totals.class_d += 1;
                RECORDS.lock().unwrap().push(format!(
                    "digitacao,{},{step},0,0,0,0,,,0,0,0,D,\"não convergiu depois de redigitar {:?}\"",
                    language.name(),
                    original.replace('"', "'")
                ));
            }
        }
    }
    totals
}

fn report(language: LanguageId, label: &str, totals: &Totals) {
    let line = format!(
        "[T7] {} {label}: {} comparações ({} com as duas árvores sem erro, {} com erro em alguma), \
         {} iguais, E={}, I={}, D={}, linhas convergidas={}",
        language.name(),
        totals.comparisons,
        totals.comparisons_both_clean,
        totals.comparisons_with_any_error,
        totals.equal,
        totals.class_e,
        totals.class_i,
        totals.class_d,
        totals.converged_lines
    );
    eprintln!("{line}");
    SUMMARY.lock().unwrap().push(line);
}

fn write_outputs() {
    let Some(out) = std::env::var_os("ORKA_VALIDATION_OUT") else { return };
    let out = std::path::PathBuf::from(out);
    std::fs::create_dir_all(&out).unwrap();
    let mut csv = String::from(
        "cenario,linguagem,passo,inicio_byte,fim_byte,linha_inicio,linha_fim,primeiro_no_incremental,primeiro_no_do_zero,bytes_destaque_divergentes,bytes_fora_da_regiao,distancia_max_fora,classe,observacoes\n",
    );
    let mut records = RECORDS.lock().unwrap().clone();
    records.sort();
    for record in records {
        csv.push_str(&record);
        csv.push('\n');
    }
    std::fs::write(out.join("t7-divergencias.csv"), csv).unwrap();
    let mut summary = SUMMARY.lock().unwrap().clone();
    summary.sort();
    std::fs::write(out.join("t7-resumo.txt"), summary.join("\n") + "\n").unwrap();
}

#[test]
fn t7_strict_oracle_all_languages() {
    let edits = if cfg!(debug_assertions) { 300 } else { 1500 };
    let mut any_d = false;
    for language in LanguageId::ALL_HOSTS {
        for seed in 1..=3 {
            let totals = run_random(language, seed, edits);
            report(language, &format!("aleatório semente {seed}"), &totals);
            any_d |= totals.class_d > 0;
        }
        let totals = run_typing(language);
        report(language, "digitação", &totals);
        any_d |= totals.class_d > 0;
    }
    write_outputs();
    // Classe I conta como D até ser explicada, mas o teste só falha em D: as I
    // vão para análise manual no relatório.
    assert!(!any_d, "divergência efetiva (D) encontrada: ver t7-divergencias.csv");
}

#[test]
fn t7_oracle_detects_a_shifted_node() {
    // Autoteste do oráculo: um nó deslocado fora de qualquer erro tem de virar D.
    let dump_a = "# rust\nsource_file 0..20\n function_item 0..10\n function_item 10..20\n";
    let dump_b = "# rust\nsource_file 0..20\n function_item 0..10\n function_item 11..20\n";
    let (a, b) = (parse_dump(dump_a), parse_dump(dump_b));
    let text = "fn a() {}\nfn b() {}\n";
    let regions: Vec<_> = a.iter().chain(&b).flat_map(|l| error_regions(l, text)).collect();
    assert!(regions.is_empty());
    let clean = |l: &Layer| -> BTreeSet<Node> { l.nodes.iter().filter(|(_, i)| !i).map(|(n, _)| n.clone()).collect() };
    assert_ne!(clean(&a[0]), clean(&b[0]));
    // E um nó dentro de ERROR fica marcado como "dentro de erro".
    let dump_c = "# rust (com erro)\nsource_file 0..20\n ERROR 0..10 ERROR\n  identifier 1..3\n function_item 10..20\n";
    let c = parse_dump(dump_c);
    assert!(c[0].nodes.iter().find(|(n, _)| n.kind == "identifier").unwrap().1);
    assert!(!c[0].nodes.iter().find(|(n, _)| n.kind == "function_item").unwrap().1);
}
