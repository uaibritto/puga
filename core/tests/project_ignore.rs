//! Bloco 8, parte 2, E1 (ADR 0007, Q1–Q5): regras de exclusão no núcleo.
//!
//! - **Tabela fixa** (roda sem o Git): sintaxe, precedência, negação, pastas, âncoras e
//!   peculiaridades do Git, com o resultado esperado escrito à mão. A mesma tabela é
//!   conferida contra o Git na bateria de fidelidade.
//! - **Fidelidade (Q3):** árvores reais em disco comparadas, caminho a caminho, com
//!   `git check-ignore --no-index -v --non-matching`, executado **só aqui**: veredito,
//!   arquivo e linha da regra e texto do padrão. Inclui arquivos rastreados (`git add -f`)
//!   e a divergência registrada em relação ao `check-ignore` comum (Q4). O Git roda
//!   isolado: sem configuração do sistema, global ou do usuário, `core.excludesFile`
//!   neutro, `.git/info/exclude` vazio, `core.precomposeUnicode` desligado (comparação
//!   em bytes) e `core.ignoreCase` fixado com o valor **real** do volume.
//! - **Maiúsculas (Q3):** volume interno e imagem APFS que diferencia maiúsculas (criada
//!   com `hdiutil`, sem `sudo`); a falha das consultas é simulada; mudar o
//!   `core.ignoreCase` do repositório não muda nada.
//! - **Leitura (Q1):** limites, link simbólico, FIFO (sem bloquear), pasta, arquivo
//!   ilegível.
//! - **Robustez (Q2):** padrões patológicos em tempo linear.

mod common;

use std::collections::BTreeMap;
use std::fs;
use std::io::Write;
use std::os::fd::OwnedFd;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::{PermissionsExt, symlink};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::Instant;

use common::TempDir;
use orka_core::project::ignore::{
    self, CaseSensitivity, Classification, EntryKind, Fold, IgnoreRules, IncompleteReason, MAX_FILE_BYTES, MAX_PATTERNS, ReadOutcome, Rejection, RuleMatch, RuleProblem, VolumeCases,
};

// ---------------------------------------------------------------------------------------
// Utilidades
// ---------------------------------------------------------------------------------------

fn comps(path: &str) -> Vec<Vec<u8>> {
    if path.is_empty() { Vec::new() } else { path.split('/').map(|c| c.as_bytes().to_vec()).collect() }
}

fn dir_fd(p: &Path) -> OwnedFd {
    fs::File::open(p).unwrap().into()
}

/// Cria a árvore descrita: `.gitignore` por pasta e entradas (`d` pasta, `f` arquivo,
/// `l` link simbólico para `.`). Devolve os nomes que não puderam ser criados (colisão
/// de maiúsculas ou de normalização no volume).
fn build(root: &Path, ignores: &[(&str, &[u8])], entries: &[(&str, char)]) {
    for (dir, content) in ignores {
        let d = root.join(dir);
        fs::create_dir_all(&d).unwrap();
        fs::write(d.join(".gitignore"), content).unwrap();
    }
    for (path, kind) in entries {
        let p = root.join(path);
        if let Some(parent) = p.parent() {
            fs::create_dir_all(parent).unwrap();
        }
        if p.symlink_metadata().is_ok() {
            continue;
        }
        match kind {
            'd' => fs::create_dir_all(&p).unwrap(),
            'f' => fs::write(&p, b"").unwrap(),
            'l' => symlink(".", &p).unwrap(),
            _ => unreachable!(),
        }
    }
}

/// Lê todos os `.gitignore` da árvore com o leitor do núcleo (descritor da pasta).
fn load_rules(root: &Path) -> IgnoreRules {
    let mut rules = IgnoreRules::new();
    let mut stack = vec![(root.to_path_buf(), Vec::<Vec<u8>>::new())];
    while let Some((dir, c)) = stack.pop() {
        rules.set(&c, ignore::read_rule_file(&dir_fd(&dir)));
        for e in fs::read_dir(&dir).unwrap() {
            let e = e.unwrap();
            let name = e.file_name().as_bytes().to_vec();
            if name == b".git" {
                continue;
            }
            if e.file_type().unwrap().is_dir() {
                let mut cc = c.clone();
                cc.push(name);
                stack.push((e.path(), cc));
            }
        }
    }
    rules
}

/// Todos os itens da árvore (menos `.git`), com o tipo real sem seguir links.
fn walk(root: &Path) -> Vec<(Vec<Vec<u8>>, EntryKind)> {
    let mut out = Vec::new();
    let mut stack = vec![(root.to_path_buf(), Vec::<Vec<u8>>::new())];
    while let Some((dir, c)) = stack.pop() {
        for e in fs::read_dir(&dir).unwrap() {
            let e = e.unwrap();
            let name = e.file_name().as_bytes().to_vec();
            if name == b".git" {
                continue;
            }
            let ft = e.file_type().unwrap();
            let kind = if ft.is_symlink() {
                EntryKind::Symlink
            } else if ft.is_dir() {
                EntryKind::Directory
            } else {
                EntryKind::File
            };
            let mut cc = c.clone();
            cc.push(name);
            if kind == EntryKind::Directory {
                stack.push((e.path(), cc.clone()));
            }
            out.push((cc, kind));
        }
    }
    out.sort();
    out
}

/// O que o Git informa: (arquivo de regras, linha, padrão), vazio quando nada casa.
type Verdict = (Vec<u8>, Vec<u8>, Vec<u8>);

