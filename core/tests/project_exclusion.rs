//! Bloco 8, parte 2, E2 (ADR 0007, Q1, Q3, Q5): regras de exclusão no modelo do projeto.
//!
//! - A listagem lê o `.gitignore` da pasta e consulta a sensibilidade do volume na mesma
//!   operação; o modelo classifica as entradas (exclusão visual × de indexação).
//! - Pasta excluída expandida: só os filhos diretos, todos herdando a exclusão, e o
//!   `.gitignore` de dentro dela não é lido. Dentro de `.git`, nenhuma regra.
//! - Mudar, criar ou apagar um `.gitignore` reclassifica as pastas afetadas.
//! - Pastas amplas: o `.gitignore` de uma pasta observada tem observador próprio, contado
//!   no mesmo orçamento do kqueue; sem orçamento para pasta e arquivo, a pasta fica "não
//!   observada" (possivelmente desatualizada).

mod common;

use std::fs;
use std::os::fd::OwnedFd;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::process::Command;

use common::TempDir;
use orka_core::project::budget::DescriptorBudget;
use orka_core::project::ignore::Rejection;
use orka_core::project::root::{RootCheck, RootHandle};
use orka_core::project::{Changes, EntryClass, EntryExclusion, FolderId, Observation, Project, ROOT};

fn b(p: &Path) -> Vec<u8> {
    p.as_os_str().as_bytes().to_vec()
}

fn root_dir(path: &Path) -> (RootHandle, OwnedFd) {
    let mut h = RootHandle::open(&b(path)).expect("raiz");
    let RootCheck::Found { dir, .. } = h.check() else { panic!("raiz não conferida") };
    (h, dir)
}

fn sync(p: &mut Project, dir: &OwnedFd, bud: &mut DescriptorBudget) -> Changes {
    let results: Vec<_> = p.take_requests().iter().map(|r| r.run(dir)).collect();
    p.apply(results, bud)
}

/// Classificação de uma entrada da pasta, pelo nome.
fn class(p: &Project, id: FolderId, name: &str) -> EntryClass {
    let entries = p.entries(id).expect("listada");
    let classes = p.entry_classes(id).expect("classificada");
    assert_eq!(entries.len(), classes.len());
    let i = entries.iter().position(|e| e.name == name.as_bytes()).unwrap_or_else(|| panic!("{name} não listado"));
    classes[i].clone()
}

fn excl(p: &Project, id: FolderId, name: &str) -> EntryExclusion {
    class(p, id, name).exclusion
}

fn rule(p: &Project, id: FolderId, name: &str) -> (Vec<Vec<u8>>, u32, String) {
    let r = class(p, id, name).rule.expect("com regra");
    (r.dir.clone(), r.line, String::from_utf8_lossy(&r.text).into_owned())
}

fn write(root: &Path, path: &str, bytes: &[u8]) {
    let p = root.join(path);
    fs::create_dir_all(p.parent().unwrap()).unwrap();
    fs::write(p, bytes).unwrap();
}

#[test]
fn classificacao_nas_listagens() {
    let t = TempDir::new("excl-classes");
    let r = t.path();
    write(r, ".gitignore", b"target/\n*.log\n!keep.log\n.DS_Store\n");
    write(r, "target/debug/app", b"");
    write(r, "a.log", b"");
    write(r, "keep.log", b"");
    write(r, "src/main.rs", b"");
    write(r, ".DS_Store", b"");
    write(r, ".git/config", b"");
    write(r, ".env", b"");
    let (_h, dir) = root_dir(r);
    let mut bud = DescriptorBudget::new(0);
    let mut p = Project::new(false, &mut bud);
    sync(&mut p, &dir, &mut bud);
    assert_eq!(excl(&p, ROOT, "target"), EntryExclusion::Excluded);
    assert_eq!(rule(&p, ROOT, "target"), (vec![], 1, "target/".into()));
    assert_eq!(excl(&p, ROOT, "a.log"), EntryExclusion::Excluded);
    assert_eq!(excl(&p, ROOT, "keep.log"), EntryExclusion::Included);
    assert_eq!(rule(&p, ROOT, "keep.log").1, 3);
    assert_eq!(excl(&p, ROOT, "src"), EntryExclusion::None);
    assert_eq!(excl(&p, ROOT, ".env"), EntryExclusion::None, "oculto com ponto: sem marca (Q5)");
    assert_eq!(excl(&p, ROOT, ".gitignore"), EntryExclusion::None);
    // Ocultados pelo Puga vencem as regras (pelo próprio nome, D4).
    assert_eq!(excl(&p, ROOT, ".DS_Store"), EntryExclusion::HiddenByPuga);
    assert_eq!(excl(&p, ROOT, ".git"), EntryExclusion::HiddenByPuga);
    assert!(!p.volume_cases().has_unknown());
    assert_eq!(p.ignore_rules().problems().count(), 0);
}

