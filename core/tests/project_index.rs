//! Bloco 8, parte 2, E3 (ADR 0007, Q5–Q7, Q11): índice de caminhos do projeto no núcleo.
//!
//! - Percurso: não entra em pastas excluídas, em `.git` nem em links; não atravessa
//!   pontos de montagem; uma operação por vez.
//! - Limite de entradas (pastas, arquivos e links): ao atingir, o percurso para e o índice
//!   fica incompleto.
//! - Regras alteradas: a subárvore que sai é removida e a que entra é percorrida, sem
//!   reler o resto.
//! - Estados (Q11) e eventos (Q6).
//! - Diferencial (critério 8): mudanças aleatórias no disco, inclusive nos `.gitignore`,
//!   com eventos perdidos, duplicados e fora de ordem; depois de cada reconciliação, o
//!   índice é igual a um percurso completo com as mesmas regras (o oráculo usa o
//!   mecanismo da E1, conferido contra o Git).

mod common;

use std::ffi::OsStr;
use std::fs;
use std::os::fd::OwnedFd;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::{PermissionsExt, symlink};
use std::path::{Path, PathBuf};
use std::process::Command;

use common::TempDir;
use orka_core::project::ignore::{self, IgnoreRules};
use orka_core::project::index::{IndexIncomplete, IndexState, IndexUnavailable, ProjectIndex};
use orka_core::project::listing::EntryKind;
use orka_core::project::root::{RootCheck, RootHandle};

fn b(p: &Path) -> Vec<u8> {
    p.as_os_str().as_bytes().to_vec()
}

fn root_dir(path: &Path) -> (RootHandle, OwnedFd) {
    let mut h = RootHandle::open(&b(path)).expect("raiz");
    let RootCheck::Found { dir, .. } = h.check() else { panic!("raiz não conferida") };
    (h, dir)
}

/// Roda o percurso até não haver pedido. Devolve quantas listagens foram feitas.
fn drain(idx: &mut ProjectIndex, dir: &OwnedFd) -> usize {
    let mut n = 0;
    while let Some(r) = idx.next_request() {
        assert!(idx.next_request().is_none(), "uma operação de índice por vez");
        idx.apply(r.run(dir));
        n += 1;
    }
    n
}

fn write(root: &Path, path: &str, bytes: &[u8]) {
    let p = root.join(path);
    fs::create_dir_all(p.parent().unwrap()).unwrap();
    fs::write(p, bytes).unwrap();
}

/// Percurso completo independente (oráculo): os `.gitignore` lidos pelo leitor da E1, a
/// classificação da E1 e a sensibilidade do volume, sem entrar em excluídos, `.git` ou
/// links.
fn oracle(root: &Path) -> Vec<(Vec<u8>, EntryKind)> {
    let mut rules = IgnoreRules::new();
    let mut out = Vec::new();
    let mut stack: Vec<(PathBuf, Vec<Vec<u8>>)> = vec![(root.to_path_buf(), Vec::new())];
    while let Some((dir, comps)) = stack.pop() {
        let fd: OwnedFd = fs::File::open(&dir).unwrap().into();
        rules.set(&comps, ignore::read_rule_file(&fd));
        let fold = ignore::case_sensitivity(&fd).fold();
        let mut kids: Vec<(Vec<u8>, EntryKind, PathBuf)> = Vec::new();
        for e in fs::read_dir(&dir).unwrap() {
            let e = e.unwrap();
            let ft = e.file_type().unwrap();
            let kind = if ft.is_symlink() {
                EntryKind::Symlink
            } else if ft.is_dir() {
                EntryKind::Directory
            } else if ft.is_file() {
                EntryKind::File
            } else {
                EntryKind::Other
            };
            kids.push((e.file_name().as_bytes().to_vec(), kind, e.path()));
        }
        for (name, kind, path) in kids {
            if ignore::is_hidden_by_puga(&name) {
                continue;
            }
            let mut c = comps.clone();
            c.push(name);
            if !rules.classify(&c, kind, fold).is_indexed() {
                continue;
            }
            out.push((c.join(&b'/'), kind));
            if kind == EntryKind::Directory {
                stack.push((path, c));
            }
        }
    }
    out.sort();
    out
}