fn ours(m: &RuleMatch) -> Verdict {
    let r = match m {
        RuleMatch::None => return (Vec::new(), Vec::new(), Vec::new()),
        RuleMatch::Excluded { rule, .. } | RuleMatch::Negated(rule) => rule,
    };
    let mut src = Vec::new();
    for c in &r.dir {
        src.extend_from_slice(c);
        src.push(b'/');
    }
    src.extend_from_slice(b".gitignore");
    (src, r.line.to_string().into_bytes(), r.text.clone())
}

struct Git {
    home: TempDir,
}

impl Git {
    fn new() -> Git {
        let home = TempDir::new("ign-home");
        fs::create_dir_all(home.path().join("xdg")).unwrap();
        Git { home }
    }
    fn cmd(&self, repo: &Path) -> Command {
        let mut c = Command::new("git");
        c.current_dir(repo)
            .env_clear()
            .env("PATH", std::env::var_os("PATH").unwrap_or_default())
            .env("HOME", self.home.path())
            .env("XDG_CONFIG_HOME", self.home.path().join("xdg"))
            .env("GIT_CONFIG_NOSYSTEM", "1")
            .env("GIT_CONFIG_GLOBAL", "/dev/null")
            .env("LC_ALL", "C");
        c
    }
    fn init(&self, repo: &Path) {
        let ok = self.cmd(repo).args(["init", "-q"]).status().unwrap().success();
        assert!(ok, "git init");
        // `.git/info/exclude` vazio: só as fontes da Q1.
        fs::write(repo.join(".git/info/exclude"), b"").unwrap();
    }
    /// `check-ignore -v --non-matching -z --stdin` (com `--no-index` ou sem).
    fn check(&self, repo: &Path, ignore_case: bool, no_index: bool, paths: &[Vec<u8>]) -> BTreeMap<Vec<u8>, Verdict> {
        let mut c = self.cmd(repo);
        c.args(["-c", if ignore_case { "core.ignoreCase=true" } else { "core.ignoreCase=false" }])
            .args(["-c", "core.precomposeUnicode=false", "-c", "core.excludesFile=/dev/null", "check-ignore"]);
        if no_index {
            c.arg("--no-index");
        }
        c.args(["-v", "--non-matching", "-z", "--stdin"]).stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped());
        let mut child = c.spawn().unwrap();
        {
            let mut stdin = child.stdin.take().unwrap();
            for p in paths {
                stdin.write_all(p).unwrap();
                stdin.write_all(b"\0").unwrap();
            }
        }
        let out = child.wait_with_output().unwrap();
        assert!(out.stderr.is_empty(), "git check-ignore: {}", String::from_utf8_lossy(&out.stderr));
        let fields: Vec<&[u8]> = out.stdout.split(|&b| b == 0).collect();
        let mut map = BTreeMap::new();
        for chunk in fields.chunks(4) {
            if chunk.len() < 4 {
                continue;
            }
            map.insert(chunk[3].to_vec(), (chunk[0].to_vec(), chunk[1].to_vec(), chunk[2].to_vec()));
        }
        assert_eq!(map.len(), paths.len(), "git respondeu por todos os caminhos");
        map
    }
}

/// Compara o núcleo com o Git em todos os itens da árvore. Devolve a quantidade de
/// caminhos e a de excluídos.
fn compare(git: &Git, root: &Path, fold: Fold, label: &str) -> (usize, usize) {
    let rules = load_rules(root);
    let items = walk(root);
    let paths: Vec<Vec<u8>> = items.iter().map(|(c, _)| c.join(&b'/')).collect();
    let expected = git.check(root, fold == Fold::Insensitive, true, &paths);
    let mut excluded = 0;
    for ((c, kind), p) in items.iter().zip(&paths) {
        let m = rules.match_rules(c, *kind, fold);
        if matches!(m, RuleMatch::Excluded { .. }) {
            excluded += 1;
        }
        let got = ours(&m);
        let want = &expected[p];
        assert_eq!(
            &got,
            want,
            "{label}: {} ({kind:?}): núcleo {:?} × git {:?}\nregras: {}",
            String::from_utf8_lossy(p),
            show(&got),
            show(want),
            dump_rules(root)
        );
    }
    (paths.len(), excluded)
}

fn show(v: &Verdict) -> String {
    format!("{}:{}:{}", String::from_utf8_lossy(&v.0), String::from_utf8_lossy(&v.1), String::from_utf8_lossy(&v.2))
}

fn dump_rules(root: &Path) -> String {
    let mut s = String::new();
    let mut stack = vec![root.to_path_buf()];
    while let Some(d) = stack.pop() {
        if let Ok(b) = fs::read(d.join(".gitignore")) {
            s.push_str(&format!("\n[{}] {:?}", d.strip_prefix(root).unwrap().display(), String::from_utf8_lossy(&b)));
        }
        for e in fs::read_dir(&d).unwrap().flatten() {
            if e.file_type().unwrap().is_dir() && e.file_name() != ".git" {
                stack.push(e.path());
            }
        }
    }
    s
}

/// Sensibilidade observada por criação de arquivo (independente das consultas do núcleo).
fn observed_case_sensitive(dir: &Path) -> bool {
    let probe = dir.join("orka-caso-a");
    fs::write(&probe, b"").unwrap();
    let sensitive = !dir.join("ORKA-CASO-A").exists();
    fs::remove_file(&probe).unwrap();
    sensitive
}

struct Image {
    mnt: PathBuf,
    _dir: TempDir,
}