#[test]
fn pasta_excluida_expandida_e_git() {
    let t = TempDir::new("excl-expandir");
    let r = t.path();
    write(r, ".gitignore", b"target/\n");
    write(r, "target/debug/app", b"");
    write(r, "target/x.txt", b"");
    // Um .gitignore dentro da pasta excluída: grande demais e com negação. Se fosse lido,
    // ficaria registrado como problema; e a negação não pode trazer nada de volta.
    let mut big = b"!*\n".to_vec();
    big.resize(300 * 1024, b'\n');
    write(r, "target/.gitignore", &big);
    write(r, ".git/info/exclude", b"");
    write(r, ".git/.gitignore", b"*\n");
    let (_h, dir) = root_dir(r);
    let mut bud = DescriptorBudget::new(0);
    let mut p = Project::new(false, &mut bud);
    sync(&mut p, &dir, &mut bud);
    let target = p.expand(ROOT, b"target", &mut bud).unwrap();
    let reqs = p.take_requests();
    assert_eq!(reqs.len(), 1, "só a pasta expandida é listada: nenhum percurso recursivo");
    assert!(!reqs[0].read_rules, "o .gitignore de dentro de pasta excluída não é lido");
    let results: Vec<_> = reqs.iter().map(|q| q.run(&dir)).collect();
    p.apply(results, &mut bud);
    for name in ["debug", "x.txt", ".gitignore"] {
        assert_eq!(excl(&p, target, name), EntryExclusion::ExcludedInherited, "{name} herda a exclusão");
        assert_eq!(rule(&p, target, name), (vec![], 1, "target/".into()));
    }
    assert_eq!(p.ignore_rules().problems().count(), 0, "o .gitignore grande de dentro não foi lido");
    assert_eq!(p.folder_count(), 2, "nada além da pasta expandida entrou no modelo");
    // Dentro de .git (visível com ⇧⌘.): nada de regras, como na parte 1.
    let git = p.expand(ROOT, b".git", &mut bud).unwrap();
    let reqs = p.take_requests();
    assert!(!reqs[0].read_rules, "o .gitignore de dentro de .git não é lido");
    let results: Vec<_> = reqs.iter().map(|q| q.run(&dir)).collect();
    p.apply(results, &mut bud);
    assert_eq!(excl(&p, git, "info"), EntryExclusion::None);
    assert_eq!(excl(&p, git, ".gitignore"), EntryExclusion::None);
}

#[test]
fn mudancas_no_gitignore_reclassificam() {
    let t = TempDir::new("excl-mudancas");
    let r = t.path();
    write(r, ".gitignore", b"*.log\n");
    write(r, "a.log", b"");
    write(r, "src/main.rs", b"");
    write(r, "src/b.log", b"");
    let (_h, dir) = root_dir(r);
    let mut bud = DescriptorBudget::new(0);
    let mut p = Project::new(false, &mut bud);
    sync(&mut p, &dir, &mut bud);
    let src = p.expand(ROOT, b"src", &mut bud).unwrap();
    sync(&mut p, &dir, &mut bud);
    assert_eq!(excl(&p, src, "b.log"), EntryExclusion::Excluded);

    // Gravar no mesmo arquivo (o aviso chega pelo FSEvents ou pelo observador do arquivo).
    write(r, ".gitignore", b"*.rs\n");
    p.mark_dirty(ROOT);
    let ch = sync(&mut p, &dir, &mut bud);
    assert!(ch.reclassified.contains(&ROOT) && ch.reclassified.contains(&src), "raiz e src reclassificadas: {:?}", ch.reclassified);
    assert_eq!(excl(&p, ROOT, "a.log"), EntryExclusion::None);
    assert_eq!(excl(&p, src, "main.rs"), EntryExclusion::Excluded);
    assert_eq!(excl(&p, src, "b.log"), EntryExclusion::None);

    // .gitignore novo numa subpasta: o mais fundo vence.
    write(r, "src/.gitignore", b"!main.rs\n");
    p.mark_dirty(src);
    let ch = sync(&mut p, &dir, &mut bud);
    assert_eq!(ch.reclassified, vec![src]);
    assert_eq!(excl(&p, src, "main.rs"), EntryExclusion::Included);
    assert_eq!(rule(&p, src, "main.rs").0, vec![b"src".to_vec()]);

    // A raiz passa a excluir a pasta inteira: tudo dentro herda, e o .gitignore de src
    // deixa de valer.
    write(r, ".gitignore", b"src/\n");
    p.mark_dirty(ROOT);
    let ch = sync(&mut p, &dir, &mut bud);
    assert!(ch.reclassified.contains(&src));
    assert_eq!(excl(&p, ROOT, "src"), EntryExclusion::Excluded);
    assert_eq!(excl(&p, src, "main.rs"), EntryExclusion::ExcludedInherited);

    // Apagar o .gitignore: nada excluído.
    fs::remove_file(r.join(".gitignore")).unwrap();
    p.mark_dirty(ROOT);
    sync(&mut p, &dir, &mut bud);
    p.mark_dirty(src);
    sync(&mut p, &dir, &mut bud);
    assert_eq!(excl(&p, ROOT, "src"), EntryExclusion::None);
    assert_eq!(excl(&p, src, "main.rs"), EntryExclusion::Included, "volta a valer o .gitignore de src");

    // Sem mudança de regra, nada é reclassificado.
    write(r, "src/novo.rs", b"");
    p.mark_dirty(src);
    let ch = sync(&mut p, &dir, &mut bud);
    assert!(ch.reclassified.is_empty(), "{:?}", ch.reclassified);

    // .gitignore grande demais: desconsiderado inteiro e registrado (índice incompleto, E3).
    let mut big = b"*.rs\n".to_vec();
    big.resize(300 * 1024, b'\n');
    write(r, "src/.gitignore", &big);
    p.mark_dirty(src);
    sync(&mut p, &dir, &mut bud);
    assert_eq!(excl(&p, src, "main.rs"), EntryExclusion::None);
    let problems: Vec<_> = p.ignore_rules().problems().collect();
    assert_eq!(problems.len(), 1);
    assert_eq!(problems[0].1, orka_core::project::ignore::RuleProblem::Rejected(Rejection::TooLarge));
}

