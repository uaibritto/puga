//! Bloco 8, P1, RB4: nomes guardados e comparados em bytes, sem colisões por
//! normalização.
//!
//! **Achado da P1:** nenhum sistema de arquivos local do macOS deixa NFC e NFD do mesmo
//! nome coexistirem (APFS, APFS que diferencia maiúsculas, HFS+, exFAT e FAT32 recusam o
//! segundo com "File exists"; ver `docs/benchmarks/bloco-8-p1-nucleo.md`). A coexistência
//! real só pode vir de volumes de rede (SMB/NFS de outros sistemas), não medidos. Por
//! isso o teste tem três partes:
//! 1. disco real (APFS que diferencia maiúsculas, criado pelo teste com `hdiutil`, sem
//!    `sudo`): "Foo" e "foo" coexistem; NFC e NFD de nomes diferentes voltam com os
//!    bytes originais; o segundo nome equivalente é recusado pelo sistema;
//! 2. disco real HFS+: o nome gravado (em NFD, ou com bytes fora de UTF-8 trocados) é o
//!    que o `readdir` devolve, e é com esses bytes que o modelo trabalha;
//! 3. coexistência NFC + NFD no modelo, com entradas como as que um volume de rede
//!    entregaria: chaves, expansão e filtragem continuam separadas.

mod common;

use std::ffi::OsStr;
use std::fs;
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::process::Command;

use common::TempDir;
use orka_core::project::budget::DescriptorBudget;
use orka_core::project::listing::{self, Entry, EntryKind};
use orka_core::project::root::{RootCheck, RootHandle};
use orka_core::project::{ListResult, Project, ROOT};

/// Imagem de disco montada; desmontada ao sair do escopo.
struct Image {
    mnt: PathBuf,
    _dir: TempDir,
}

impl Image {
    fn new(fs_name: &str) -> Option<Image> {
        let dir = TempDir::new("proj-nomes");
        let dmg = dir.path().join("img.dmg");
        let mnt = dir.path().join("mnt");
        fs::create_dir(&mnt).unwrap();
        let ok = Command::new("hdiutil").args(["create", "-quiet", "-size", "32m", "-fs", fs_name, "-volname", "ORKANOMES"]).arg(&dmg).status().ok()?.success()
            && Command::new("hdiutil").args(["attach", "-quiet", "-nobrowse", "-mountpoint"]).arg(&mnt).arg(&dmg).status().ok()?.success();
        ok.then(|| Image { mnt: fs::canonicalize(&mnt).unwrap(), _dir: dir })
    }
}

impl Drop for Image {
    fn drop(&mut self) {
        let _ = Command::new("hdiutil").args(["detach", "-quiet", "-force"]).arg(&self.mnt).status();
    }
}

const NFC: &[u8] = "caf\u{e9}".as_bytes(); // "é" composto (C3 A9)
const NFD: &[u8] = "cafe\u{301}".as_bytes(); // "e" + acento combinante (65 CC 81)
const NFD_OTHER: &[u8] = "re\u{301}sume\u{301}".as_bytes(); // outro nome, em NFD

fn b(p: &Path) -> Vec<u8> {
    p.as_os_str().as_bytes().to_vec()
}

fn dir_of(root: &Path) -> std::os::fd::OwnedFd {
    let mut h = RootHandle::open(&b(root)).unwrap();
    let RootCheck::Found { dir, .. } = h.check() else { panic!("raiz") };
    dir
}

fn names(dir: &std::os::fd::OwnedFd) -> Vec<Vec<u8>> {
    let mut v: Vec<Vec<u8>> = listing::list(dir, &[]).unwrap().into_iter().map(|e| e.name).collect();
    v.sort();
    v
}

