//! Bloco 8, parte 2, E4 (ADR 0007, Q8): consulta por nome no índice.
//!
//! - Só arquivos e links nos resultados (pastas consomem o limite do índice, mas não
//!   aparecem); excluídos e ocultados pelo Puga fora.
//! - Correspondência por subsequência, sem diferenciar maiúsculas, NFC ou NFD.
//! - Pontuação: nome antes de caminho, começo do nome, começo de palavra, contíguo.
//!   Desempate: caminho mais curto, depois a ordem dos bytes.
//! - Limite de resultados e total; cancelamento por uma consulta mais nova; índice
//!   indisponível não devolve nada; a tabela acompanha mudanças.

mod common;

use std::sync::atomic::{AtomicUsize, Ordering};
use std::fs;
use std::os::fd::OwnedFd;
use std::os::unix::ffi::OsStrExt;
use std::path::Path;
use std::time::Instant;

use common::TempDir;
use orka_core::project::index::ProjectIndex;
use orka_core::project::listing::{Entry, EntryKind};
use orka_core::project::quick_open::{self, MAX_RESULTS, Query};
use orka_core::project::root::{RootCheck, RootHandle};
use orka_core::project::{FolderId, ListResult};

fn root_dir(path: &Path) -> (RootHandle, OwnedFd) {
    let mut h = RootHandle::open(path.as_os_str().as_bytes()).expect("raiz");
    let RootCheck::Found { dir, .. } = h.check() else { panic!("raiz não conferida") };
    (h, dir)
}

fn drain(idx: &mut ProjectIndex, dir: &OwnedFd) {
    while let Some(r) = idx.next_request() {
        idx.apply(r.run(dir));
    }
}

fn write(root: &Path, path: &str) {
    let p = root.join(path);
    fs::create_dir_all(p.parent().unwrap()).unwrap();
    fs::write(p, b"").unwrap();
}

fn q(idx: &mut ProjectIndex, text: &str) -> Vec<String> {
    idx.query(&[text.as_bytes()], MAX_RESULTS, &|| false).paths.iter().map(|p| String::from_utf8_lossy(p).into_owned()).collect()
}

#[test]
fn resultados_ordem_e_desempate() {
    let t = TempDir::new("qo-ordem");
    let r = t.path();
    for p in [
        "src/main.rs",
        "src/domain/main_router.rs",
        "docs/manual.md",
        "main/x.rs",
        "ProjectTree.swift",
        "propertylist.swift",
        "a/b/c/d/main.rs",
        "target/main.rs",
        ".git/main",
        "z.rs",
    ] {
        write(r, p);
    }
    fs::write(r.join(".gitignore"), b"target/\n").unwrap();
    let (_h, dir) = root_dir(r);
    let mut idx = ProjectIndex::new(false);
    drain(&mut idx, &dir);
    let res = q(&mut idx, "main");
    assert!(!res.iter().any(|p| p == "main" || p == "src" || p == "a/b/c/d"), "pastas fora dos resultados: {res:?}");
    assert!(!res.iter().any(|p| p.starts_with("target/") || p.starts_with(".git")), "excluídos e .git fora: {res:?}");
    // Nome antes de caminho; empate pelo caminho mais curto.
    assert_eq!(&res[..2], &["src/main.rs", "a/b/c/d/main.rs"], "{res:?}");
    assert!(res.iter().position(|p| p == "main/x.rs").unwrap() > res.iter().position(|p| p == "src/domain/main_router.rs").unwrap(), "nome antes de caminho: {res:?}");
    // Começo de palavra (mudança de caixa).
    assert_eq!(q(&mut idx, "pt")[0], "ProjectTree.swift");
    // Sem diferenciar maiúsculas.
    assert_eq!(q(&mut idx, "MAINROU")[0], "src/domain/main_router.rs");
    // Nada casa.
    assert!(q(&mut idx, "qqq").is_empty());
    assert!(q(&mut idx, "").is_empty(), "consulta vazia: nada do índice");
    // Desempate pela ordem dos bytes no mesmo tamanho.
    write(r, "y.rs");
    idx.mark_dirty_path(r.as_os_str().as_bytes(), r.join("y.rs").as_os_str().as_bytes());
    drain(&mut idx, &dir);
    let rs = q(&mut idx, "rs");
    let pos = |p: &str| rs.iter().position(|x| x == p).unwrap();
    assert!(pos("y.rs") < pos("z.rs"), "empate: ordem dos bytes ({rs:?})");
}

#[test]
fn nfc_nfd_e_bytes() {
    let t = TempDir::new("qo-unicode");
    let r = t.path();
    write(r, "cafe\u{301}.txt"); // NFD no disco
    write(r, "\u{c9}bano.md");
    let (_h, dir) = root_dir(r);
    let mut idx = ProjectIndex::new(false);
    drain(&mut idx, &dir);
    let nfc = "caf\u{e9}";
    let nfd = "cafe\u{301}";
    // Só NFC não casa com o nome em NFD; com as duas formas (como o Swift manda), casa.
    assert!(idx.query(&[nfc.as_bytes()], 10, &|| false).paths.is_empty());
    let both = idx.query(&[nfc.as_bytes(), nfd.as_bytes()], 10, &|| false);
    assert_eq!(both.paths, vec!["cafe\u{301}.txt".as_bytes().to_vec()], "bytes do disco devolvidos (RB4)");
    // Maiúscula fora do ASCII.
    assert_eq!(idx.query(&["\u{e9}b".as_bytes()], 10, &|| false).paths.len(), 1);
}