impl Image {
    fn new(fs_name: &str) -> Option<Image> {
        let dir = TempDir::new("ign-img");
        let dmg = dir.path().join("img.dmg");
        let mnt = dir.path().join("mnt");
        fs::create_dir(&mnt).unwrap();
        let ok = Command::new("hdiutil").args(["create", "-quiet", "-size", "32m", "-fs", fs_name, "-volname", "ORKAIGN"]).arg(&dmg).status().ok()?.success()
            && Command::new("hdiutil").args(["attach", "-quiet", "-nobrowse", "-mountpoint"]).arg(&mnt).arg(&dmg).status().ok()?.success();
        ok.then(|| Image { mnt: fs::canonicalize(&mnt).unwrap(), _dir: dir })
    }
}

impl Drop for Image {
    fn drop(&mut self) {
        let _ = Command::new("hdiutil").args(["detach", "-quiet", "-force"]).arg(&self.mnt).status();
    }
}

// ---------------------------------------------------------------------------------------
// Tabela fixa
// ---------------------------------------------------------------------------------------

/// Um caso: `.gitignore` por pasta, itens a criar, e o esperado por caminho
/// (`"-"` nada casa; `"x:arquivo:linha"` excluído; `"n:arquivo:linha"` negação).
struct Case {
    name: &'static str,
    ignores: &'static [(&'static str, &'static [u8])],
    entries: &'static [(&'static str, char)],
    expect: &'static [(&'static str, &'static str)],
}

const CASES: &[Case] = &[
    Case {
        name: "nome em qualquer nível e âncora",
        ignores: &[("", b"debug.log\n/raiz.txt\nsub/fixo\n")],
        entries: &[("debug.log", 'f'), ("a/debug.log", 'f'), ("raiz.txt", 'f'), ("a/raiz.txt", 'f'), ("sub/fixo", 'f'), ("a/sub/fixo", 'f')],
        expect: &[("debug.log", "x:.gitignore:1"), ("a/debug.log", "x:.gitignore:1"), ("raiz.txt", "x:.gitignore:2"), ("a/raiz.txt", "-"), ("sub/fixo", "x:.gitignore:3"), ("a/sub/fixo", "-")],
    },
    Case {
        name: "só pastas (barra no fim) e link simbólico",
        ignores: &[("", b"build/\n")],
        entries: &[("build", 'd'), ("build/out.o", 'f'), ("x/build", 'f'), ("lnk/build", 'l')],
        expect: &[("build", "x:.gitignore:1"), ("build/out.o", "x:.gitignore:1"), ("x/build", "-"), ("lnk/build", "-")],
    },
    Case {
        name: "negação e último padrão vence",
        ignores: &[("", b"*.log\n!important.log\nimportant.log\n!keep.log\n")],
        entries: &[("a.log", 'f'), ("important.log", 'f'), ("keep.log", 'f')],
        expect: &[("a.log", "x:.gitignore:1"), ("important.log", "x:.gitignore:3"), ("keep.log", "n:.gitignore:4")],
    },
    Case {
        name: "negação não traz de volta o que está em pasta excluída",
        ignores: &[("", b"target/\n!target/keep\n"), ("target", b"!*\n")],
        entries: &[("target/keep", 'f'), ("target/sub/x", 'f')],
        expect: &[("target", "x:.gitignore:1"), ("target/keep", "x:.gitignore:1"), ("target/sub", "x:.gitignore:1"), ("target/sub/x", "x:.gitignore:1"), ("target/.gitignore", "x:.gitignore:1")],
    },
    Case {
        name: "o mais fundo vence",
        ignores: &[("", b"*.tmp\n"), ("a", b"!*.tmp\n")],
        entries: &[("x.tmp", 'f'), ("a/y.tmp", 'f'), ("a/b/z.tmp", 'f')],
        expect: &[("x.tmp", "x:.gitignore:1"), ("a/y.tmp", "n:a/.gitignore:1"), ("a/b/z.tmp", "n:a/.gitignore:1"), ("a", "-")],
    },
    Case {
        name: "âncora relativa à pasta do arquivo",
        ignores: &[("a", b"/x\nb/y\n")],
        entries: &[("a/x", 'f'), ("a/c/x", 'f'), ("a/b/y", 'f'), ("x", 'f')],
        expect: &[("a/x", "x:a/.gitignore:1"), ("a/c/x", "-"), ("a/b/y", "x:a/.gitignore:2"), ("x", "-")],
    },
    Case {
        name: "estrelas",
        ignores: &[("", b"**/logs\nfoo/**\na/**/b\nm*n\n")],
        entries: &[("logs", 'd'), ("q/logs", 'd'), ("foo", 'd'), ("foo/k", 'f'), ("a/b", 'f'), ("a/x/y/b", 'f'), ("man", 'f'), ("m/n", 'f')],
        expect: &[("logs", "x:.gitignore:1"), ("q/logs", "x:.gitignore:1"), ("foo", "-"), ("foo/k", "x:.gitignore:2"), ("a/b", "x:.gitignore:3"), ("a/x/y/b", "x:.gitignore:3"), ("man", "x:.gitignore:4"), ("m/n", "-")],
    },
    Case {
        name: "comentários, escapes e espaços",
        ignores: &[("", b"# comentario\n\\#h\n\\!n\nsp\\ \ntrail   \n\n")],
        entries: &[("#h", 'f'), ("!n", 'f'), ("sp ", 'f'), ("trail", 'f'), ("# comentario", 'f')],
        expect: &[("#h", "x:.gitignore:2"), ("!n", "x:.gitignore:3"), ("sp ", "x:.gitignore:4"), ("trail", "x:.gitignore:5"), ("# comentario", "-")],
    },
    Case {
        name: "fim de linha CRLF e BOM",
        ignores: &[("", b"\xef\xbb\xbfbom\r\ncrlf\r\n")],
        entries: &[("bom", 'f'), ("crlf", 'f')],
        expect: &[("bom", "x:.gitignore:1"), ("crlf", "x:.gitignore:2")],
    },
    Case {
        name: "colchetes",
        ignores: &[("", b"[ab]1\n[!ab]2\n[a-c]3\n[]x]4\n[[:digit:]]5\n[a\n")],
        entries: &[("a1", 'f'), ("c1", 'f'), ("a2", 'f'), ("z2", 'f'), ("b3", 'f'), ("d3", 'f'), ("]4", 'f'), ("75", 'f'), ("[a", 'f')],
        expect: &[("a1", "x:.gitignore:1"), ("c1", "-"), ("a2", "-"), ("z2", "x:.gitignore:2"), ("b3", "x:.gitignore:3"), ("d3", "-"), ("]4", "x:.gitignore:4"), ("75", "x:.gitignore:5"), ("[a", "-")],
    },
];