#[test]
fn disco_apfs_maiusculas_coexistem_e_bytes_preservados() {
    let Some(img) = Image::new("Case-sensitive APFS") else {
        println!("RB4: hdiutil indisponível; parte 1 não executada");
        return;
    };
    let root = img.mnt.join("projeto");
    fs::create_dir(&root).unwrap();
    for name in [NFC, NFD_OTHER, b"Foo".as_slice(), b"foo".as_slice()] {
        fs::create_dir(root.join(OsStr::from_bytes(name))).unwrap();
    }
    let second = fs::create_dir(root.join(OsStr::from_bytes(NFD)));
    println!("RB4: APFS, NFD de um nome que já existe em NFC: {second:?}");
    assert!(second.is_err(), "o APFS não deixa NFC e NFD do mesmo nome coexistirem");

    let dir = dir_of(&root);
    let mut expected = vec![NFC.to_vec(), NFD_OTHER.to_vec(), b"Foo".to_vec(), b"foo".to_vec()];
    expected.sort();
    assert_eq!(names(&dir), expected, "bytes originais, NFC e NFD preservados como criados");

    let mut bud = DescriptorBudget::new(0);
    let mut p = Project::new(false, &mut bud);
    let r: Vec<_> = p.take_requests().iter().map(|q| q.run(&dir)).collect();
    p.apply(r, &mut bud);
    let upper = p.expand(ROOT, b"Foo", &mut bud).unwrap();
    let lower = p.expand(ROOT, b"foo", &mut bud).unwrap();
    assert_ne!(upper, lower, "maiúsculas diferentes são pastas diferentes");
    // O nome é a chave em bytes: o equivalente noutra forma não acha a pasta.
    assert!(p.expand(ROOT, NFD, &mut bud).is_err());
    assert!(p.expand(ROOT, NFC, &mut bud).is_ok());
    p.close(&mut bud);
}

#[test]
fn disco_hfs_o_modelo_usa_os_bytes_gravados() {
    let Some(img) = Image::new("HFS+") else {
        println!("RB4: hdiutil indisponível; parte 2 não executada");
        return;
    };
    let root = img.mnt.join("projeto");
    fs::create_dir(&root).unwrap();
    fs::create_dir(root.join(OsStr::from_bytes(NFC))).unwrap();
    let invalid: &[u8] = b"nome-\xff";
    let invalid_ok = fs::create_dir(root.join(OsStr::from_bytes(invalid))).is_ok();
    let dir = dir_of(&root);
    let on_disk = names(&dir);
    println!("RB4: HFS+, criado em NFC, gravado como {:x?}; bytes fora de UTF-8 aceitos={invalid_ok}, gravados como {:?}", on_disk.iter().find(|n| n.starts_with(b"caf")), on_disk.iter().find(|n| n.starts_with(b"nome-")).map(|n| String::from_utf8_lossy(n).into_owned()));
    assert!(on_disk.contains(&NFD.to_vec()), "o HFS+ grava em NFD");
    // Cada nome devolvido pelo readdir é usável como componente (ida e volta).
    for name in &on_disk {
        assert!(listing::list(&dir, std::slice::from_ref(name)).is_ok(), "componente {name:x?}");
    }
}

#[test]
fn modelo_nfc_e_nfd_coexistem_como_num_volume_de_rede() {
    let mut bud = DescriptorBudget::new(0);
    let mut p = Project::new(false, &mut bud);
    let req = p.take_requests().remove(0);
    let dir = |name: &[u8], id| Entry { name: name.to_vec(), kind: EntryKind::Directory, file_id: id };
    let ch = p.apply(vec![ListResult { generation: req.generation, folder: ROOT, seq: req.seq, outcome: Ok(vec![dir(NFC, 10), dir(NFD, 11)]) }], &mut bud);
    assert_eq!(ch.folders[0].created.len(), 2, "duas entradas, sem colisão");
    let a = p.expand(ROOT, NFC, &mut bud).unwrap();
    let c = p.expand(ROOT, NFD, &mut bud).unwrap();
    assert_ne!(a, c);
    for r in p.take_requests() {
        p.apply(vec![ListResult { generation: r.generation, folder: r.folder, seq: r.seq, outcome: Ok(vec![]) }], &mut bud);
    }
    let mut ev = b"/vol/projeto/".to_vec();
    ev.extend_from_slice(NFD);
    ev.extend_from_slice(b"/novo");
    assert!(p.mark_dirty_path(b"/vol/projeto", &ev));
    let reqs = p.take_requests();
    assert_eq!(reqs.iter().map(|r| r.folder).collect::<Vec<_>>(), [c], "o evento NFD marca só a pasta NFD");
    assert_eq!(reqs[0].components, [NFD.to_vec()]);
    p.close(&mut bud);
}
