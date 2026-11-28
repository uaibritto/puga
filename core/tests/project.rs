//! Bloco 8, P1: projeto no núcleo (ADR 0006). Listagem (T1), modelo e reconciliação
//! (T4), filtragem em bytes (§5.2), geração (T5), pastas amplas e orçamento (D7, §6.2),
//! raiz com identidade (T6, A2) e o teste diferencial do RB1.

mod common;

use std::collections::BTreeMap;
use std::ffi::OsStr;
use std::fs;
use std::os::fd::OwnedFd;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::{MetadataExt, PermissionsExt};
use std::path::{Path, PathBuf};

use common::TempDir;
use orka_core::project::budget::{self, DescriptorBudget};
use orka_core::project::listing::{self, Entry, EntryKind, ListError};
use orka_core::project::root::{RootCheck, RootHandle, RootOpenError};
use orka_core::project::{FolderId, ModelError, Observation, Project, ROOT, broad};

fn b(p: &Path) -> Vec<u8> {
    p.as_os_str().as_bytes().to_vec()
}

fn root_dir(path: &Path) -> (RootHandle, OwnedFd) {
    let mut h = RootHandle::open(&b(path)).expect("raiz");
    let RootCheck::Found { dir, .. } = h.check() else { panic!("raiz não conferida") };
    (h, dir)
}

/// Roda os pedidos pendentes e aplica os resultados num lote.
fn sync(p: &mut Project, dir: &OwnedFd, bud: &mut DescriptorBudget) -> orka_core::project::Changes {
    let results: Vec<_> = p.take_requests().iter().map(|r| r.run(dir)).collect();
    p.apply(results, bud)
}

fn names(p: &Project, id: FolderId) -> Vec<Vec<u8>> {
    let mut v: Vec<Vec<u8>> = p.entries(id).expect("listada").into_iter().map(|e| e.name.clone()).collect();
    v.sort();
    v
}

// --- T1: listagem --------------------------------------------------------------------

#[test]
fn listagem_nomes_tipos_identificadores_e_links_nao_seguidos() {
    let t = TempDir::new("proj-list");
    fs::create_dir(t.path().join("pasta")).unwrap();
    fs::write(t.path().join("arquivo.rs"), b"x").unwrap();
    std::os::unix::fs::symlink(t.path().join("pasta"), t.path().join("link-pasta")).unwrap();
    std::os::unix::fs::symlink(t.path().join("arquivo.rs"), t.path().join("link-arquivo")).unwrap();
    let (_h, dir) = root_dir(t.path());
    let entries = listing::list(&dir, &[]).unwrap();
    let by: BTreeMap<Vec<u8>, &Entry> = entries.iter().map(|e| (e.name.clone(), e)).collect();
    assert_eq!(by.len(), 4);
    assert_eq!(by[&b"pasta".to_vec()].kind, EntryKind::Directory);
    assert_eq!(by[&b"arquivo.rs".to_vec()].kind, EntryKind::File);
    assert_eq!(by[&b"link-pasta".to_vec()].kind, EntryKind::Symlink);
    assert_eq!(by[&b"link-arquivo".to_vec()].kind, EntryKind::Symlink);
    for e in &entries {
        let ino = fs::symlink_metadata(t.path().join(OsStr::from_bytes(&e.name))).unwrap().ino();
        assert_eq!(e.file_id, ino, "identificador de {:?}", String::from_utf8_lossy(&e.name));
    }
    // Um link no caminho nunca é atravessado.
    assert_eq!(listing::list(&dir, &[b"link-pasta".to_vec()]), Err(ListError::NotADirectory));
    assert_eq!(listing::list(&dir, &[b"arquivo.rs".to_vec()]), Err(ListError::NotADirectory));
}

#[test]
fn erro_nunca_vira_pasta_vazia() {
    let t = TempDir::new("proj-erros");
    fs::create_dir(t.path().join("vazia")).unwrap();
    fs::create_dir(t.path().join("trancada")).unwrap();
    fs::write(t.path().join("trancada/x"), b"x").unwrap();
    fs::set_permissions(t.path().join("trancada"), fs::Permissions::from_mode(0o000)).unwrap();
    let (_h, dir) = root_dir(t.path());
    assert_eq!(listing::list(&dir, &[b"vazia".to_vec()]), Ok(vec![]));
    assert_eq!(listing::list(&dir, &[b"trancada".to_vec()]), Err(ListError::PermissionDenied));
    assert_eq!(listing::list(&dir, &[b"nao-existe".to_vec()]), Err(ListError::NotFound));
    fs::set_permissions(t.path().join("trancada"), fs::Permissions::from_mode(0o755)).unwrap();
    // Pasta apagada entre conhecer e listar: erro, não lista vazia.
    fs::create_dir_all(t.path().join("some/dentro")).unwrap();
    fs::remove_dir_all(t.path().join("some")).unwrap();
    assert_eq!(listing::list(&dir, &[b"some".to_vec(), b"dentro".to_vec()]), Err(ListError::NotFound));
}

#[test]
fn erro_de_listagem_no_modelo_tem_estado_proprio() {
    let t = TempDir::new("proj-erro-modelo");
    fs::create_dir(t.path().join("p")).unwrap();
    fs::write(t.path().join("p/a"), b"x").unwrap();
    let (_h, dir) = root_dir(t.path());
    let mut bud = DescriptorBudget::new(0);
    let mut p = Project::new(false, &mut bud);
    sync(&mut p, &dir, &mut bud);
    let id = p.expand(ROOT, b"p", &mut bud).unwrap();
    sync(&mut p, &dir, &mut bud);
    assert_eq!(names(&p, id), [b"a".to_vec()]);
    fs::set_permissions(t.path().join("p"), fs::Permissions::from_mode(0o000)).unwrap();
    p.mark_dirty(id);
    let ch = sync(&mut p, &dir, &mut bud);
    fs::set_permissions(t.path().join("p"), fs::Permissions::from_mode(0o755)).unwrap();
    assert_eq!(ch.errors, vec![(id, ListError::PermissionDenied)]);
    assert!(p.entries(id).is_none(), "em erro, nunca a lista antiga nem vazia");
    assert_eq!(p.error(id), Some(&ListError::PermissionDenied));
    p.mark_dirty(id);
    sync(&mut p, &dir, &mut bud);
    assert_eq!(p.error(id), None);
    assert_eq!(names(&p, id), [b"a".to_vec()]);
}