#[test]
fn limite_total_cancelamento_e_tabela() {
    let t = TempDir::new("qo-limite");
    let r = t.path();
    for i in 0..250 {
        write(r, &format!("d{}/arquivo-{i}.rs", i % 5));
    }
    let (_h, dir) = root_dir(r);
    let mut idx = ProjectIndex::new(false);
    drain(&mut idx, &dir);
    let res = idx.query(&[b"arq"], MAX_RESULTS, &|| false);
    assert_eq!((res.total, res.paths.len(), res.cancelled), (250, MAX_RESULTS, false), "100 mostrados de 250");
    // Cancelamento: uma consulta mais nova chegou.
    let calls = AtomicUsize::new(0);
    let c = idx.query(&[b"arq"], MAX_RESULTS, &|| {
        calls.fetch_add(1, Ordering::Relaxed);
        true
    });
    assert!(c.cancelled && c.paths.is_empty() && calls.load(Ordering::Relaxed) >= 1);
    // A tabela acompanha mudanças.
    write(r, "d0/novo-arquivo.rs");
    idx.mark_dirty_path(r.as_os_str().as_bytes(), r.join("d0/novo-arquivo.rs").as_os_str().as_bytes());
    drain(&mut idx, &dir);
    assert_eq!(idx.query(&[b"novo"], 10, &|| false).paths, vec![b"d0/novo-arquivo.rs".to_vec()]);
    // Índice indisponível ou encerrado: nada.
    let mut broad = ProjectIndex::new(true);
    assert_eq!(broad.query(&[b"a"], 10, &|| false).total, 0);
    idx.close();
    assert_eq!(idx.query(&[b"arq"], 10, &|| false).total, 0);
}

#[test]
fn ordenar_documentos_abertos() {
    let query = Query::new(&[b"main"]);
    let paths: Vec<&[u8]> = vec![b"/Users/x/externo/main.c", b"src/main.rs", b"README.md"];
    let starts = vec![17, 4, 0];
    let ranked = quick_open::rank_paths(&query, &paths, &starts);
    assert_eq!(ranked.iter().map(|(_, i)| *i).collect::<Vec<_>>(), vec![1, 0], "casam só os dois; o caminho mais curto primeiro");
}

/// Índice sintético de 100 mil arquivos (sem disco), para o custo da consulta.
fn synthetic(n_dirs: usize, per_dir: usize) -> ProjectIndex {
    let mut idx = ProjectIndex::new(false);
    let mut id = 0u64;
    let mut next_id = || {
        id += 1;
        id
    };
    let root_req = idx.next_request().unwrap();
    let dirs: Vec<Entry> = (0..n_dirs).map(|d| Entry { name: format!("modulo_{d}").into_bytes(), kind: EntryKind::Directory, file_id: next_id() }).collect();
    idx.apply(ListResult::new(root_req.generation, root_req.folder, root_req.seq, Ok(dirs)));
    while let Some(req) = idx.next_request() {
        let d = String::from_utf8_lossy(&req.components[0]).into_owned();
        let files: Vec<Entry> = (0..per_dir).map(|f| Entry { name: format!("{d}_ArquivoFonte{f}.rs").into_bytes(), kind: EntryKind::File, file_id: next_id() }).collect();
        idx.apply(ListResult::new(req.generation, FolderId::from_raw(req.folder.raw()), req.seq, Ok(files)));
    }
    idx
}

#[test]
fn custo_da_consulta_em_100_mil() {
    let mut idx = synthetic(1000, 100);
    assert_eq!(idx.status().files, 100_000);
    let t0 = Instant::now();
    let first = idx.query(&[b"af"], MAX_RESULTS, &|| false);
    let build = t0.elapsed();
    let mut times = Vec::new();
    for text in ["m", "mo", "mod", "modulo_9", "af99", "arqfonte", "zzz", "modulo_999_arquivofonte99.rs"] {
        let t = Instant::now();
        let r = idx.query(&[text.as_bytes()], MAX_RESULTS, &|| false);
        times.push(t.elapsed().as_secs_f64() * 1000.0);
        assert!(r.paths.len() <= MAX_RESULTS);
    }
    times.sort_by(|a, b| a.partial_cmp(b).unwrap());
    println!(
        "E4 | consulta em 100 mil (núcleo, {}): primeira com a tabela {:.1} ms ({} resultados de {}); demais: mediana {:.1} ms, máxima {:.1} ms",
        if cfg!(debug_assertions) { "depuração" } else { "otimizado" },
        build.as_secs_f64() * 1000.0,
        first.paths.len(),
        first.total,
        times[times.len() / 2],
        times[times.len() - 1]
    );
}