fn names(v: &[(Vec<u8>, EntryKind)]) -> Vec<String> {
    v.iter().map(|(p, _)| String::from_utf8_lossy(p).into_owned()).collect()
}

#[test]
fn percurso_respeita_regras_git_links_e_estado() {
    let t = TempDir::new("idx-basico");
    let r = t.path();
    write(r, ".gitignore", b"target/\n*.o\n!keep.o\n");
    write(r, "src/main.rs", b"");
    write(r, "src/a.o", b"");
    write(r, "src/keep.o", b"");
    write(r, "src/deep/x/y/z.rs", b"");
    write(r, "target/debug/app", b"");
    write(r, ".git/HEAD", b"");
    write(r, ".DS_Store", b"");
    write(r, ".env", b"");
    write(r, "docs/.gitignore", b"*.tmp\n");
    write(r, "docs/a.tmp", b"");
    write(r, "docs/readme.md", b"");
    symlink(r.join("src"), r.join("link-src")).unwrap();
    let (_h, dir) = root_dir(r);
    let mut idx = ProjectIndex::new(false);
    assert_eq!(idx.status().state, IndexState::Building);
    let listings = drain(&mut idx, &dir);
    let got = idx.entries();
    assert_eq!(names(&got), names(&oracle(r)));
    let has = |p: &str| got.iter().any(|(x, _)| x == p.as_bytes());
    assert!(has("src/main.rs") && has("src/keep.o") && has("src/deep/x/y/z.rs") && has(".env") && has("link-src") && has("docs/readme.md"));
    assert!(!has("target") && !has("src/a.o") && !has(".git") && !has(".DS_Store") && !has("docs/a.tmp"));
    assert!(!has("link-src/main.rs"), "link nunca seguido");
    // Listagens: raiz, src, src/deep, x, y, docs (nada de target nem .git).
    assert_eq!(listings, 6, "só as pastas indexadas são lidas");
    let s = idx.status();
    assert_eq!(s.state, IndexState::Available);
    assert_eq!(s.entries, got.len(), "entradas mantidas: pastas, arquivos e links");
    assert_eq!(s.files, got.iter().filter(|(_, k)| *k != EntryKind::Directory).count());
    assert_eq!(s.pending_folders, 0);
}

#[test]
fn limite_conta_pastas_arquivos_e_links() {
    let t = TempDir::new("idx-limite");
    let r = t.path();
    // 3 pastas + 6 arquivos + 1 link = 10 entradas.
    for d in ["a", "b", "c"] {
        write(r, &format!("{d}/1.txt"), b"");
        write(r, &format!("{d}/2.txt"), b"");
    }
    symlink("a", r.join("l")).unwrap();
    let (_h, dir) = root_dir(r);
    let mut exact = ProjectIndex::with_limit(false, 10);
    drain(&mut exact, &dir);
    let s = exact.status();
    assert_eq!((s.state, s.entries, s.files), (IndexState::Available, 10, 7), "exatamente no limite: disponível");
    let mut short = ProjectIndex::with_limit(false, 9);
    drain(&mut short, &dir);
    let s = short.status();
    assert_eq!(s.state, IndexState::Incomplete);
    assert!(s.incomplete.contains(&IndexIncomplete::EntryLimit));
    assert!(s.entries <= 9, "nunca passa do limite: {}", s.entries);
    assert!(short.next_request().is_none(), "o percurso para");
    // Pastas contam: só pastas vazias também esgotam o limite.
    let t2 = TempDir::new("idx-limite-pastas");
    for i in 0..5 {
        fs::create_dir(t2.path().join(format!("d{i}"))).unwrap();
    }
    let (_h2, dir2) = root_dir(t2.path());
    let mut dirs = ProjectIndex::with_limit(false, 4);
    drain(&mut dirs, &dir2);
    assert!(dirs.status().incomplete.contains(&IndexIncomplete::EntryLimit), "5 pastas não cabem em 4");
    // "Tentar de novo" com o limite ainda pequeno: refaz e para de novo, sem passar dele.
    short.retry();
    drain(&mut short, &dir);
    assert!(short.status().entries <= 9 && short.status().incomplete.contains(&IndexIncomplete::EntryLimit));
}

