//! Regras de exclusão do projeto (ADR 0007, parte 2, etapa E1): leitura dos `.gitignore`
//! da árvore, mecanismo de regras próprio, sensibilidade a maiúsculas pelo volume e
//! classificação de cada item.
//!
//! - **Q1, fontes:** só os `.gitignore` dentro da árvore do projeto, aplicados também sem
//!   repositório Git. Configuração global, `.git/info/exclude` e `gitdir:` ficam fora. O
//!   Git nunca é executado.
//! - **Q1, entrada não confiável:** o arquivo é aberto a partir do descritor da pasta, sem
//!   seguir links e sem bloquear; só arquivo regular; acima de [`MAX_FILE_BYTES`] ou de
//!   [`MAX_PATTERNS`], o arquivo inteiro é desconsiderado (nunca aplicado pela metade) e
//!   fica registrado como problema (o índice ficará incompleto, Q11).
//! - **Q2:** mecanismo próprio ([`glob`]), em bytes, sem retrocesso; geração das regras.
//! - **Q3:** a dobra de maiúsculas acompanha o volume ([`case_sensitivity`]); o
//!   `core.ignoreCase` do Git nunca é lido.
//! - **Q5:** a classificação separa o que é esmaecido no explorador do que fica fora do
//!   índice, e os ocultados pelo Puga (`.git`, `.DS_Store`, D4) passam a ser definidos
//!   aqui.
//!
//! Semântica do Git reproduzida (conferida contra `git check-ignore --no-index`):
//! - linha a linha; BOM UTF-8 ignorado só no começo do arquivo; um `\r` no fim da linha
//!   é retirado; depois, os espaços do fim (não as tabulações), salvo o escapado por `\`;
//! - linha vazia ou começando com `#` não é padrão; `\#` e `\!` são literais;
//! - `!` no começo nega; um `/` no fim restringe a pastas; um `/` no começo ou no meio
//!   ancora o padrão na pasta do `.gitignore`; sem `/`, o padrão vale para o nome em
//!   qualquer nível abaixo;
//! - o `.gitignore` mais fundo vence; dentro de um arquivo, vence o último padrão;
//! - uma pasta excluída exclui tudo abaixo dela: a negação não traz de volta, e os
//!   `.gitignore` de dentro dela não contam.

pub mod glob;

use std::collections::HashMap;
use std::io::{self, Read};
use std::os::fd::OwnedFd;

use super::os;
pub use super::os::EntryKind;
pub use glob::Fold;
use glob::Glob;

/// Nome do arquivo de regras.
pub const RULE_FILE: &[u8] = b".gitignore";
/// Tamanho máximo de um `.gitignore` (provisório, ADR 0007, seção 10).
pub const MAX_FILE_BYTES: usize = 256 * 1024;
/// Padrões por `.gitignore` (provisório, ADR 0007, seção 10).
pub const MAX_PATTERNS: usize = 10_000;
/// Ocultados pelo Puga (D4): fora da navegação normal e nunca indexados (Q5). A pasta
/// `.git` oculta também tudo o que está dentro dela.
pub const HIDDEN_BY_PUGA: [&[u8]; 2] = [b".git", b".DS_Store"];

/// O nome é um dos ocultados pelo Puga.
pub fn is_hidden_by_puga(name: &[u8]) -> bool {
    HIDDEN_BY_PUGA.contains(&name)
}

/// Um padrão de um `.gitignore`.
#[derive(Clone, Debug, PartialEq, Eq)]
struct Pattern {
    /// Linha (a partir de 1).
    line: u32,
    /// Texto da linha depois do corte dos espaços, como o Git mostra (com `!`).
    text: Vec<u8>,
    negative: bool,
    dir_only: bool,
    /// Sem `/` (fora o do fim): vale para o nome, em qualquer nível.
    basename: bool,
    glob: Glob,
}

/// Um `.gitignore` lido e analisado.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RuleFile {
    patterns: Vec<Pattern>,
}

impl RuleFile {
    pub fn len(&self) -> usize {
        self.patterns.len()
    }
    pub fn is_empty(&self) -> bool {
        self.patterns.is_empty()
    }
}