// --- Modelo e reconciliação (T4) -----------------------------------------------------

#[test]
fn expandir_so_pastas() {
    let t = TempDir::new("proj-expandir");
    fs::create_dir(t.path().join("d")).unwrap();
    fs::write(t.path().join("f"), b"x").unwrap();
    std::os::unix::fs::symlink(t.path().join("d"), t.path().join("l")).unwrap();
    let (_h, dir) = root_dir(t.path());
    let mut bud = DescriptorBudget::new(0);
    let mut p = Project::new(false, &mut bud);
    let ch = sync(&mut p, &dir, &mut bud);
    assert!(ch.folders[0].first_listing);
    assert_eq!(p.expand(ROOT, b"f", &mut bud), Err(ModelError::NotExpandable));
    assert_eq!(p.expand(ROOT, b"l", &mut bud), Err(ModelError::NotExpandable), "link para pasta não é expansível");
    assert_eq!(p.expand(ROOT, b"nada", &mut bud), Err(ModelError::NoSuchEntry));
    let d = p.expand(ROOT, b"d", &mut bud).unwrap();
    assert_eq!(p.components(d), Some(vec![b"d".to_vec()]));
    assert_eq!(p.collapse(ROOT, &mut bud), Err(ModelError::Root));
}

#[test]
fn criar_remover_renomear_e_substituir() {
    let t = TempDir::new("proj-diff");
    fs::write(t.path().join("a.rs"), b"1").unwrap();
    fs::write(t.path().join("b.rs"), b"2").unwrap();
    fs::write(t.path().join("c.rs"), b"3").unwrap();
    let (_h, dir) = root_dir(t.path());
    let mut bud = DescriptorBudget::new(0);
    let mut p = Project::new(false, &mut bud);
    sync(&mut p, &dir, &mut bud);
    fs::write(t.path().join("novo.rs"), b"4").unwrap();
    fs::remove_file(t.path().join("a.rs")).unwrap();
    fs::rename(t.path().join("b.rs"), t.path().join("b2.rs")).unwrap();
    // Salvamento atômico: temporário + troca de nome (identificador novo, mesmo nome).
    fs::write(t.path().join(".c.tmp"), b"33").unwrap();
    fs::rename(t.path().join(".c.tmp"), t.path().join("c.rs")).unwrap();
    let root = b(t.path());
    for name in ["novo.rs", "a.rs", "b.rs", "b2.rs", "c.rs", ".c.tmp"] {
        assert!(p.mark_dirty_path(&root, &b(&t.path().join(name))));
    }
    let ch = sync(&mut p, &dir, &mut bud);
    assert_eq!(ch.folders.len(), 1, "as marcas da mesma pasta viram uma releitura só");
    let fc = &ch.folders[0];
    assert_eq!(fc.created, [b"novo.rs".to_vec()]);
    assert_eq!(fc.removed, [b"a.rs".to_vec()]);
    assert_eq!(fc.renamed, [(b"b.rs".to_vec(), b"b2.rs".to_vec())]);
    assert_eq!(fc.replaced, [b"c.rs".to_vec()], "mesmo nome, identificador novo: substituição, não remoção");
}

#[test]
fn renomear_e_mover_pasta_conhecida_preserva_o_no() {
    let t = TempDir::new("proj-mover");
    fs::create_dir_all(t.path().join("a/sub/fundo")).unwrap();
    fs::create_dir(t.path().join("b")).unwrap();
    let (_h, dir) = root_dir(t.path());
    let mut bud = DescriptorBudget::new(0);
    let mut p = Project::new(false, &mut bud);
    sync(&mut p, &dir, &mut bud);
    let a = p.expand(ROOT, b"a", &mut bud).unwrap();
    let bb = p.expand(ROOT, b"b", &mut bud).unwrap();
    sync(&mut p, &dir, &mut bud);
    let sub = p.expand(a, b"sub", &mut bud).unwrap();
    sync(&mut p, &dir, &mut bud);
    let fundo = p.expand(sub, b"fundo", &mut bud).unwrap();
    sync(&mut p, &dir, &mut bud);
    // Renomear dentro da mesma pasta.
    fs::rename(t.path().join("a/sub"), t.path().join("a/sub2")).unwrap();
    p.mark_dirty(a);
    sync(&mut p, &dir, &mut bud);
    assert_eq!(p.child(a, b"sub2"), Some(sub));
    assert_eq!(p.child(sub, b"fundo"), Some(fundo), "a expansão abaixo acompanha");
    // Mover para outra pasta conhecida: os dois avisos no mesmo lote.
    fs::rename(t.path().join("a/sub2"), t.path().join("b/sub")).unwrap();
    p.mark_dirty(a);
    p.mark_dirty(bb);
    let ch = sync(&mut p, &dir, &mut bud);
    assert_eq!(ch.moved, [sub]);
    assert_eq!(p.child(bb, b"sub"), Some(sub));
    assert_eq!(p.child(a, b"sub2"), None);
    assert_eq!(p.components(fundo), Some(vec![b"b".to_vec(), b"sub".to_vec(), b"fundo".to_vec()]));
    assert!(p.is_expanded(fundo));
    // Substituir a pasta (outro identificador no mesmo nome): o nó antigo sai.
    fs::remove_dir_all(t.path().join("b/sub")).unwrap();
    fs::create_dir(t.path().join("b/sub")).unwrap();
    p.mark_dirty(bb);
    let ch = sync(&mut p, &dir, &mut bud);
    assert!(ch.dropped.contains(&sub) && ch.dropped.contains(&fundo));
    assert_eq!(p.child(bb, b"sub"), None);
}

// --- Filtragem (§5.2) ------------------------------------------------------------------