#[test]
fn regras_alteradas_removem_ou_percorrem_so_a_subarvore() {
    let t = TempDir::new("idx-regras");
    let r = t.path();
    for d in ["grande", "outra"] {
        for i in 0..5 {
            write(r, &format!("{d}/sub{i}/f.txt"), b"");
        }
    }
    let (_h, dir) = root_dir(r);
    let mut idx = ProjectIndex::new(false);
    drain(&mut idx, &dir);
    let before = idx.status().entries;
    // Excluir "grande": só a raiz é relida; a subárvore sai sem reler nada.
    write(r, ".gitignore", b"grande/\n");
    idx.mark_dirty_path(&b(r), &b(&r.join(".gitignore")));
    assert_eq!(drain(&mut idx, &dir), 1, "só a raiz é relida");
    assert_eq!(names(&idx.entries()), names(&oracle(r)));
    assert_eq!(idx.status().entries, before - 11 + 1, "grande sai (11 entradas) e o .gitignore entra");
    // Voltar a incluir: a raiz e só a subárvore de "grande" são lidas (1 + 6 pastas).
    fs::write(r.join(".gitignore"), b"").unwrap();
    idx.mark_dirty_path(&b(r), &b(&r.join(".gitignore")));
    assert_eq!(drain(&mut idx, &dir), 7, "só a subárvore que voltou é percorrida");
    assert_eq!(names(&idx.entries()), names(&oracle(r)));
    assert_eq!(idx.status().state, IndexState::Available);
}

#[test]
fn eventos_fora_das_pastas_indexadas_sao_descartados() {
    let t = TempDir::new("idx-eventos");
    let r = t.path();
    write(r, ".gitignore", b"target/\n");
    write(r, "target/x", b"");
    write(r, "src/a.rs", b"");
    let (_h, dir) = root_dir(r);
    let mut idx = ProjectIndex::new(false);
    drain(&mut idx, &dir);
    let rb = b(r);
    assert!(!idx.mark_dirty_path(&rb, &b(&r.join("target/x"))), "dentro de pasta excluída: descartado");
    assert!(!idx.mark_dirty_path(&rb, &b(&r.join(".git/index"))), "dentro de .git: descartado");
    assert!(!idx.mark_dirty_path(&rb, b"/outro/lugar/a.rs"), "fora da raiz: descartado");
    assert_eq!(idx.next_request(), None);
    write(r, "src/b.rs", b"");
    assert!(idx.mark_dirty_path(&rb, &b(&r.join("src/b.rs"))));
    assert_eq!(idx.status().state, IndexState::Available, "releitura incremental: continua disponível");
    assert_eq!(idx.status().pending_folders, 1);
    drain(&mut idx, &dir);
    assert!(idx.entries().iter().any(|(p, _)| p == b"src/b.rs"));
    // Perda de eventos: refaz tudo; construindo até terminar.
    idx.signal_loss();
    assert_eq!(idx.status().state, IndexState::Building, "depois de perda, nada aparece como atual");
    drain(&mut idx, &dir);
    assert_eq!(idx.status().state, IndexState::Available);
    // MustScanSubDirs: a subárvore.
    assert!(idx.must_scan_subdirs(&rb, &b(&r.join("src"))));
    assert_eq!(idx.status().state, IndexState::Building);
    assert_eq!(drain(&mut idx, &dir), 1);
    assert_eq!(idx.status().state, IndexState::Available);
}