/// Por que um `.gitignore` foi desconsiderado inteiro (Q1). Torna o índice incompleto.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Rejection {
    /// Maior que [`MAX_FILE_BYTES`].
    TooLarge,
    /// Mais de [`MAX_PATTERNS`] padrões.
    TooManyPatterns,
}

/// Analisa o conteúdo de um `.gitignore`.
pub fn parse(bytes: &[u8]) -> Result<RuleFile, Rejection> {
    if bytes.len() > MAX_FILE_BYTES {
        return Err(Rejection::TooLarge);
    }
    let body = bytes.strip_prefix(b"\xef\xbb\xbf").unwrap_or(bytes);
    let mut patterns = Vec::new();
    for (i, raw) in body.split(|&b| b == b'\n').enumerate() {
        // O Git trabalha com cadeias C: um byte zero termina a linha.
        let raw = raw.iter().position(|&b| b == 0).map_or(raw, |z| &raw[..z]);
        let raw = raw.strip_suffix(b"\r").unwrap_or(raw);
        if raw.is_empty() || raw[0] == b'#' {
            continue;
        }
        let text = trim_trailing_spaces(raw);
        if text.is_empty() {
            continue;
        }
        if patterns.len() == MAX_PATTERNS {
            return Err(Rejection::TooManyPatterns);
        }
        patterns.push(pattern(text, (i + 1) as u32));
    }
    Ok(RuleFile { patterns })
}

/// Espaços do fim, como o `trim_trailing_spaces` do Git: um espaço escapado fica, e uma
/// linha que termina em `\` fica inteira.
fn trim_trailing_spaces(s: &[u8]) -> &[u8] {
    let mut last_space: Option<usize> = None;
    let mut i = 0;
    while i < s.len() {
        match s[i] {
            b' ' => {
                if last_space.is_none() {
                    last_space = Some(i);
                }
            }
            b'\\' => {
                i += 1;
                if i >= s.len() {
                    return s;
                }
                last_space = None;
            }
            _ => last_space = None,
        }
        i += 1;
    }
    match last_space {
        Some(p) => &s[..p],
        None => s,
    }
}

fn pattern(text: &[u8], line: u32) -> Pattern {
    let mut p = text;
    let negative = p.first() == Some(&b'!');
    if negative {
        p = &p[1..];
    }
    let dir_only = p.last() == Some(&b'/');
    if dir_only {
        p = &p[..p.len() - 1];
    }
    let basename = !p.contains(&b'/');
    // Padrão ancorado: o `/` do começo só marca a âncora.
    let body = if !basename && p.first() == Some(&b'/') { &p[1..] } else { p };
    Pattern { line, text: text.to_vec(), negative, dir_only, basename, glob: Glob::new(body) }
}

/// Resultado da leitura do `.gitignore` de uma pasta.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum ReadOutcome {
    /// Não há `.gitignore`.
    Absent,
    /// Lido e analisado.
    Rules(RuleFile),
    /// Desconsiderado por limite (Q1).
    Rejected(Rejection),
    /// Não é arquivo regular (link simbólico, pasta, FIFO…): não é seguido nem lido, como
    /// no Git atual. Não é falha.
    NotRegular,
    /// Erro de leitura (`errno`): as regras dessa pasta são desconhecidas.
    Unreadable(i32),
}