#[test]
fn filtragem_compara_bytes_e_descarta_o_desconhecido() {
    let t = TempDir::new("proj-filtro");
    fs::create_dir_all(t.path().join("x/y/z")).unwrap();
    fs::create_dir(t.path().join("w")).unwrap();
    let (_h, dir) = root_dir(t.path());
    let mut bud = DescriptorBudget::new(0);
    let mut p = Project::new(false, &mut bud);
    sync(&mut p, &dir, &mut bud);
    let x = p.expand(ROOT, b"x", &mut bud).unwrap();
    sync(&mut p, &dir, &mut bud);
    let root = b(t.path());
    // Fora da raiz, inclusive com o mesmo prefixo de bytes: descartado.
    assert!(!p.mark_dirty_path(&root, b"/outro/lugar"));
    let mut sibling = root.clone();
    sibling.extend_from_slice(b"-irma/x");
    assert!(!p.mark_dirty_path(&root, &sibling));
    // Dentro de uma pasta não expandida: nada é conhecido, descartado.
    assert!(!p.mark_dirty_path(&root, &b(&t.path().join("x/y/z/arquivo"))));
    assert!(!p.mark_dirty_path(&root, &b(&t.path().join("w/arquivo"))));
    assert!(p.take_requests().is_empty(), "nada marcado pelos eventos descartados");
    // Item numa pasta conhecida: marca a pasta que o contém.
    assert!(p.mark_dirty_path(&root, &b(&t.path().join("x/novo"))));
    let reqs = p.take_requests();
    assert_eq!(reqs.iter().map(|r| r.folder).collect::<Vec<_>>(), [x]);
    p.apply(reqs.iter().map(|r| r.run(&dir)).collect(), &mut bud); // regra A: sem pedido pendente
    // A própria pasta conhecida (renomeada, apagada): marca ela e a pai.
    assert!(p.mark_dirty_path(&root, &b(&t.path().join("x"))));
    let mut got: Vec<FolderId> = p.take_requests().iter().map(|r| r.folder).collect();
    got.sort();
    assert_eq!(got, [ROOT, x]);
}

// --- Geração e encerramento (T5) ------------------------------------------------------

#[test]
fn resultados_que_nao_valem_mais_sao_descartados() {
    let t = TempDir::new("proj-geracao");
    fs::create_dir(t.path().join("d")).unwrap();
    let (_h, dir) = root_dir(t.path());
    let mut bud = DescriptorBudget::new(10);
    let mut p = Project::new(true, &mut bud);
    let mut other = Project::new(false, &mut bud);
    assert_ne!(p.generation(), other.generation());
    // Geração de outro projeto.
    let reqs = other.take_requests();
    let ch = p.apply(reqs.iter().map(|r| r.run(&dir)).collect(), &mut bud);
    assert_eq!(ch.discarded, 1);
    sync(&mut p, &dir, &mut bud);
    // Resultado de pasta recolhida (pasta ampla: saiu do modelo).
    let d = p.expand(ROOT, b"d", &mut bud).unwrap();
    let reqs = p.take_requests();
    p.collapse(d, &mut bud).unwrap();
    let ch = p.apply(reqs.iter().map(|r| r.run(&dir)).collect(), &mut bud);
    assert_eq!(ch.discarded, 1);
    // Regra A (P7): com uma listagem pendente, a pasta não é pedida de novo; o resultado
    // pendente é aplicado, e o mesmo resultado entregue de novo é descartado.
    p.mark_dirty(ROOT);
    let pending = p.take_requests();
    p.mark_dirty(ROOT);
    assert!(p.take_requests().is_empty(), "nenhum segundo pedido com o primeiro pendente");
    assert_eq!(p.apply(pending.iter().map(|r| r.run(&dir)).collect(), &mut bud).discarded, 0);
    assert_eq!(p.apply(pending.iter().map(|r| r.run(&dir)).collect(), &mut bud).discarded, 1);
    let reread = p.take_requests();
    assert_eq!(reread.len(), 1, "marcada durante a pendência: relida depois");
    p.apply(reread.iter().map(|r| r.run(&dir)).collect(), &mut bud);
    // Projeto encerrado: nada mais é aplicado e o orçamento volta.
    p.mark_dirty(ROOT);
    let late = p.take_requests();
    p.close(&mut bud);
    other.close(&mut bud);
    assert_eq!(p.apply(late.iter().map(|r| r.run(&dir)).collect(), &mut bud).discarded, 1);
    assert_eq!(bud.in_use(), 0);
    assert!(!p.mark_dirty(ROOT));
}

// --- Pastas amplas e orçamento (D7, C5.2, §6.2) ----------------------------------------

#[test]
fn pasta_ampla_recolher_descarta_descendentes() {
    let t = TempDir::new("proj-ampla");
    fs::create_dir_all(t.path().join("a/b/c")).unwrap();
    let (_h, dir) = root_dir(t.path());
    let mut bud = DescriptorBudget::new(10);
    let mut p = Project::new(true, &mut bud);
    sync(&mut p, &dir, &mut bud);
    let a = p.expand(ROOT, b"a", &mut bud).unwrap();
    sync(&mut p, &dir, &mut bud);
    let bb = p.expand(a, b"b", &mut bud).unwrap();
    sync(&mut p, &dir, &mut bud);
    assert_eq!(bud.in_use(), 3);
    let gone = p.collapse(a, &mut bud).unwrap();
    assert!(gone.contains(&a) && gone.contains(&bb));
    assert_eq!(p.folder_count(), 1, "só a raiz fica");
    assert_eq!(bud.in_use(), 1, "observadores devolvidos");
    // Expandir de novo exige nova leitura.
    let a2 = p.expand(ROOT, b"a", &mut bud).unwrap();
    assert!(p.entries(a2).is_none());
    assert_eq!(p.take_requests().len(), 1);
    // Projeto comum: recolher só tira a expansão.
    let mut c = Project::new(false, &mut bud);
    sync(&mut c, &dir, &mut bud);
    let ca = c.expand(ROOT, b"a", &mut bud).unwrap();
    sync(&mut c, &dir, &mut bud);
    c.collapse(ca, &mut bud).unwrap();
    assert!(!c.is_expanded(ca) && c.entries(ca).is_some());
    p.close(&mut bud);
    c.close(&mut bud);
    assert_eq!(bud.in_use(), 0);
}