fn expect_verdict(s: &str) -> Verdict {
    if s == "-" {
        return (Vec::new(), Vec::new(), Vec::new());
    }
    let mut it = s.splitn(3, ':');
    let _kind = it.next().unwrap();
    let src = it.next().unwrap();
    let line = it.next().unwrap();
    (src.as_bytes().to_vec(), line.as_bytes().to_vec(), Vec::new())
}

fn run_table(root_base: &Path, fold: Fold, git: Option<&Git>) -> usize {
    let mut checked = 0;
    for (i, case) in CASES.iter().enumerate() {
        let root = root_base.join(format!("caso{i}"));
        fs::create_dir_all(&root).unwrap();
        build(&root, case.ignores, case.entries);
        let rules = load_rules(&root);
        for (path, want) in case.expect {
            let c = comps(path);
            let kind = kind_of(&root.join(path));
            let m = rules.match_rules(&c, kind, fold);
            let got = ours(&m);
            let w = expect_verdict(want);
            assert_eq!((&got.0, &got.1), (&w.0, &w.1), "tabela, {}: {path}: {}", case.name, show(&got));
            let kind_ok = match want.as_bytes()[0] {
                b'-' => matches!(m, RuleMatch::None),
                b'x' => matches!(m, RuleMatch::Excluded { .. }),
                _ => matches!(m, RuleMatch::Negated(_)),
            };
            assert!(kind_ok, "tabela, {}: {path}: {m:?}", case.name);
            checked += 1;
        }
        if let Some(git) = git {
            git.init(&root);
            compare(git, &root, fold, case.name);
        }
    }
    checked
}

fn kind_of(p: &Path) -> EntryKind {
    let m = p.symlink_metadata().unwrap();
    if m.file_type().is_symlink() {
        EntryKind::Symlink
    } else if m.is_dir() {
        EntryKind::Directory
    } else {
        EntryKind::File
    }
}

#[test]
fn tabela_fixa_sem_git() {
    let t = TempDir::new("ign-tabela");
    let n = run_table(t.path(), Fold::Insensitive, None);
    println!("E1 | tabela fixa | {} casos, {n} verificações", CASES.len());
}

// ---------------------------------------------------------------------------------------
// Fidelidade contra o Git
// ---------------------------------------------------------------------------------------

/// Gerador determinístico (xorshift64), sem dependências.
struct Rng(u64);

impl Rng {
    fn next(&mut self) -> u64 {
        let mut x = self.0;
        x ^= x << 13;
        x ^= x >> 7;
        x ^= x << 17;
        self.0 = x;
        x
    }
    fn pick<'a, T>(&mut self, v: &'a [T]) -> &'a T {
        &v[(self.next() % v.len() as u64) as usize]
    }
    fn chance(&mut self, pct: u64) -> bool {
        self.next() % 100 < pct
    }
}

const DIRS: &[&str] = &["a", "b", "sub", "build", "Build", "x y", "[d]", "caf\u{e9}", "node_modules", "target"];
const FILES: &[&str] = &[
    "a", "b", "ab", "aab", "x.rs", "X.RS", "main.c", "a.o", ".env", "!n", "#h", "sp ", "q?", "star*", "caf\u{e9}.txt", "cafe\u{301}.txt", "A1", "z9", "keep", "Keep.log", "debug.log",
];
const TOKENS: &[&str] = &[
    "a", "b", "build", "Build", "x", "rs", "main", ".env", "sub", "keep", "log", "caf\u{e9}", "cafe\u{301}", "*", "**", "?", "[ab]", "[!a]", "[^b]", "[a-c]", "[A-Z]",
    "[[:upper:]]", "[[:digit:]]", "[[:alpha:]]", "\\*", "\\!", "\\#", "\\?", ".", "o", "[", "[]x]", "A", "\\A", "[A]", "target", "node_modules",
];

fn random_pattern(r: &mut Rng) -> String {
    let segments = 1 + (r.next() % 3) as usize;
    let mut s = String::new();
    if r.chance(15) {
        s.push('!');
    }
    if r.chance(20) {
        s.push('/');
    } else if r.chance(10) {
        s.push_str("**/");
    }
    for k in 0..segments {
        if k > 0 {
            s.push('/');
        }
        let n = 1 + (r.next() % 3) as usize;
        for _ in 0..n {
            s.push_str(r.pick(TOKENS));
        }
    }
    if r.chance(25) {
        s.push('/');
    }
    if r.chance(5) {
        s.push_str("  ");
    }
    if r.chance(5) {
        s.push('\r');
    }
    s
}