#[test]
fn renomear_pasta_com_regras_acompanha() {
    let t = TempDir::new("excl-renomear");
    let r = t.path();
    write(r, "a/.gitignore", b"/x\n");
    write(r, "a/x", b"");
    let (_h, dir) = root_dir(r);
    let mut bud = DescriptorBudget::new(0);
    let mut p = Project::new(false, &mut bud);
    sync(&mut p, &dir, &mut bud);
    let a = p.expand(ROOT, b"a", &mut bud).unwrap();
    sync(&mut p, &dir, &mut bud);
    assert_eq!(excl(&p, a, "x"), EntryExclusion::Excluded);
    fs::rename(r.join("a"), r.join("b")).unwrap();
    p.mark_dirty(ROOT);
    sync(&mut p, &dir, &mut bud);
    assert_eq!(p.child(ROOT, b"b"), Some(a), "o mesmo nó acompanha a renomeação");
    assert_eq!(excl(&p, a, "x"), EntryExclusion::Excluded);
    assert_eq!(rule(&p, a, "x").0, vec![b"b".to_vec()], "a regra passa a estar em b/.gitignore");
}

#[test]
fn pastas_amplas_observam_o_gitignore_pelo_orcamento() {
    let t = TempDir::new("excl-amplas");
    let r = t.path();
    write(r, ".gitignore", b"ignorada/\n");
    write(r, "a/.gitignore", b"*.o\n");
    write(r, "b/.gitignore", b"*.o\n");
    write(r, "c/f", b"");
    write(r, "ignorada/.gitignore", b"*\n");
    let ino = |p: &str| fs::metadata(r.join(p)).unwrap().ino();
    let (_h, dir) = root_dir(r);
    // Raiz (pasta + arquivo de regras) = 2; a (pasta + arquivo) = 2.
    let mut bud = DescriptorBudget::new(4);
    let mut p = Project::new(true, &mut bud);
    sync(&mut p, &dir, &mut bud);
    assert_eq!(p.observed_rule_files(), vec![(ROOT, ino(".gitignore"))]);
    assert_eq!(bud.in_use(), 2, "raiz e o .gitignore dela");
    let a = p.expand(ROOT, b"a", &mut bud).unwrap();
    sync(&mut p, &dir, &mut bud);
    assert_eq!(p.observation(a), Some(Observation::Observed));
    assert_eq!(bud.in_use(), 4);
    assert!(p.observed_rule_files().contains(&(a, ino("a/.gitignore"))));
    // Sem orçamento: b não é observada.
    let b_id = p.expand(ROOT, b"b", &mut bud).unwrap();
    sync(&mut p, &dir, &mut bud);
    assert_eq!(p.observation(b_id), Some(Observation::NotObserved));
    // c (sem .gitignore) com uma vaga só: a pasta é observada; pasta e arquivo precisam de 2.
    p.collapse(a, &mut bud).unwrap();
    assert_eq!(bud.in_use(), 2, "recolher devolve pasta e arquivo");
    let c = p.expand(ROOT, b"c", &mut bud).unwrap();
    sync(&mut p, &dir, &mut bud);
    assert_eq!(p.observation(c), Some(Observation::Observed));
    assert_eq!(bud.in_use(), 3);
    // "Atualizar" em b com uma vaga só: pasta e arquivo não cabem; continua não observada.
    p.refresh(b_id).unwrap();
    sync(&mut p, &dir, &mut bud);
    assert_eq!(p.observation(b_id), Some(Observation::NotObserved), "pasta e arquivo vão juntos");
    assert_eq!(bud.in_use(), 3);
    p.collapse(c, &mut bud).unwrap();
    p.refresh(b_id).unwrap();
    sync(&mut p, &dir, &mut bud);
    assert_eq!(p.observation(b_id), Some(Observation::Observed));
    assert_eq!(bud.in_use(), 4);
    assert!(p.observed_rule_files().contains(&(b_id, ino("b/.gitignore"))));
    // O .gitignore sai: o observador dele volta ao orçamento.
    fs::remove_file(r.join("b/.gitignore")).unwrap();
    p.mark_dirty(b_id);
    sync(&mut p, &dir, &mut bud);
    assert_eq!(bud.in_use(), 3);
    assert!(!p.observed_rule_files().iter().any(|(id, _)| *id == b_id));
    // Falha ao abrir o observador do arquivo (EMFILE): a pasta inteira fica não observada.
    assert!(p.rule_watch_failed(ROOT, &mut bud));
    assert_eq!(p.observation(ROOT), Some(Observation::NotObserved));
    assert_eq!(bud.in_use(), 1);
    // Pasta excluída expandida numa pasta ampla: o .gitignore dela não conta.
    p.collapse(b_id, &mut bud).unwrap();
    let ign = p.expand(ROOT, b"ignorada", &mut bud).unwrap();
    sync(&mut p, &dir, &mut bud);
    assert_eq!(p.observation(ign), Some(Observation::Observed));
    assert!(p.observed_rule_files().is_empty());
    assert_eq!(bud.in_use(), 1);
    p.close(&mut bud);
    assert_eq!(bud.in_use(), 0, "fechar devolve tudo");
}