#[test]
fn orcamento_esgotado_marca_e_atualizar() {
    let t = TempDir::new("proj-orcamento");
    fs::create_dir(t.path().join("a")).unwrap();
    fs::create_dir(t.path().join("b")).unwrap();
    let (_h, dir) = root_dir(t.path());
    let mut bud = DescriptorBudget::new(2);
    let mut p = Project::new(true, &mut bud);
    sync(&mut p, &dir, &mut bud);
    let a = p.expand(ROOT, b"a", &mut bud).unwrap();
    let bb = p.expand(ROOT, b"b", &mut bud).unwrap();
    sync(&mut p, &dir, &mut bud);
    assert_eq!(p.observation(a), Some(Observation::Observed));
    assert_eq!(p.observation(bb), Some(Observation::NotObserved), "além do orçamento: não observada, nunca outro mecanismo");
    assert!(p.entries(bb).is_some(), "listada normalmente");
    // Atualizar sem descritor livre: relê e mantém a marca.
    p.refresh(bb).unwrap();
    sync(&mut p, &dir, &mut bud);
    assert_eq!(p.observation(bb), Some(Observation::NotObserved));
    // Liberar um descritor não tira a marca sozinho.
    p.collapse(a, &mut bud).unwrap();
    assert_eq!(p.observation(bb), Some(Observation::NotObserved));
    // Atualizar com descritor livre: a marca sai ao terminar a releitura.
    p.refresh(bb).unwrap();
    sync(&mut p, &dir, &mut bud);
    assert_eq!(p.observation(bb), Some(Observation::Observed));
    p.close(&mut bud);
    assert_eq!(bud.in_use(), 0);
}

#[test]
fn formula_do_orcamento() {
    assert_eq!(budget::kqueue_budget(256, 265), 0, "nunca negativo");
    assert_eq!(budget::kqueue_budget(300, 265), 35);
    assert_eq!(budget::kqueue_budget(1289, 265), 1024);
    assert_eq!(budget::kqueue_budget(2048, 265), 1024);
    let eff = budget::effective_limit();
    assert!(eff > 0 && eff <= 10240 || eff > 0, "limite efetivo lido: {eff}");
}

// --- Perdas e MustScanSubDirs (RB1, RB5) ----------------------------------------------

#[test]
fn perda_rele_tudo_e_verifica_a_arvore() {
    let t = TempDir::new("proj-perda");
    fs::create_dir_all(t.path().join("a/b")).unwrap();
    let (_h, dir) = root_dir(t.path());
    let mut bud = DescriptorBudget::new(0);
    let mut p = Project::new(false, &mut bud);
    sync(&mut p, &dir, &mut bud);
    let a = p.expand(ROOT, b"a", &mut bud).unwrap();
    sync(&mut p, &dir, &mut bud);
    let bb = p.expand(a, b"b", &mut bud).unwrap();
    sync(&mut p, &dir, &mut bud);
    p.signal_loss();
    assert!(p.is_verifying_all());
    let reqs = p.take_requests();
    assert_eq!(reqs.len(), 3);
    assert!(p.is_verifying_all(), "continua verificando enquanto há releituras");
    p.apply(reqs.iter().map(|r| r.run(&dir)).collect(), &mut bud);
    assert!(!p.is_verifying_all());
    // MustScanSubDirs: a subárvore conhecida a partir da pasta mais funda do caminho.
    assert!(p.must_scan_subdirs(&b(t.path()), &b(&t.path().join("a/desconhecida/x"))));
    let mut got: Vec<FolderId> = p.take_requests().iter().map(|r| r.folder).collect();
    got.sort();
    assert_eq!(got, [a, bb]);
}

// --- Teste diferencial (RB1) -------------------------------------------------------------

/// Gerador determinístico (xorshift), para reproduzir cada sequência pela semente.
struct Rng(u64);
impl Rng {
    fn next(&mut self) -> u64 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        self.0
    }
    fn below(&mut self, n: usize) -> usize {
        (self.next() % n as u64) as usize
    }
    fn chance(&mut self, pct: u64) -> bool {
        self.next() % 100 < pct
    }
}

/// Verdade do disco para uma pasta: nome, tipo e identificador, sem seguir links.
fn truth(path: &Path) -> Vec<(Vec<u8>, EntryKind, u64)> {
    let mut v: Vec<_> = fs::read_dir(path)
        .unwrap()
        .map(|e| {
            let e = e.unwrap();
            let m = fs::symlink_metadata(e.path()).unwrap();
            let kind = if m.file_type().is_symlink() {
                EntryKind::Symlink
            } else if m.is_dir() {
                EntryKind::Directory
            } else if m.is_file() {
                EntryKind::File
            } else {
                EntryKind::Other
            };
            (e.file_name().as_bytes().to_vec(), kind, m.ino())
        })
        .collect();
    v.sort();
    v
}

fn model_view(p: &Project, id: FolderId) -> Vec<(Vec<u8>, EntryKind, u64)> {
    let mut v: Vec<_> = p.entries(id).unwrap().into_iter().map(|e| (e.name.clone(), e.kind, e.file_id)).collect();
    v.sort();
    v
}

fn known_folders(p: &Project) -> Vec<FolderId> {
    let mut out = vec![ROOT];
    let mut i = 0;
    while i < out.len() {
        let id = out[i];
        if let Some(entries) = p.entries(id) {
            for e in entries {
                if let Some(c) = p.child(id, &e.name) {
                    out.push(c);
                }
            }
        }
        i += 1;
    }
    out
}

fn path_of(root: &Path, p: &Project, id: FolderId) -> PathBuf {
    let mut path = root.to_path_buf();
    for c in p.components(id).unwrap() {
        path.push(OsStr::from_bytes(&c));
    }
    path
}