fn random_ignore(r: &mut Rng) -> Vec<u8> {
    let mut s = String::new();
    for _ in 0..(1 + r.next() % 6) {
        if r.chance(8) {
            s.push_str("# comentario\n");
        }
        if r.chance(5) {
            s.push('\n');
        }
        s.push_str(&random_pattern(r));
        s.push('\n');
    }
    s.into_bytes()
}

/// Árvore aleatória. Num volume que não diferencia maiúsculas (ou normalização), nomes
/// que colidem são pulados.
fn random_tree(r: &mut Rng, root: &Path) {
    let mut dirs = vec![PathBuf::new()];
    for _ in 0..(2 + r.next() % 5) {
        let parent = r.pick(&dirs).clone();
        if parent.components().count() >= 3 {
            continue;
        }
        let d = parent.join(r.pick(DIRS));
        if fs::create_dir_all(root.join(&d)).is_ok() {
            dirs.push(d);
        }
    }
    dirs.sort();
    dirs.dedup();
    for d in &dirs {
        for _ in 0..(2 + r.next() % 5) {
            let p = root.join(d).join(r.pick(FILES));
            if p.symlink_metadata().is_err() {
                let _ = fs::write(&p, b"");
            }
        }
        if r.chance(15) {
            let _ = symlink(".", root.join(d).join("lnk"));
        }
        if r.chance(60) {
            fs::write(root.join(d).join(".gitignore"), random_ignore(r)).unwrap();
        }
    }
}

/// Quantidade de árvores sorteadas: `ORKA_IGNORE_SEEDS` (padrão: `default`).
fn seeds(default: u64) -> u64 {
    std::env::var("ORKA_IGNORE_SEEDS").ok().and_then(|v| v.parse().ok()).unwrap_or(default)
}

fn fuzz(git: &Git, base: &Path, fold: Fold, seeds: std::ops::Range<u64>, label: &str) -> (usize, usize) {
    let mut total = (0, 0);
    for seed in seeds {
        let root = base.join(format!("s{seed}"));
        fs::create_dir_all(&root).unwrap();
        let mut r = Rng(0x9e37_79b9_7f4a_7c15 ^ (seed * 0x1000_0001 + 1));
        random_tree(&mut r, &root);
        git.init(&root);
        let (n, x) = compare(git, &root, fold, &format!("{label}, semente {seed}"));
        total.0 += n;
        total.1 += x;
        // Cada árvore é apagada depois de comparada (a imagem de disco é pequena).
        fs::remove_dir_all(&root).unwrap();
    }
    total
}

#[test]
fn fidelidade_com_o_git_no_volume_interno() {
    let t = TempDir::new("ign-fid");
    let sensitive = observed_case_sensitive(t.path());
    let fold = ignore::case_sensitivity(&dir_fd(t.path())).fold();
    assert_eq!(fold == Fold::Sensitive, sensitive, "a consulta acompanha o volume");
    let git = Git::new();
    run_table(&t.path().join("tabela"), fold, Some(&git));
    let k = seeds(250);
    let (n, x) = fuzz(&git, &t.path().join("fuzz"), fold, 0..k, "interno");
    println!("E1 | fidelidade, volume interno ({fold:?}) | tabela de {} casos e {k} árvores aleatórias | {n} caminhos, {x} excluídos, todos iguais ao git", CASES.len());
}

#[test]
fn fidelidade_com_o_git_em_volume_que_diferencia_maiusculas() {
    let Some(img) = Image::new("Case-sensitive APFS") else {
        println!("E1: hdiutil indisponível; fidelidade em volume que diferencia maiúsculas não executada");
        return;
    };
    assert!(observed_case_sensitive(&img.mnt));
    assert_eq!(ignore::case_sensitivity(&dir_fd(&img.mnt)), CaseSensitivity::Sensitive);
    let git = Git::new();
    run_table(&img.mnt.join("tabela"), Fold::Sensitive, Some(&git));
    // Nomes que só diferem por maiúsculas coexistem aqui.
    let root = img.mnt.join("caixa");
    fs::create_dir_all(&root).unwrap();
    build(&root, &[("", b"Build/\n*.RS\n[A-Z]1\n")], &[("Build", 'd'), ("build", 'd'), ("x.rs", 'f'), ("X.RS", 'f'), ("A1", 'f'), ("a1", 'f')]);
    git.init(&root);
    compare(&git, &root, Fold::Sensitive, "maiúsculas");
    let rules = load_rules(&root);
    assert!(matches!(rules.match_rules(&comps("Build"), EntryKind::Directory, Fold::Sensitive), RuleMatch::Excluded { .. }));
    assert!(matches!(rules.match_rules(&comps("build"), EntryKind::Directory, Fold::Sensitive), RuleMatch::None));
    let k = seeds(250) / 2;
    let (n, x) = fuzz(&git, &img.mnt.join("fuzz"), Fold::Sensitive, 100_000..100_000 + k, "diferencia maiúsculas");
    println!("E1 | fidelidade, APFS que diferencia maiúsculas | tabela, caso de maiúsculas e {k} árvores aleatórias | {n} caminhos, {x} excluídos, todos iguais ao git");
}