struct Image {
    mnt: PathBuf,
    _dir: TempDir,
}

impl Drop for Image {
    fn drop(&mut self) {
        let _ = Command::new("hdiutil").args(["detach", "-quiet", "-force"]).arg(&self.mnt).status();
    }
}

#[test]
fn maiusculas_pelo_volume_da_pasta() {
    let dir = TempDir::new("excl-img");
    let dmg = dir.path().join("img.dmg");
    let mnt = dir.path().join("mnt");
    fs::create_dir(&mnt).unwrap();
    let ok = Command::new("hdiutil").args(["create", "-quiet", "-size", "16m", "-fs", "Case-sensitive APFS", "-volname", "ORKAEXCL"]).arg(&dmg).status().is_ok_and(|s| s.success())
        && Command::new("hdiutil").args(["attach", "-quiet", "-nobrowse", "-mountpoint"]).arg(&mnt).arg(&dmg).status().is_ok_and(|s| s.success());
    if !ok {
        println!("E2: hdiutil indisponível; teste de maiúsculas não executado");
        return;
    }
    let img = Image { mnt: fs::canonicalize(&mnt).unwrap(), _dir: dir };
    let r = img.mnt.join("proj");
    write(&r, ".gitignore", b"Build/\n");
    fs::create_dir_all(r.join("Build")).unwrap();
    fs::create_dir_all(r.join("build")).unwrap();
    let (_h, d) = root_dir(&r);
    let mut bud = DescriptorBudget::new(0);
    let mut p = Project::new(false, &mut bud);
    sync(&mut p, &d, &mut bud);
    assert_eq!(excl(&p, ROOT, "Build"), EntryExclusion::Excluded);
    assert_eq!(excl(&p, ROOT, "build"), EntryExclusion::None, "o volume diferencia maiúsculas");
    // No volume interno (não diferencia), a mesma regra pega as duas grafias.
    let t = TempDir::new("excl-interno");
    write(t.path(), ".gitignore", b"Build/\n");
    fs::create_dir_all(t.path().join("build")).unwrap();
    let (_h2, d2) = root_dir(t.path());
    let mut p2 = Project::new(false, &mut bud);
    sync(&mut p2, &d2, &mut bud);
    assert_eq!(excl(&p2, ROOT, "build"), EntryExclusion::Excluded);
}