#[test]
fn diferencial_eventos_perdidos_duplicados_fora_de_ordem() {
    let seeds: u64 = std::env::var("ORKA_PROJECT_SEEDS").ok().and_then(|s| s.parse().ok()).unwrap_or(24);
    let steps = 60;
    let mut total_events = 0usize;
    let mut total_losses = 0usize;
    for seed in 1..=seeds {
        let t = TempDir::new("proj-dif");
        let root = t.path().to_path_buf();
        let rootb = b(&root);
        for d in ["a", "b", "a/c"] {
            fs::create_dir_all(root.join(d)).unwrap();
        }
        let (_h, dir) = root_dir(&root);
        let mut bud = DescriptorBudget::new(0);
        let mut p = Project::new(false, &mut bud);
        let mut rng = Rng(seed.wrapping_mul(0x9E37_79B9_7F4A_7C15) | 1);
        let mut n = 0u32;
        sync(&mut p, &dir, &mut bud);
        for step in 0..steps {
            // Pastas conhecidas e listadas (onde as mudanças acontecem).
            let known: Vec<FolderId> = known_folders(&p).into_iter().filter(|id| p.entries(*id).is_some()).collect();
            let at = known[rng.below(known.len())];
            let base = path_of(&root, &p, at);
            let items: Vec<(Vec<u8>, EntryKind)> = truth(&base).into_iter().map(|(n, k, _)| (n, k)).collect();
            n += 1;
            let mut touched: Vec<PathBuf> = Vec::new();
            match rng.below(8) {
                0 => {
                    let f = base.join(format!("f{n}"));
                    fs::write(&f, b"x").unwrap();
                    touched.push(f);
                }
                1 => {
                    let d = base.join(format!("d{n}"));
                    fs::create_dir(&d).unwrap();
                    touched.push(d);
                }
                2 | 3 if !items.is_empty() => {
                    // Renomear (mesma pasta) ou mover para outra pasta conhecida.
                    let (name, _) = &items[rng.below(items.len())];
                    let from = base.join(OsStr::from_bytes(name));
                    let target_folder = known[rng.below(known.len())];
                    let to_dir = path_of(&root, &p, target_folder);
                    let to = to_dir.join(format!("m{n}"));
                    if !to.starts_with(&from) && fs::rename(&from, &to).is_ok() {
                        touched.push(from);
                        touched.push(to);
                    }
                }
                4 if !items.is_empty() => {
                    let (name, kind) = &items[rng.below(items.len())];
                    let path = base.join(OsStr::from_bytes(name));
                    if *kind == EntryKind::Directory { fs::remove_dir_all(&path).unwrap() } else { fs::remove_file(&path).unwrap() }
                    touched.push(path);
                }
                5 if !items.is_empty() => {
                    // Substituir no mesmo nome (salvamento atômico ou pasta recriada).
                    let (name, kind) = &items[rng.below(items.len())];
                    let path = base.join(OsStr::from_bytes(name));
                    let tmp = base.join(format!(".tmp{n}"));
                    if *kind == EntryKind::Directory {
                        fs::remove_dir_all(&path).unwrap();
                        fs::create_dir(&path).unwrap();
                    } else {
                        fs::write(&tmp, b"novo").unwrap();
                        fs::rename(&tmp, &path).unwrap();
                        touched.push(tmp);
                    }
                    touched.push(path);
                }
                6 => {
                    // Expandir uma subpasta listada (o modelo cresce como na interface).
                    let dirs: Vec<&(Vec<u8>, EntryKind)> = items.iter().filter(|(_, k)| *k == EntryKind::Directory).collect();
                    if !dirs.is_empty() {
                        let (name, _) = dirs[rng.below(dirs.len())];
                        if p.child(at, name).is_none() && p.expand(at, name, &mut bud).is_ok() {
                            sync(&mut p, &dir, &mut bud);
                        }
                    }
                }
                _ => {}
            }
            // Eventos: caminhos tocados, com perdas, duplicados e fora de ordem. Toda
            // perda vem acompanhada do marcador de perda, como o FSEvents garante.
            let mut events: Vec<Vec<u8>> = Vec::new();
            let mut lost = false;
            for path in &touched {
                if rng.chance(25) {
                    lost = true;
                    continue;
                }
                events.push(b(path));
                if rng.chance(20) {
                    events.push(b(path));
                }
            }
            for i in (1..events.len()).rev() {
                events.swap(i, rng.below(i + 1));
            }
            total_events += events.len();
            for e in &events {
                p.mark_dirty_path(&rootb, e);
            }
            if lost {
                total_losses += 1;
                p.signal_loss();
            }
            sync(&mut p, &dir, &mut bud);
            // O modelo tem de ser igual à listagem completa a cada passo.
            for id in known_folders(&p) {
                let path = path_of(&root, &p, id);
                assert!(path.is_dir(), "semente {seed}, passo {step}: pasta do modelo não existe: {path:?}");
                if p.entries(id).is_some() {
                    assert_eq!(model_view(&p, id), truth(&path), "semente {seed}, passo {step}, pasta {path:?}");
                }
            }
        }
        p.close(&mut bud);
    }
    println!("diferencial: {seeds} sementes × {steps} passos; {total_events} eventos entregues; {total_losses} perdas sinalizadas");
}

// --- Raízes amplas (D7) e raiz com identidade (T6, A2) ---------------------------------

#[test]
fn classificacao_das_raizes_amplas() {
    let home = std::env::var("HOME").unwrap();
    let home = fs::canonicalize(&home).unwrap();
    let check = |p: &Path| {
        let fd = RootHandle::open(&b(p)).ok().and_then(|mut h| match h.check() {
            RootCheck::Found { dir, .. } => Some(dir),
            _ => None,
        });
        fd.and_then(|fd| broad::classify(&b(p), &b(&home), &fd))
    };
    assert_eq!(check(Path::new("/")), Some(broad::BroadReason::SystemRoot));
    assert_eq!(check(&home), Some(broad::BroadReason::Home));
    let dev = home.join("Developer");
    if dev.is_dir() {
        assert_eq!(check(&dev), Some(broad::BroadReason::Container));
    }
    assert_eq!(check(Path::new("/System/Volumes/Data")), Some(broad::BroadReason::VolumeRoot));
    assert_eq!(check(Path::new("/Users")), None, "firmlink para outro volume não é raiz de volume");
    let t = TempDir::new("proj-comum");
    assert_eq!(check(t.path()), None);
}