#[test]
fn arquivos_rastreados_e_divergencia_do_check_ignore_comum() {
    let t = TempDir::new("ign-rastreados");
    let root = t.path();
    let fold = ignore::case_sensitivity(&dir_fd(root)).fold();
    build(root, &[("", b"*.log\ngerado/\n")], &[("rastreado.log", 'f'), ("solto.log", 'f'), ("gerado/r.txt", 'f'), ("fonte.rs", 'f')]);
    let git = Git::new();
    git.init(root);
    let ok = git.cmd(root).args(["add", "-f", "rastreado.log", "gerado/r.txt", "fonte.rs"]).status().unwrap().success();
    assert!(ok, "git add -f");
    // Com --no-index (a semântica do Puga), os rastreados são excluídos como os demais.
    compare(&git, root, fold, "rastreados");
    let rules = load_rules(root);
    for p in ["rastreado.log", "gerado/r.txt"] {
        let c = rules.classify(&comps(p), EntryKind::File, fold);
        assert!(c.is_dimmed() && !c.is_indexed(), "{p}: rastreado e excluído fica esmaecido e fora do índice (Q4)");
    }
    // Divergência registrada (Q4): o check-ignore comum não informa os rastreados.
    let paths: Vec<Vec<u8>> = ["rastreado.log", "gerado/r.txt", "solto.log"].iter().map(|p| p.as_bytes().to_vec()).collect();
    let plain = git.check(root, fold == Fold::Insensitive, false, &paths);
    assert_eq!(plain[b"rastreado.log".as_slice()].0, b"", "check-ignore comum: rastreado não aparece");
    assert_eq!(plain[b"gerado/r.txt".as_slice()].0, b"");
    assert_eq!(plain[b"solto.log".as_slice()].0, b".gitignore");
    println!("E1 | rastreados | --no-index igual ao núcleo; check-ignore comum diverge em 2 rastreados (Q4, registrada)");
}

#[test]
fn core_ignorecase_do_repositorio_nao_muda_nada() {
    let t = TempDir::new("ign-config");
    let root = t.path();
    build(root, &[("", b"*.LOG\n")], &[("a.log", 'f')]);
    let git = Git::new();
    git.init(root);
    let classify = || {
        let fold = ignore::case_sensitivity(&dir_fd(root)).fold();
        load_rules(root).classify(&comps("a.log"), EntryKind::File, fold)
    };
    let before = classify();
    for v in ["true", "false"] {
        let ok = git.cmd(root).args(["config", "core.ignoreCase", v]).status().unwrap().success();
        assert!(ok);
        assert_eq!(classify(), before, "core.ignoreCase={v} não muda a classificação");
    }
    println!("E1 | core.ignoreCase do repositório ignorado | {before:?}");
}

#[test]
fn bytes_sem_normalizacao_unicode() {
    // NFC e NFD são bytes diferentes: o padrão NFC não casa com o nome NFD (como no Git
    // com core.precomposeUnicode desligado). Conferido contra o Git na fidelidade.
    let mut rules = IgnoreRules::new();
    rules.set(&[], ReadOutcome::Rules(ignore::parse("caf\u{e9}.txt\n".as_bytes()).unwrap()));
    let nfc = comps("caf\u{e9}.txt");
    let nfd = comps("cafe\u{301}.txt");
    assert!(matches!(rules.match_rules(&nfc, EntryKind::File, Fold::Insensitive), RuleMatch::Excluded { .. }));
    assert!(matches!(rules.match_rules(&nfd, EntryKind::File, Fold::Insensitive), RuleMatch::None));
    // Maiúsculas fora do ASCII não são dobradas (como no Git).
    let mut rules = IgnoreRules::new();
    rules.set(&[], ReadOutcome::Rules(ignore::parse("CAF\u{c9}\n".as_bytes()).unwrap()));
    assert!(matches!(rules.match_rules(&comps("caf\u{c9}"), EntryKind::File, Fold::Insensitive), RuleMatch::Excluded { .. }));
    assert!(matches!(rules.match_rules(&comps("caf\u{e9}"), EntryKind::File, Fold::Insensitive), RuleMatch::None));
}

// ---------------------------------------------------------------------------------------
// Maiúsculas: consultas e falha simulada
// ---------------------------------------------------------------------------------------

#[test]
fn sensibilidade_pelo_volume_e_falha_simulada() {
    let t = TempDir::new("ign-caso");
    let internal = ignore::case_sensitivity(&dir_fd(t.path()));
    assert_eq!(internal == CaseSensitivity::Sensitive, observed_case_sensitive(t.path()));
    let mut cache = VolumeCases::new();
    assert_eq!(cache.for_dir(&dir_fd(t.path())), internal);
    use std::io::{Error, ErrorKind};
    let fail = || Err(Error::from(ErrorKind::Unsupported));
    assert_eq!(ignore::case_sensitivity_from(Ok(true), fail), CaseSensitivity::Sensitive);
    assert_eq!(ignore::case_sensitivity_from(fail(), || Ok(false)), CaseSensitivity::Insensitive);
    assert_eq!(ignore::case_sensitivity_from(fail(), || Ok(true)), CaseSensitivity::Sensitive);
    let unknown = ignore::case_sensitivity_from(fail(), fail);
    assert_eq!(unknown, CaseSensitivity::Unknown);
    assert_eq!(unknown.fold(), Fold::Insensitive, "desconhecida: compara sem diferenciar maiúsculas (o índice ficará incompleto, Q3)");
    println!("E1 | sensibilidade | volume interno {internal:?}; falha das duas consultas → Unknown, sem diferenciar maiúsculas");
}