/// Lê o `.gitignore` da pasta aberta (Q1): `openat` com `O_NOFOLLOW | O_NONBLOCK`, só
/// arquivo regular, no máximo [`MAX_FILE_BYTES`] + 1 bytes lidos.
pub fn read_rule_file(dir: &OwnedFd) -> ReadOutcome {
    let fd = match os::open_at(dir, RULE_FILE, os::O_RDONLY | os::O_NOFOLLOW | os::O_NONBLOCK | os::O_CLOEXEC) {
        Ok(fd) => fd,
        Err(e) => {
            return match e.raw_os_error() {
                Some(os::ENOENT) | Some(os::ENOTDIR) => ReadOutcome::Absent,
                Some(os::ELOOP) => ReadOutcome::NotRegular,
                Some(code) => ReadOutcome::Unreadable(code),
                None => ReadOutcome::Unreadable(os::EIO),
            };
        }
    };
    match os::fstat_kind(&fd) {
        Ok(EntryKind::File) => {}
        Ok(_) => return ReadOutcome::NotRegular,
        Err(e) => return ReadOutcome::Unreadable(e.raw_os_error().unwrap_or(os::EIO)),
    }
    let mut bytes = Vec::new();
    let file = std::fs::File::from(fd);
    if let Err(e) = file.take(MAX_FILE_BYTES as u64 + 1).read_to_end(&mut bytes) {
        return ReadOutcome::Unreadable(e.raw_os_error().unwrap_or(os::EIO));
    }
    match parse(&bytes) {
        Ok(rules) => ReadOutcome::Rules(rules),
        Err(r) => ReadOutcome::Rejected(r),
    }
}

/// Sensibilidade a maiúsculas do volume (Q3).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum CaseSensitivity {
    Sensitive,
    Insensitive,
    /// As duas consultas falharam: compara sem diferenciar maiúsculas (o padrão do macOS)
    /// e o índice fica incompleto, com o motivo.
    Unknown,
}

impl CaseSensitivity {
    pub fn fold(self) -> Fold {
        match self {
            CaseSensitivity::Sensitive => Fold::Sensitive,
            CaseSensitivity::Insensitive | CaseSensitivity::Unknown => Fold::Insensitive,
        }
    }
}

/// Consulta a característica real do volume do descritor: `fpathconf(_PC_CASE_SENSITIVE)`
/// e, se falhar, a capacidade `VOL_CAP_FMT_CASE_SENSITIVE` por `fgetattrlist`.
pub fn case_sensitivity(fd: &OwnedFd) -> CaseSensitivity {
    case_sensitivity_from(os::pathconf_case_sensitive(fd), || os::volume_case_sensitive(fd))
}

/// A decisão de [`case_sensitivity`], separada das consultas (para simular falhas).
pub fn case_sensitivity_from(primary: io::Result<bool>, fallback: impl FnOnce() -> io::Result<bool>) -> CaseSensitivity {
    match primary.or_else(|_| fallback()) {
        Ok(true) => CaseSensitivity::Sensitive,
        Ok(false) => CaseSensitivity::Insensitive,
        Err(_) => CaseSensitivity::Unknown,
    }
}

/// Sensibilidade por volume dentro do projeto (Q3), pelo identificador do dispositivo.
/// Esquecida inteira quando um volume é remontado (identidade da T6).
///
/// Quando as duas consultas falham num volume, a classificação compara sem diferenciar
/// maiúsculas, mas isso **não é apresentado como certo**: o volume fica registrado como
/// de sensibilidade desconhecida ([`VolumeCases::has_unknown`]), e o índice que usar
/// essas regras fica incompleto, com o motivo [`IncompleteReason::UnknownCaseSensitivity`]
/// (ADR 0007, Q3 e Q11).
#[derive(Debug, Default)]
pub struct VolumeCases {
    by_device: HashMap<i32, CaseSensitivity>,
    /// Consulta desconhecida num descritor sem identificador de dispositivo.
    unknown_without_device: bool,
}

/// Motivo de incompletude vindo das regras de exclusão (ADR 0007, Q11).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum IncompleteReason {
    /// Sensibilidade do volume desconhecida (Q3).
    UnknownCaseSensitivity,
}