#[test]
fn raiz_acompanhada_pela_identidade() {
    let t = TempDir::new("proj-raiz");
    let r = t.path().join("projeto");
    fs::create_dir(&r).unwrap();
    fs::write(r.join("main.rs"), b"x").unwrap();
    std::os::unix::fs::symlink(&r, t.path().join("atalho")).unwrap();
    assert!(matches!(RootHandle::open(&b(&t.path().join("atalho"))), Err(RootOpenError::NotADirectory)), "link nunca seguido");
    let mut h = RootHandle::open(&b(&r)).unwrap();
    // Renomeada: acompanha, e a listagem parte do descritor conferido.
    let to = t.path().join("projeto-novo");
    fs::rename(&r, &to).unwrap();
    let RootCheck::Found { path, moved, dir } = h.check() else { panic!("não acompanhou") };
    assert!(moved && path == b(&to));
    assert_eq!(listing::list(&dir, &[]).unwrap().len(), 1);
    // Excluída e outra pasta no mesmo caminho: substituída, nunca aceita.
    fs::remove_dir_all(&to).unwrap();
    fs::create_dir(&to).unwrap();
    assert!(matches!(h.check(), RootCheck::Replaced { .. }));
    assert!(matches!(h.reacquire(), RootCheck::Replaced { .. }));
    fs::remove_dir_all(&to).unwrap();
    assert!(matches!(h.check(), RootCheck::NotFound { .. }));
}

#[test]
fn listagem_atrasada_pelo_caminho_antigo_nao_derruba_a_pasta_renomeada() {
    let t = TempDir::new("proj-atrasada");
    fs::create_dir_all(t.path().join("a/sub/fundo")).unwrap();
    let (_h, dir) = root_dir(t.path());
    let mut bud = DescriptorBudget::new(0);
    let mut p = Project::new(false, &mut bud);
    sync(&mut p, &dir, &mut bud);
    let a = p.expand(ROOT, b"a", &mut bud).unwrap();
    sync(&mut p, &dir, &mut bud);
    let sub = p.expand(a, b"sub", &mut bud).unwrap();
    sync(&mut p, &dir, &mut bud);
    let fundo = p.expand(sub, b"fundo", &mut bud).unwrap();
    sync(&mut p, &dir, &mut bud);
    // Uma listagem de "sub" sai pelo caminho a/sub; antes de ela voltar, "a/sub" vira
    // "a/sub2". O resultado atrasado é "não encontrada".
    p.mark_dirty(sub);
    let stale = p.take_requests();
    fs::rename(t.path().join("a/sub"), t.path().join("a/sub2")).unwrap();
    let stale: Vec<_> = stale.iter().map(|r| r.run(&dir)).collect();
    assert_eq!(stale[0].outcome, Err(ListError::NotFound));
    p.mark_dirty(a);
    let mut batch: Vec<_> = p.take_requests().iter().map(|r| r.run(&dir)).collect();
    batch.extend(stale); // na ordem "errada": a subpasta antes da pai
    batch.reverse();
    let ch = p.apply(batch, &mut bud);
    assert_eq!(ch.discarded, 1, "o resultado pelo caminho antigo não vale mais");
    assert!(ch.errors.is_empty() && ch.dropped.is_empty());
    assert_eq!(p.child(a, b"sub2"), Some(sub));
    assert_eq!(p.child(sub, b"fundo"), Some(fundo), "a expansão abaixo continua");
    // E a pasta é relida pelo caminho novo.
    let again = p.take_requests();
    assert_eq!(again.iter().map(|r| r.folder).collect::<Vec<_>>(), [sub]);
    assert_eq!(again[0].components, [b"a".to_vec(), b"sub2".to_vec()]);
    let ch = p.apply(again.iter().map(|r| r.run(&dir)).collect(), &mut bud);
    assert!(ch.errors.is_empty());
    assert_eq!(names(&p, sub), [b"fundo".to_vec()]);
}

#[test]
fn erro_pelo_caminho_antigo_em_lote_anterior_e_relido_depois_da_renomeacao() {
    let t = TempDir::new("proj-lote-anterior");
    fs::create_dir_all(t.path().join("a/sub/fundo")).unwrap();
    let (_h, dir) = root_dir(t.path());
    let mut bud = DescriptorBudget::new(0);
    let mut p = Project::new(false, &mut bud);
    sync(&mut p, &dir, &mut bud);
    let a = p.expand(ROOT, b"a", &mut bud).unwrap();
    sync(&mut p, &dir, &mut bud);
    let sub = p.expand(a, b"sub", &mut bud).unwrap();
    sync(&mut p, &dir, &mut bud);
    // Os avisos marcam "a" e "sub"; a listagem de "sub" (caminho antigo) volta antes,
    // num lote próprio, com "não encontrada".
    fs::rename(t.path().join("a/sub"), t.path().join("a/sub2")).unwrap();
    p.mark_dirty(a);
    p.mark_dirty(sub);
    let reqs = p.take_requests();
    let (ra, rs): (Vec<_>, Vec<_>) = reqs.iter().map(|r| r.run(&dir)).partition(|r| r.folder == a);
    let ch = p.apply(rs, &mut bud);
    assert_eq!(ch.errors, vec![(sub, ListError::NotFound)]);
    // Depois chega a pasta pai, com a renomeação. Ela foi marcada pelo "não encontrada" de
    // "sub" durante a própria leitura: o resultado fica guardado e "a" é relida (regra A,
    // P8); guardado e releitura são aplicados juntos, e "sub" é relida pelo caminho novo.
    p.apply(ra, &mut bud);
    let mut sub_paths = Vec::new();
    for _ in 0..4 {
        let more = p.take_requests();
        if more.is_empty() {
            break;
        }
        sub_paths.extend(more.iter().filter(|r| r.folder == sub).map(|r| r.components.clone()));
        p.apply(more.iter().map(|r| r.run(&dir)).collect(), &mut bud);
    }
    assert_eq!(p.child(a, b"sub2"), Some(sub), "o mesmo nó, renomeado");
    assert_eq!(sub_paths.last(), Some(&vec![b"a".to_vec(), b"sub2".to_vec()]), "relida pelo caminho novo");
    assert_eq!(p.error(sub), None);
    assert_eq!(names(&p, sub), [b"fundo".to_vec()]);
}