#[test]
fn estados_incompleto_indisponivel_e_suspenso() {
    let t = TempDir::new("idx-estados");
    let r = t.path();
    write(r, "ok/a.rs", b"");
    write(r, "trancada/b.rs", b"");
    let mut big = b"*\n".to_vec();
    big.resize(300 * 1024, b'\n');
    write(r, "regras/.gitignore", &big);
    fs::set_permissions(r.join("trancada"), fs::Permissions::from_mode(0o000)).unwrap();
    let (_h, dir) = root_dir(r);
    let mut idx = ProjectIndex::new(false);
    drain(&mut idx, &dir);
    let s = idx.status();
    fs::set_permissions(r.join("trancada"), fs::Permissions::from_mode(0o755)).unwrap();
    assert_eq!(s.state, IndexState::Incomplete);
    assert!(s.incomplete.contains(&IndexIncomplete::UnreadFolders) && s.unread_folders == 1);
    assert!(s.incomplete.contains(&IndexIncomplete::RuleFile), ".gitignore grande demais: incompleto");
    // Tentar de novo com a pasta legível.
    idx.retry();
    drain(&mut idx, &dir);
    assert!(!idx.status().incomplete.contains(&IndexIncomplete::UnreadFolders));
    fs::remove_file(r.join("regras/.gitignore")).unwrap();
    idx.mark_dirty_path(&b(r), &b(&r.join("regras/.gitignore")));
    drain(&mut idx, &dir);
    assert_eq!(idx.status().state, IndexState::Available);
    // Suspenso por leitura presa (informado pelo adaptador).
    idx.set_suspended(true);
    let s = idx.status();
    assert_eq!((s.state, s.incomplete.first().copied()), (IndexState::Incomplete, Some(IndexIncomplete::VolumeNotResponding)));
    idx.set_suspended(false);
    assert_eq!(idx.status().state, IndexState::Available);
    // Pasta ampla: nunca percorre.
    let mut broad = ProjectIndex::new(true);
    assert!(broad.next_request().is_none());
    assert_eq!(broad.status().unavailable, Some(IndexUnavailable::BroadRoot));
    // Raiz apagada: indisponível.
    let t2 = TempDir::new("idx-raiz");
    let (_h2, dir2) = root_dir(t2.path());
    let mut gone = ProjectIndex::new(false);
    let req = gone.next_request().unwrap();
    fs::remove_dir_all(t2.path()).unwrap();
    gone.apply(req.run(&dir2));
    assert_eq!(gone.status().unavailable, Some(IndexUnavailable::RootUnavailable));
    // Fechar: resultado atrasado descartado.
    let t3 = TempDir::new("idx-fechar");
    let (_h3, dir3) = root_dir(t3.path());
    let mut closing = ProjectIndex::new(false);
    let req = closing.next_request().unwrap();
    closing.close();
    assert!(!closing.apply(req.run(&dir3)));
    assert_eq!(closing.status().unavailable, Some(IndexUnavailable::Closed));
}

#[test]
fn outro_volume_dentro_do_projeto_nao_e_percorrido() {
    let t = TempDir::new("idx-volume");
    let r = t.path();
    write(r, "a.rs", b"");
    fs::create_dir(r.join("montado")).unwrap();
    let dmg = t.path().join("../idx-vol.dmg");
    let ok = Command::new("hdiutil").args(["create", "-quiet", "-size", "8m", "-fs", "APFS", "-volname", "ORKAIDX"]).arg(&dmg).status().is_ok_and(|s| s.success())
        && Command::new("hdiutil").args(["attach", "-quiet", "-nobrowse", "-mountpoint"]).arg(r.join("montado")).arg(&dmg).status().is_ok_and(|s| s.success());
    if !ok {
        println!("E3: hdiutil indisponível; teste de outro volume não executado");
        return;
    }
    write(r, "montado/dentro.rs", b"");
    let (_h, dir) = root_dir(r);
    let mut idx = ProjectIndex::new(false);
    drain(&mut idx, &dir);
    let s = idx.status();
    let _ = Command::new("hdiutil").args(["detach", "-quiet", "-force"]).arg(r.join("montado")).status();
    let _ = fs::remove_file(&dmg);
    assert_eq!(s.other_volume_folders, 1);
    assert_eq!(s.state, IndexState::Available, "outro volume é regra, não falha");
    assert!(!idx.entries().iter().any(|(p, _)| p == b"montado/dentro.rs"));
}

/// Gerador determinístico (xorshift64).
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
    fn below(&mut self, n: usize) -> usize {
        (self.next() % n as u64) as usize
    }
    fn chance(&mut self, pct: u64) -> bool {
        self.next() % 100 < pct
    }
}

const RULES: &[&[u8]] = &[b"", b"*.o\n", b"d*/\n", b"f1*\n!f12\n", b"/x\nsub/\n", b"*\n!*.rs\n!*/\n", b"m*\n"];

fn all_dirs(root: &Path) -> Vec<PathBuf> {
    let mut out = vec![root.to_path_buf()];
    let mut i = 0;
    while i < out.len() {
        for e in fs::read_dir(&out[i]).unwrap().flatten() {
            if e.file_type().unwrap().is_dir() && e.file_name() != ".git" {
                out.push(e.path());
            }
        }
        i += 1;
    }
    out
}

