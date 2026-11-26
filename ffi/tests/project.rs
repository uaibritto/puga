//! Bloco 8, P2: fronteira do projeto, lado Rust (as mesmas funções que o UniFFI exporta).
//! Formatos empacotados, dados malformados, aplicação única dos resultados, conferência
//! da raiz antes de listar e listagens em paralelo.

use std::fs;
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::sync::Arc;

use orka_ffi::project::*;

struct Temp(PathBuf);
impl Temp {
    fn new(label: &str) -> Temp {
        let p = std::env::temp_dir().join(format!("orka-ffi-proj-{label}-{}", std::process::id()));
        let _ = fs::remove_dir_all(&p);
        fs::create_dir_all(&p).unwrap();
        Temp(fs::canonicalize(&p).unwrap())
    }
}
impl Drop for Temp {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn b(p: &Path) -> Vec<u8> {
    p.as_os_str().as_bytes().to_vec()
}

fn unentries(mut d: &[u8]) -> Vec<(u8, u64, Vec<u8>)> {
    let mut out = Vec::new();
    while !d.is_empty() {
        let kind = d[0];
        let id = u64::from_le_bytes(d[1..9].try_into().unwrap());
        let len = u32::from_le_bytes(d[9..13].try_into().unwrap()) as usize;
        out.push((kind, id, d[13..13 + len].to_vec()));
        d = &d[13 + len..];
    }
    out.sort_by(|a, b| a.2.cmp(&b.2));
    out
}

fn sync(model: &ProjectModel, root: &ProjectRoot) -> ProjectChanges {
    let listings: Vec<_> = model.take_requests().into_iter().map(|r| root.list(r)).collect();
    model.apply(listings)
}

#[test]
fn formatos_empacotados_ida_e_volta() {
    let names = vec![b"a".to_vec(), Vec::new(), "caf\u{e9}".as_bytes().to_vec(), b"x\xffy".to_vec()];
    let packed = pack::names(&names);
    assert_eq!(pack::unnames(&packed), Some(names));
    assert_eq!(pack::unnames(&[]), Some(vec![]));
    // Malformados: tamanho cortado, tamanho maior que os dados.
    assert_eq!(pack::unnames(&[1, 0]), None);
    assert_eq!(pack::unnames(&[5, 0, 0, 0, b'a']), None);
}

#[test]
fn raiz_precisa_ser_conferida_antes_de_listar() {
    let t = Temp::new("conferir");
    let root = ProjectRoot::open(b(&t.0)).unwrap();
    let budget = ProjectBudget::new(0);
    let model = ProjectModel::new(false, budget);
    let req = model.take_requests().remove(0);
    let l = root.list(req.clone());
    assert_eq!(l.failure(), Some(ListFailureKind::NotVerified), "sem conferência, nada é listado");
    assert!(matches!(root.check(), RootStatus::Found { moved: false, .. }));
    let ch = model.apply(vec![l.clone()]);
    assert_eq!(ch.discarded, 1, "sem conferência, o resultado não é aplicável");
    assert!(model.status(0).verifying, "a pasta continua verificando, sem conclusão");
    assert!(ch.errors.is_empty() && ch.folders.is_empty());
    // Raiz substituída: a pasta conferida antiga deixa de servir de base.
    fs::remove_dir_all(&t.0).unwrap();
    fs::create_dir(&t.0).unwrap();
    assert!(matches!(root.check(), RootStatus::Replaced { .. }));
    model.mark_dirty(0);
    let r = model.take_requests().remove(0);
    let l = root.list(r);
    assert_eq!(l.failure(), Some(ListFailureKind::NotFound));
    let ch = model.apply(vec![l]);
    assert_eq!(ch.errors, vec![FolderFailure { folder: 0, error: ListFailureKind::NotFound }], "erro próprio, nunca a lista antiga");
    assert!(model.entries(0).is_none());
}

#[test]
fn resultado_aplicado_uma_vez_e_dados_malformados() {
    let t = Temp::new("uma-vez");
    fs::write(t.0.join("f"), b"x").unwrap();
    let root = ProjectRoot::open(b(&t.0)).unwrap();
    root.check();
    let model = ProjectModel::new(false, ProjectBudget::new(0));
    let l = root.list(model.take_requests().remove(0));
    assert_eq!(model.apply(vec![l.clone()]).discarded, 0);
    assert_eq!(model.apply(vec![l]).discarded, 1, "o mesmo resultado não é aplicado duas vezes");
    assert_eq!(model.mark_dirty_paths(b(&t.0), vec![9, 0, 0, 0, b'x']), Err(ModelFailure::Malformed));
    // Componentes malformados num pedido forjado: erro, nunca pânico.
    let bad = ProjectListRequest { generation: model.generation(), folder: 0, seq: 99, components: vec![7] };
    assert!(root.list(bad).failure().is_some());
    // Pasta inexistente e geração forjada.
    assert_eq!(model.expand(77, b"x".to_vec()), Err(ModelFailure::UnknownFolder));
    let forged = ProjectListRequest { generation: model.generation() + 1000, folder: 0, seq: 1, components: vec![] };
    assert_eq!(model.apply(vec![root.list(forged)]).discarded, 1);
}

#[test]
fn entradas_e_mudancas_em_bytes() {
    let t = Temp::new("bytes");
    let nfc = "caf\u{e9}".as_bytes();
    let nfd = "re\u{301}sume\u{301}".as_bytes();
    fs::create_dir(t.0.join(std::ffi::OsStr::from_bytes(nfc))).unwrap();
    fs::write(t.0.join(std::ffi::OsStr::from_bytes(nfd)), b"x").unwrap();
    let root = ProjectRoot::open(b(&t.0)).unwrap();
    root.check();
    let model = ProjectModel::new(false, ProjectBudget::new(0));
    let ch = sync(&model, &root);
    assert!(ch.folders[0].first_listing);
    let entries = unentries(&model.entries(0).unwrap());
    let mut expect = vec![(0u8, nfc.to_vec()), (1u8, nfd.to_vec())];
    expect.sort_by(|a, b| a.1.cmp(&b.1));
    assert_eq!(entries.iter().map(|(k, _, n)| (*k, n.clone())).collect::<Vec<_>>(), expect, "bytes exatos, sem normalização");
    // Renomeação pelo lote de caminhos de evento.
    fs::rename(t.0.join(std::ffi::OsStr::from_bytes(nfd)), t.0.join("novo")).unwrap();
    let mut ev = b(&t.0);
    ev.push(b'/');
    ev.extend_from_slice(nfd);
    let packed = pack::names(&[ev, b"/fora/da/raiz".to_vec()]);
    assert_eq!(model.mark_dirty_paths(b(&t.0), packed), Ok(1), "o caminho de fora é descartado");
    let ch = sync(&model, &root);
    assert_eq!(pack::unnames(&ch.folders[0].renamed), Some(vec![nfd.to_vec(), b"novo".to_vec()]));
    let sub = model.expand(0, nfc.to_vec()).unwrap();
    assert_eq!(model.components(sub).and_then(|c| pack::unnames(&c)), Some(vec![nfc.to_vec()]));
    assert_eq!(model.expand(0, b"novo".to_vec()), Err(ModelFailure::NotExpandable));
}

#[test]
fn listagens_em_paralelo_com_marcacoes_na_thread_principal() {
    let t = Temp::new("paralelo");
    for i in 0..16 {
        let d = t.0.join(format!("d{i}"));
        fs::create_dir(&d).unwrap();
        for j in 0..200 {
            fs::write(d.join(format!("f{j}")), b"").unwrap();
        }
    }
    let root = ProjectRoot::open(b(&t.0)).unwrap();
    root.check();
    let model = ProjectModel::new(false, ProjectBudget::new(0));
    sync(&model, &root);
    let ids: Vec<u32> = (0..16).map(|i| model.expand(0, format!("d{i}").into_bytes()).unwrap()).collect();
    for _ in 0..20 {
        let reqs = model.take_requests();
        let handles: Vec<_> = reqs
            .into_iter()
            .map(|r| {
                let root = Arc::clone(&root);
                std::thread::spawn(move || root.list(r))
            })
            .collect();
        for &id in &ids {
            model.mark_dirty(id);
        }
        let listings: Vec<_> = handles.into_iter().map(|h| h.join().unwrap()).collect();
        let ch = model.apply(listings);
        assert!(ch.errors.is_empty());
    }
    sync(&model, &root);
    for &id in &ids {
        assert_eq!(model.status(id).entry_count, 200);
    }
}

#[test]
fn orcamento_e_encerramento() {
    let t = Temp::new("orcamento");
    fs::create_dir(t.0.join("a")).unwrap();
    fs::create_dir(t.0.join("b")).unwrap();
    let root = ProjectRoot::open(b(&t.0)).unwrap();
    root.check();
    assert_eq!(descriptor_kqueue_budget(256, 265), 0);
    assert_eq!(descriptor_kqueue_budget(2048, 265), 1024);
    assert!(descriptor_effective_limit() > 0);
    let budget = ProjectBudget::new(2);
    let model = ProjectModel::new(true, Arc::clone(&budget));
    sync(&model, &root);
    let a = model.expand(0, b"a".to_vec()).unwrap();
    let bb = model.expand(0, b"b".to_vec()).unwrap();
    assert_eq!(model.status(a).observation, Some(ObservationKind::Observed));
    assert_eq!(model.status(bb).observation, Some(ObservationKind::NotObserved));
    assert_eq!(budget.in_use(), 2);
    assert_eq!(model.collapse(a), Ok(vec![a]));
    assert_eq!(budget.in_use(), 1);
    let late: Vec<_> = model.take_requests().into_iter().map(|r| root.list(r)).collect();
    model.close();
    assert_eq!(budget.in_use(), 0);
    assert_eq!(model.apply(late).discarded, 1, "resultado atrasado de projeto encerrado");
    assert_eq!(model.expand(0, b"a".to_vec()), Err(ModelFailure::Closed));
}