#[test]
fn observadores_para_o_adaptador_e_falha_ao_abrir() {
    let t = TempDir::new("proj-observados");
    fs::create_dir(t.path().join("a")).unwrap();
    fs::create_dir(t.path().join("b")).unwrap();
    let (_h, dir) = root_dir(t.path());
    let mut bud = DescriptorBudget::new(10);
    let mut p = Project::new(true, &mut bud);
    sync(&mut p, &dir, &mut bud);
    let a = p.expand(ROOT, b"a", &mut bud).unwrap();
    let bb = p.expand(ROOT, b"b", &mut bud).unwrap();
    assert_eq!(p.observed_folders(), [ROOT, a, bb]);
    let ino = fs::metadata(t.path().join("a")).unwrap().ino();
    assert_eq!(p.folder_file_id(a), Some(ino));
    assert!(p.observation_failed(bb, &mut bud));
    assert_eq!(p.observation(bb), Some(Observation::NotObserved));
    assert_eq!(bud.in_use(), 2);
    assert!(!p.observation_failed(bb, &mut bud), "não devolve duas vezes");
    p.close(&mut bud);
    assert_eq!(bud.in_use(), 0);
}

#[test]
fn volume_indisponivel_nao_apaga_o_modelo() {
    use orka_core::project::ListResult;
    let t = TempDir::new("proj-volume");
    fs::create_dir_all(t.path().join("a/b")).unwrap();
    let (_h, dir) = root_dir(t.path());
    let mut bud = DescriptorBudget::new(10);
    let mut p = Project::new(true, &mut bud);
    sync(&mut p, &dir, &mut bud);
    let a = p.expand(ROOT, b"a", &mut bud).unwrap();
    sync(&mut p, &dir, &mut bud);
    let bb = p.expand(a, b"b", &mut bud).unwrap();
    sync(&mut p, &dir, &mut bud);
    // A listagem da raiz volta com "volume indisponível" (volume ejetado).
    p.mark_dirty(ROOT);
    let r = p.take_requests().remove(0);
    let ch = p.apply(vec![ListResult { generation: r.generation, folder: ROOT, seq: r.seq, outcome: Err(ListError::VolumeUnavailable) }], &mut bud);
    assert_eq!(ch.errors, vec![(ROOT, ListError::VolumeUnavailable)]);
    assert!(ch.dropped.is_empty(), "nada sai do modelo");
    assert_eq!(p.error(ROOT), Some(&ListError::VolumeUnavailable), "o erro diz que a listagem não é atual");
    assert_eq!(names(&p, ROOT), [b"a".to_vec()], "a última listagem fica");
    assert_eq!(p.child(a, b"b"), Some(bb), "as subpastas ficam");
    assert_eq!(bud.in_use(), 3, "os observadores continuam contados");
    // O volume volta: a listagem bem-sucedida tira o erro.
    p.mark_dirty(ROOT);
    sync(&mut p, &dir, &mut bud);
    assert_eq!(p.error(ROOT), None);
    p.close(&mut bud);
}

/// P7, regra A: no máximo uma listagem pendente por pasta. "Atualizar", avisos e perda
/// numa pasta com listagem em andamento não geram outro pedido; a pasta continua marcada
/// e é pedida de novo quando o resultado pendente chega.
#[test]
fn uma_listagem_pendente_por_pasta() {
    let t = TempDir::new("p7-a");
    fs::create_dir(t.path().join("sub")).unwrap();
    let (_h, dir) = root_dir(t.path());
    let mut bud = DescriptorBudget::new(0);
    let mut p = Project::new(false, &mut bud);
    sync(&mut p, &dir, &mut bud);
    let sub = p.expand(ROOT, b"sub", &mut bud).unwrap();
    let first = p.take_requests();
    assert_eq!(first.len(), 1, "um pedido para a pasta expandida");
    // A listagem está "presa": nada volta. Atualizar, aviso e perda não geram outro pedido.
    p.refresh(sub).unwrap();
    assert!(p.mark_dirty(sub));
    p.signal_loss();
    let again = p.take_requests();
    assert!(again.iter().all(|r| r.folder != sub), "nenhum pedido novo para a pasta pendente");
    // O resultado pendente chega e é aplicado; a pasta, ainda marcada, é pedida de novo uma
    // vez (a chamada anterior já voltou).
    let results = vec![first[0].run(&dir)];
    p.apply(results, &mut bud);
    assert!(p.entries(sub).is_some(), "o resultado pendente foi aplicado");
    let next = p.take_requests();
    assert_eq!(next.iter().filter(|r| r.folder == sub).count(), 1, "relida uma vez depois do resultado");
    assert!(p.take_requests().is_empty(), "com a releitura pendente, nenhum outro pedido");
    p.apply(next.iter().map(|r| r.run(&dir)).collect(), &mut bud);
    assert!(p.take_requests().is_empty(), "nada mais pendente");
}