#[test]
fn diferencial_com_regras_e_eventos_perdidos_duplicados_fora_de_ordem() {
    let seeds: u64 = std::env::var("ORKA_INDEX_SEEDS").ok().and_then(|s| s.parse().ok()).unwrap_or(40);
    let steps = 60;
    let (mut events_total, mut losses, mut rule_changes) = (0usize, 0usize, 0usize);
    for seed in 1..=seeds {
        let t = TempDir::new("idx-dif");
        let root = t.path().to_path_buf();
        let rootb = b(&root);
        for d in ["a", "b/c", "sub"] {
            fs::create_dir_all(root.join(d)).unwrap();
        }
        let (_h, dir) = root_dir(&root);
        let mut idx = ProjectIndex::new(false);
        let mut rng = Rng(seed.wrapping_mul(0x9E37_79B9_7F4A_7C15) | 1);
        drain(&mut idx, &dir);
        for step in 0..steps {
            let dirs = all_dirs(&root);
            let base = dirs[rng.below(dirs.len())].clone();
            let n = step;
            let mut touched: Vec<PathBuf> = Vec::new();
            let items: Vec<PathBuf> = fs::read_dir(&base).unwrap().flatten().map(|e| e.path()).filter(|p| p.file_name() != Some(OsStr::new(".gitignore"))).collect();
            match rng.below(9) {
                0 | 1 => {
                    let f = base.join(format!("f{}", 10 + n % 7));
                    fs::write(&f, b"x").unwrap();
                    touched.push(f);
                }
                2 => {
                    let d = base.join(format!("d{n}"));
                    fs::create_dir_all(&d).unwrap();
                    fs::write(d.join("m.rs"), b"").unwrap();
                    touched.push(d);
                }
                3 if !items.is_empty() => {
                    let from = items[rng.below(items.len())].clone();
                    let to_dir = dirs[rng.below(dirs.len())].clone();
                    let to = to_dir.join(format!("x{n}"));
                    if !to.starts_with(&from) && fs::rename(&from, &to).is_ok() {
                        touched.push(from);
                        touched.push(to);
                    }
                }
                4 if !items.is_empty() => {
                    let p = items[rng.below(items.len())].clone();
                    if p.is_dir() { fs::remove_dir_all(&p).unwrap() } else { fs::remove_file(&p).unwrap() }
                    touched.push(p);
                }
                5 | 6 => {
                    // .gitignore: escrever (no mesmo arquivo) ou apagar.
                    let gi = base.join(".gitignore");
                    let rules = RULES[rng.below(RULES.len())];
                    if rules.is_empty() {
                        let _ = fs::remove_file(&gi);
                    } else {
                        fs::write(&gi, rules).unwrap();
                    }
                    rule_changes += 1;
                    touched.push(gi);
                }
                7 => {
                    let f = base.join(format!("a{n}.o"));
                    fs::write(&f, b"").unwrap();
                    touched.push(f);
                }
                _ => {}
            }
            let mut events: Vec<Vec<u8>> = Vec::new();
            let mut lost = false;
            for p in &touched {
                if rng.chance(20) {
                    lost = true;
                    continue;
                }
                events.push(b(p));
                if rng.chance(20) {
                    events.push(b(p));
                }
                // Marcador errado: um aviso para a pasta pai em vez do item.
                if rng.chance(10)
                    && let Some(parent) = p.parent()
                {
                    events.push(b(parent));
                }
            }
            for i in (1..events.len()).rev() {
                events.swap(i, rng.below(i + 1));
            }
            events_total += events.len();
            for e in &events {
                idx.mark_dirty_path(&rootb, e);
            }
            if lost {
                losses += 1;
                idx.signal_loss();
            }
            drain(&mut idx, &dir);
            assert_eq!(names(&idx.entries()), names(&oracle(&root)), "semente {seed}, passo {step}");
            let s = idx.status();
            assert_eq!(s.state, IndexState::Available, "semente {seed}, passo {step}: {s:?}");
            assert_eq!(s.entries, idx.entries().len());
        }
        idx.close();
    }
    println!("E3 | diferencial do índice | {seeds} sementes × {steps} passos; {events_total} eventos; {losses} perdas; {rule_changes} mudanças de .gitignore; igual ao percurso completo em todos os passos");
}