impl VolumeCases {
    pub fn new() -> VolumeCases {
        VolumeCases::default()
    }
    /// Sensibilidade do volume da pasta aberta, consultada uma vez por volume.
    pub fn for_dir(&mut self, dir: &OwnedFd) -> CaseSensitivity {
        self.for_dir_with(dir, case_sensitivity)
    }
    /// Como [`VolumeCases::for_dir`], com a consulta dada (para simular falhas).
    pub fn for_dir_with(&mut self, dir: &OwnedFd, query: impl FnOnce(&OwnedFd) -> CaseSensitivity) -> CaseSensitivity {
        let case = match os::device_id(dir) {
            Ok(dev) => *self.by_device.entry(dev).or_insert_with(|| query(dir)),
            Err(_) => query(dir),
        };
        if case == CaseSensitivity::Unknown {
            self.unknown_without_device |= os::device_id(dir).is_err();
        }
        case
    }
    /// Algum volume consultado ficou com sensibilidade desconhecida.
    pub fn has_unknown(&self) -> bool {
        self.unknown_without_device || self.by_device.values().any(|c| *c == CaseSensitivity::Unknown)
    }
    /// Motivos de incompletude (Q11) vindos da sensibilidade dos volumes.
    pub fn incomplete_reasons(&self) -> Vec<IncompleteReason> {
        if self.has_unknown() { vec![IncompleteReason::UnknownCaseSensitivity] } else { Vec::new() }
    }
    /// Registra a sensibilidade de um volume consultada fora daqui (na listagem).
    pub fn record(&mut self, device: i32, case: CaseSensitivity) {
        self.by_device.insert(device, case);
    }
    pub fn forget_all(&mut self) {
        self.by_device.clear();
        self.unknown_without_device = false;
    }
}

/// Regra que decidiu a classificação: o `.gitignore` (pela pasta, relativa à raiz), a
/// linha e o texto do padrão.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RuleRef {
    pub dir: Vec<Vec<u8>>,
    pub line: u32,
    pub text: Vec<u8>,
}

/// Resultado das regras para um item, sem os ocultados pelo Puga.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum RuleMatch {
    /// Nenhum padrão casou.
    None,
    /// Excluído pela regra. `inherited`: a regra excluiu uma pasta acima.
    Excluded { rule: RuleRef, inherited: bool },
    /// Um padrão de negação casou por último: incluído.
    Negated(RuleRef),
}

/// Classificação de um item (Q5).
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Classification {
    /// Normal: sem marca no explorador; indexado.
    Normal,
    /// Incluído por uma negação: sem marca; indexado.
    Included(RuleRef),
    /// Excluído por regra: esmaecido no explorador; fora do índice.
    Excluded { rule: RuleRef, inherited: bool },
    /// Ocultado pelo Puga (D4): fora da navegação normal; nunca indexado.
    HiddenByPuga,
}

impl Classification {
    /// Esmaecido no explorador (exclusão visual).
    pub fn is_dimmed(&self) -> bool {
        matches!(self, Classification::Excluded { .. })
    }
    /// Entra no índice (exclusão de indexação).
    pub fn is_indexed(&self) -> bool {
        matches!(self, Classification::Normal | Classification::Included(_))
    }
}

/// Problema com o `.gitignore` de uma pasta: as regras dela são desconhecidas.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RuleProblem {
    Rejected(Rejection),
    Unreadable(i32),
}

/// As regras do projeto: os `.gitignore` conhecidos, por pasta (componentes relativos à
/// raiz, em bytes), e a geração (Q2).
#[derive(Debug, Default)]
pub struct IgnoreRules {
    files: HashMap<Vec<Vec<u8>>, RuleFile>,
    problems: HashMap<Vec<Vec<u8>>, RuleProblem>,
    generation: u64,
}

impl IgnoreRules {
    pub fn new() -> IgnoreRules {
        IgnoreRules::default()
    }

    /// Geração das regras: muda a cada alteração efetiva. Resultados calculados com uma
    /// geração antiga devem ser descartados.
    pub fn generation(&self) -> u64 {
        self.generation
    }

    /// Registra o resultado da leitura do `.gitignore` da pasta `dir`. Devolve se algo
    /// mudou (e a geração avançou).
    pub fn set(&mut self, dir: &[Vec<u8>], outcome: ReadOutcome) -> bool {
        let (rules, problem) = match outcome {
            ReadOutcome::Absent | ReadOutcome::NotRegular => (None, None),
            ReadOutcome::Rules(r) if r.is_empty() => (None, None),
            ReadOutcome::Rules(r) => (Some(r), None),
            ReadOutcome::Rejected(r) => (None, Some(RuleProblem::Rejected(r))),
            ReadOutcome::Unreadable(e) => (None, Some(RuleProblem::Unreadable(e))),
        };
        let changed = self.files.get(dir) != rules.as_ref() || self.problems.get(dir) != problem.as_ref();
        if changed {
            match rules {
                Some(r) => self.files.insert(dir.to_vec(), r),
                None => self.files.remove(dir),
            };
            match problem {
                Some(p) => self.problems.insert(dir.to_vec(), p),
                None => self.problems.remove(dir),
            };
            self.generation += 1;
        }
        changed
    }