/// T4 com a regra A: uma pasta movida entre duas pastas conhecidas mantém o nó quando a
/// listagem da origem estava em andamento durante a movimentação.
#[test]
fn movimentacao_com_listagem_da_origem_em_andamento() {
    let t = TempDir::new("p8-mover");
    fs::create_dir_all(t.path().join("a/sub/fundo")).unwrap();
    fs::create_dir_all(t.path().join("b")).unwrap();
    let (_h, dir) = root_dir(t.path());
    let mut bud = DescriptorBudget::new(0);
    let mut p = Project::new(false, &mut bud);
    sync(&mut p, &dir, &mut bud);
    let a = p.expand(ROOT, b"a", &mut bud).unwrap();
    let b_ = p.expand(ROOT, b"b", &mut bud).unwrap();
    sync(&mut p, &dir, &mut bud);
    let sub = p.expand(a, b"sub", &mut bud).unwrap();
    sync(&mut p, &dir, &mut bud);
    let fundo = p.expand(sub, b"fundo", &mut bud).unwrap();
    sync(&mut p, &dir, &mut bud);
    // A listagem de "a" sai e só volta depois da movimentação (vê "sub" sumida).
    p.mark_dirty(a);
    let inflight = p.take_requests();
    fs::rename(t.path().join("a/sub"), t.path().join("b/sub")).unwrap();
    let late: Vec<_> = inflight.iter().map(|r| r.run(&dir)).collect();
    // Os avisos da movimentação marcam as duas pastas; "a" continua pendente (regra A):
    // o núcleo não pede "a" de novo, só "b".
    p.mark_dirty(a);
    p.mark_dirty(b_);
    let reqs = p.take_requests();
    assert!(reqs.iter().all(|r| r.folder != a), "origem pendente: sem segundo pedido");
    // Ordem difícil: o destino volta primeiro, sozinho ("sub" aparece em "b" sem nó)...
    p.apply(reqs.iter().map(|r| r.run(&dir)).collect(), &mut bud);
    // ...e a origem depois, num lote próprio ("sub" some de "a"): é a mesma pasta, movida.
    let ch = p.apply(late, &mut bud);
    assert_eq!(ch.moved, [sub], "movimentação reconhecida entre lotes diferentes");
    assert!(ch.dropped.is_empty());
    for _ in 0..3 {
        let more = p.take_requests();
        if more.is_empty() { break }
        p.apply(more.iter().map(|r| r.run(&dir)).collect(), &mut bud);
    }
    assert_eq!(names(&p, a), Vec::<Vec<u8>>::new());
    assert_eq!(names(&p, b_), [b"sub".to_vec()]);
    assert_eq!(p.child(b_, b"sub"), Some(sub), "o mesmo nó, agora em b");
    assert_eq!(p.child(sub, b"fundo"), Some(fundo), "a expansão abaixo acompanha");
}

/// P8: a origem volta antes do destino. A pasta conhecida fica órfã (o mesmo nó) enquanto
/// o destino está pendente e é reconhecida como movida quando ele volta. Uma pasta apagada
/// de verdade sai do modelo quando não há mais nada pendente.
#[test]
fn orfa_movida_depois_e_apagada_quando_nada_mais_pendente() {
    let t = TempDir::new("p8-orfa");
    fs::create_dir_all(t.path().join("a/sub/fundo")).unwrap();
    fs::create_dir_all(t.path().join("a/apagar")).unwrap();
    fs::create_dir_all(t.path().join("b")).unwrap();
    let (_h, dir) = root_dir(t.path());
    let mut bud = DescriptorBudget::new(0);
    let mut p = Project::new(false, &mut bud);
    sync(&mut p, &dir, &mut bud);
    let a = p.expand(ROOT, b"a", &mut bud).unwrap();
    let b_ = p.expand(ROOT, b"b", &mut bud).unwrap();
    sync(&mut p, &dir, &mut bud);
    let sub = p.expand(a, b"sub", &mut bud).unwrap();
    let apagar = p.expand(a, b"apagar", &mut bud).unwrap();
    sync(&mut p, &dir, &mut bud);
    let fundo = p.expand(sub, b"fundo", &mut bud).unwrap();
    sync(&mut p, &dir, &mut bud);
    // "b" sai para listar antes da movimentação e só volta depois de "a".
    p.mark_dirty(b_);
    let slow_b = p.take_requests();
    fs::rename(t.path().join("a/sub"), t.path().join("b/sub")).unwrap();
    fs::remove_dir(t.path().join("a/apagar")).unwrap();
    let late_b: Vec<_> = slow_b.iter().map(|r| r.run(&dir)).collect();
    p.mark_dirty(a);
    p.mark_dirty(b_);
    let ra = p.take_requests();
    assert!(ra.iter().all(|r| r.folder != b_), "destino pendente: sem segundo pedido");
    let ch = p.apply(ra.iter().filter(|r| r.folder == a).map(|r| r.run(&dir)).collect(), &mut bud);
    assert!(ch.dropped.is_empty(), "com o destino pendente, nada sai do modelo");
    // O destino volta (leitura feita depois da movimentação): a órfã é a pasta movida.
    let ch = p.apply(late_b, &mut bud);
    assert_eq!(ch.moved, [sub]);
    assert_eq!(p.child(b_, b"sub"), Some(sub));
    assert_eq!(p.child(sub, b"fundo"), Some(fundo), "a expansão abaixo acompanha");
    // Releituras restantes; sem nada pendente, a pasta apagada sai.
    let mut dropped = Vec::new();
    for _ in 0..5 {
        let more = p.take_requests();
        if more.is_empty() {
            break;
        }
        dropped.extend(p.apply(more.iter().map(|r| r.run(&dir)).collect(), &mut bud).dropped);
    }
    assert!(dropped.contains(&apagar) || p.child(a, b"apagar").is_none(), "a pasta apagada saiu do modelo");
    assert!(p.child(a, b"apagar").is_none());
    assert_eq!(p.child(b_, b"sub"), Some(sub));
}

/// ADR 0006, seção 2, item 2: o modelo guarda uma lista de raízes; na parte 1, uma só, e
/// o comportamento é o de sempre (a raiz não recolhe; caminhos são relativos a ela).
#[test]
fn lista_de_raizes_com_uma_raiz() {
    let t = TempDir::new("raizes");
    fs::create_dir(t.path().join("a")).unwrap();
    let (_h, dir) = root_dir(t.path());
    let mut bud = DescriptorBudget::new(0);
    let mut p = Project::new(false, &mut bud);
    assert_eq!(p.roots(), [ROOT], "uma raiz, a de sempre");
    sync(&mut p, &dir, &mut bud);
    assert!(matches!(p.collapse(ROOT, &mut bud), Err(ModelError::Root)), "a raiz não recolhe");
    let a = p.expand(ROOT, b"a", &mut bud).unwrap();
    sync(&mut p, &dir, &mut bud);
    assert!(p.mark_dirty_path(&b(t.path()), &b(&t.path().join("a/novo"))), "caminho relativo à raiz");
    assert_eq!(p.take_requests().iter().map(|r| r.folder).collect::<Vec<_>>(), [a]);
    assert!(p.mark_dirty_path(&b(t.path()), &b(t.path())), "a própria raiz");
    assert_eq!(p.take_requests().iter().map(|r| r.folder).collect::<Vec<_>>(), [ROOT]);
    assert_eq!(p.roots(), [ROOT]);
}