#[test]
fn falha_das_duas_consultas_registra_motivo_de_incompleto() {
    use std::io::{Error, ErrorKind};
    let t = TempDir::new("ign-caso-falha");
    let fd = dir_fd(t.path());
    let fail = || Err(Error::from(ErrorKind::Unsupported));
    let mut cases = VolumeCases::new();
    assert!(!cases.has_unknown());
    assert!(cases.incomplete_reasons().is_empty());
    // As duas consultas falham (simulado): a sensibilidade fica desconhecida…
    let got = cases.for_dir_with(&fd, |_| ignore::case_sensitivity_from(fail(), fail));
    assert_eq!(got, CaseSensitivity::Unknown);
    // …e isso fica registrado como motivo de incompleto (Q3, Q11), nunca como certo.
    assert!(cases.has_unknown());
    assert_eq!(cases.incomplete_reasons(), vec![IncompleteReason::UnknownCaseSensitivity]);
    // A consulta é guardada por volume: outra pasta do mesmo volume não consulta de novo
    // e continua desconhecida.
    let again = cases.for_dir_with(&fd, |_| panic!("o volume já foi consultado"));
    assert_eq!(again, CaseSensitivity::Unknown);
    // Remontagem (T6): esquecido, e uma consulta que funciona tira o motivo.
    cases.forget_all();
    assert!(!cases.has_unknown());
    assert_eq!(cases.for_dir_with(&fd, |_| ignore::case_sensitivity_from(Ok(false), fail)), CaseSensitivity::Insensitive);
    assert!(cases.incomplete_reasons().is_empty());
    // A consulta real deste volume não registra motivo.
    let mut real = VolumeCases::new();
    real.for_dir(&fd);
    assert!(real.incomplete_reasons().is_empty());
    println!("E1 | sensibilidade desconhecida | motivo de incompleto registrado; esquecido na remontagem");
}

// ---------------------------------------------------------------------------------------
// Leitura e limites (Q1)
// ---------------------------------------------------------------------------------------

#[test]
fn leitura_limites_e_arquivos_estranhos() {
    let t = TempDir::new("ign-leitura");
    let d = t.path();
    let read = || ignore::read_rule_file(&dir_fd(d));
    let gi = d.join(".gitignore");

    assert_eq!(read(), ReadOutcome::Absent);

    // Tamanho: exatamente o limite passa; um byte a mais desconsidera o arquivo inteiro.
    // Muitas linhas iguais contam como padrões: use comentários para não passar de 10 mil.
    let mut big = Vec::new();
    while big.len() + 12 <= MAX_FILE_BYTES {
        big.extend_from_slice(b"# 123456789\n");
    }
    big.extend_from_slice(b"x\n");
    big.resize(MAX_FILE_BYTES, b'\n');
    assert_eq!(big.len(), MAX_FILE_BYTES);
    fs::write(&gi, &big).unwrap();
    let started = Instant::now();
    assert!(matches!(read(), ReadOutcome::Rules(r) if r.len() == 1), "256 KiB exatos: aceito");
    let parse_ms = started.elapsed().as_secs_f64() * 1e3;
    big.push(b'\n');
    fs::write(&gi, &big).unwrap();
    assert_eq!(read(), ReadOutcome::Rejected(Rejection::TooLarge), "256 KiB + 1: desconsiderado inteiro");

    // Padrões: 10 mil passam; 10.001 desconsideram o arquivo; comentários e linhas vazias
    // não contam.
    let mut many = String::new();
    for i in 0..MAX_PATTERNS {
        many.push_str(&format!("p{i}\n# c\n\n"));
    }
    fs::write(&gi, &many).unwrap();
    assert!(matches!(read(), ReadOutcome::Rules(r) if r.len() == MAX_PATTERNS));
    many.push_str("um-a-mais\n");
    fs::write(&gi, &many).unwrap();
    assert_eq!(read(), ReadOutcome::Rejected(Rejection::TooManyPatterns));

    // Link simbólico no lugar do .gitignore: não é seguido.
    fs::remove_file(&gi).unwrap();
    fs::write(d.join("alvo"), b"*\n").unwrap();
    symlink("alvo", &gi).unwrap();
    assert_eq!(read(), ReadOutcome::NotRegular, "link simbólico não é seguido");
    fs::remove_file(&gi).unwrap();

    // Pasta chamada .gitignore.
    fs::create_dir(&gi).unwrap();
    assert_eq!(read(), ReadOutcome::NotRegular);
    fs::remove_dir(&gi).unwrap();

    // FIFO: abre sem bloquear e é recusado (não é arquivo regular).
    assert!(Command::new("mkfifo").arg(&gi).status().unwrap().success());
    let started = Instant::now();
    assert_eq!(read(), ReadOutcome::NotRegular);
    assert!(started.elapsed().as_millis() < 500, "FIFO não bloqueia");
    fs::remove_file(&gi).unwrap();

    // Ilegível: as regras da pasta são desconhecidas.
    fs::write(&gi, b"*\n").unwrap();
    fs::set_permissions(&gi, fs::Permissions::from_mode(0o000)).unwrap();
    let r = read();
    fs::set_permissions(&gi, fs::Permissions::from_mode(0o644)).unwrap();
    assert_eq!(r, ReadOutcome::Unreadable(13), "EACCES");

    // Problemas ficam registrados nas regras (o índice ficará incompleto, Q11).
    let mut rules = IgnoreRules::new();
    rules.set(&comps("a"), ReadOutcome::Rejected(Rejection::TooLarge));
    rules.set(&comps("b"), ReadOutcome::Unreadable(13));
    let problems: Vec<_> = rules.problems().map(|(k, p)| (k.to_vec(), p)).collect();
    assert_eq!(problems.len(), 2);
    assert!(problems.contains(&(comps("a"), RuleProblem::Rejected(Rejection::TooLarge))));
    println!("E1 | leitura | limites de 256 KiB e 10 mil padrões; link, pasta e FIFO recusados sem bloquear; EACCES registrado; análise de 256 KiB em {parse_ms:.1} ms");
}