    /// Esquece as regras de `dir` e de todas as pastas abaixo dela (pasta removida ou
    /// que passou a ser excluída). Devolve se algo mudou.
    pub fn remove_subtree(&mut self, dir: &[Vec<u8>]) -> bool {
        let before = self.files.len() + self.problems.len();
        self.files.retain(|k, _| !k.starts_with(dir));
        self.problems.retain(|k, _| !k.starts_with(dir));
        let changed = self.files.len() + self.problems.len() != before;
        if changed {
            self.generation += 1;
        }
        changed
    }

    /// Pastas cujo `.gitignore` foi desconsiderado ou não pôde ser lido.
    pub fn problems(&self) -> impl Iterator<Item = (&[Vec<u8>], RuleProblem)> {
        self.problems.iter().map(|(k, v)| (k.as_slice(), *v))
    }

    /// Classificação de um item pelo caminho relativo à raiz (componentes em bytes) e
    /// pelo tipo, sem seguir links. `fold`: sensibilidade do volume do item (Q3).
    pub fn classify(&self, path: &[Vec<u8>], kind: EntryKind, fold: Fold) -> Classification {
        if path.iter().any(|c| is_hidden_by_puga(c)) {
            return Classification::HiddenByPuga;
        }
        match self.match_rules(path, kind, fold) {
            RuleMatch::None => Classification::Normal,
            RuleMatch::Negated(r) => Classification::Included(r),
            RuleMatch::Excluded { rule, inherited } => Classification::Excluded { rule, inherited },
        }
    }

    /// Só as regras, como o `git check-ignore --no-index`: cada pasta acima é conferida
    /// primeiro (a primeira excluída decide tudo abaixo), depois o próprio item.
    pub fn match_rules(&self, path: &[Vec<u8>], kind: EntryKind, fold: Fold) -> RuleMatch {
        for i in 0..path.len() {
            let last = i + 1 == path.len();
            let kind_i = if last { kind } else { EntryKind::Directory };
            match self.last_match(path, i, kind_i, fold) {
                Some(p) if !p.1.negative => {
                    return RuleMatch::Excluded { rule: rule_ref(&path[..p.0], p.1), inherited: !last };
                }
                Some(p) if last => return RuleMatch::Negated(rule_ref(&path[..p.0], p.1)),
                _ => {}
            }
        }
        RuleMatch::None
    }

    /// Último padrão que casa com `path[..=i]`: `.gitignore` mais fundo primeiro e, em
    /// cada um, do último padrão para o primeiro. Devolve a profundidade da pasta do
    /// arquivo e o padrão.
    fn last_match(&self, path: &[Vec<u8>], i: usize, kind: EntryKind, fold: Fold) -> Option<(usize, &Pattern)> {
        let name = &path[i];
        for depth in (0..=i).rev() {
            let Some(file) = self.files.get(&path[..depth]) else { continue };
            let mut relative: Option<Vec<u8>> = None;
            for p in file.patterns.iter().rev() {
                if p.dir_only && kind != EntryKind::Directory {
                    continue;
                }
                let hit = if p.basename {
                    p.glob.matches(name, fold)
                } else {
                    let rel = relative.get_or_insert_with(|| path[depth..=i].join(&b'/'));
                    p.glob.matches(rel, fold)
                };
                if hit {
                    return Some((depth, p));
                }
            }
        }
        None
    }
}

fn rule_ref(dir: &[Vec<u8>], p: &Pattern) -> RuleRef {
    RuleRef { dir: dir.to_vec(), line: p.line, text: p.text.clone() }
}