// ---------------------------------------------------------------------------------------
// Classificação, ocultados pelo Puga e geração
// ---------------------------------------------------------------------------------------

#[test]
fn classificacao_ocultados_e_geracao() {
    let mut rules = IgnoreRules::new();
    assert_eq!(rules.generation(), 0);
    let file = |s: &str| ReadOutcome::Rules(ignore::parse(s.as_bytes()).unwrap());
    assert!(rules.set(&[], file("target/\n!.DS_Store\n!.git\n*.o\n!keep.o\n")));
    let g1 = rules.generation();
    assert!(!rules.set(&[], file("target/\n!.DS_Store\n!.git\n*.o\n!keep.o\n")), "mesmo conteúdo: geração não muda");
    assert_eq!(rules.generation(), g1);

    let f = Fold::Insensitive;
    // Ocultados pelo Puga vencem as regras, e tudo dentro de .git também é ocultado.
    assert_eq!(rules.classify(&comps(".git"), EntryKind::Directory, f), Classification::HiddenByPuga);
    assert_eq!(rules.classify(&comps(".git/config"), EntryKind::File, f), Classification::HiddenByPuga);
    assert_eq!(rules.classify(&comps("a/.DS_Store"), EntryKind::File, f), Classification::HiddenByPuga);
    assert!(!Classification::HiddenByPuga.is_indexed() && !Classification::HiddenByPuga.is_dimmed());
    // Exclusão visual × de indexação (Q5).
    let x = rules.classify(&comps("target"), EntryKind::Directory, f);
    assert!(x.is_dimmed() && !x.is_indexed());
    let inside = rules.classify(&comps("target/debug/app"), EntryKind::File, f);
    assert!(matches!(&inside, Classification::Excluded { inherited: true, .. }), "filhos herdam a exclusão");
    assert!(inside.is_dimmed() && !inside.is_indexed());
    let n = rules.classify(&comps("keep.o"), EntryKind::File, f);
    assert!(matches!(n, Classification::Included(_)) && n.is_indexed() && !n.is_dimmed());
    assert_eq!(rules.classify(&comps("src/main.rs"), EntryKind::File, f), Classification::Normal);
    // Links: classificados pelas regras como não pastas.
    assert_eq!(rules.classify(&comps("target"), EntryKind::Symlink, f), Classification::Normal);

    // Geração: mudar, desconsiderar e remover avançam a geração.
    assert!(rules.set(&comps("src"), file("*.rs\n")));
    assert!(rules.generation() > g1);
    let g2 = rules.generation();
    assert!(rules.set(&comps("src"), ReadOutcome::Rejected(Rejection::TooManyPatterns)));
    assert!(rules.generation() > g2);
    assert_eq!(rules.classify(&comps("src/main.rs"), EntryKind::File, f), Classification::Normal, "arquivo desconsiderado não vale pela metade");
    let g3 = rules.generation();
    assert!(rules.remove_subtree(&comps("src")));
    assert!(rules.generation() > g3);
    assert_eq!(rules.problems().count(), 0);
    assert!(!rules.remove_subtree(&comps("src")));
}

// ---------------------------------------------------------------------------------------
// Robustez (Q2): padrões patológicos
// ---------------------------------------------------------------------------------------

#[test]
fn padroes_patologicos_em_tempo_linear() {
    let long_a = "a".repeat(255);
    let deep = vec!["a"; 400].join("/");
    let cases: Vec<(String, String)> = vec![
        // Retrocesso exponencial clássico de `*`.
        (format!("{}b", "*a".repeat(40)), long_a.clone()),
        (format!("{}b", "a*".repeat(60)), long_a.clone()),
        // `**` repetidos num caminho fundo.
        (format!("{}x", "**/".repeat(60)), deep.clone()),
        (format!("{}/**/x", vec!["**"; 60].join("/a/")), deep.clone()),
        // Colchetes e `?` em série.
        (format!("{}b", "[a-z]*?".repeat(40)), long_a.clone()),
        // Estrelas longas (equivalem a uma só).
        ("*".repeat(50_000), long_a.clone()),
    ];
    let started = Instant::now();
    let mut matches = 0;
    for (pat, text) in &cases {
        let g = ignore::glob::Glob::new(pat.as_bytes());
        for _ in 0..50 {
            if g.matches(text.as_bytes(), Fold::Insensitive) {
                matches += 1;
            }
        }
    }
    let elapsed = started.elapsed();
    assert!(elapsed.as_secs_f64() < 5.0, "padrões patológicos: {elapsed:?}");
    // E num .gitignore com milhares de padrões patológicos.
    let mut text = String::new();
    for i in 0..2000 {
        text.push_str(&format!("{}{i}\n", "*a".repeat(20)));
    }
    let mut rules = IgnoreRules::new();
    rules.set(&[], ReadOutcome::Rules(ignore::parse(text.as_bytes()).unwrap()));
    let path = vec![b"a".repeat(255)];
    let t2 = Instant::now();
    let m = rules.match_rules(&path, EntryKind::File, Fold::Insensitive);
    let e2 = t2.elapsed();
    assert_eq!(m, RuleMatch::None);
    assert!(e2.as_secs_f64() < 5.0);
    println!("E1 | patológicos | {} padrões × 50 em {:.1} ms ({matches} casaram); 2.000 padrões patológicos num nome de 255 bytes em {:.1} ms", cases.len(), elapsed.as_secs_f64() * 1e3, e2.as_secs_f64() * 1e3);
}
