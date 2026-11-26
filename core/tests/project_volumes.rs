//! Bloco 8, P1, RB6: pasta apagada ou substituída depois de aberta nunca vira lista vazia
//! válida. Medido na revisão do núcleo: uma pasta apagada com o descritor aberto é lida
//! como vazia e sem erro (APFS, HFS+, FAT32). Roda no volume interno e em imagens de disco
//! criadas pelo teste (`hdiutil`, sem `sudo`).

mod common;

use std::fs;
use std::os::fd::OwnedFd;
use std::path::{Path, PathBuf};
use std::process::Command;

use common::TempDir;
use orka_core::project::listing::{self, ListError};

struct Image {
    mnt: PathBuf,
    _dir: TempDir,
}

impl Image {
    fn new(fs_name: &str) -> Option<Image> {
        let dir = TempDir::new("proj-vol");
        let dmg = dir.path().join("img.dmg");
        let mnt = dir.path().join("mnt");
        fs::create_dir(&mnt).unwrap();
        let ok = Command::new("hdiutil").args(["create", "-quiet", "-size", "64m", "-fs", fs_name, "-volname", "ORKAVOL"]).arg(&dmg).status().ok()?.success()
            && Command::new("hdiutil").args(["attach", "-quiet", "-nobrowse", "-mountpoint"]).arg(&mnt).arg(&dmg).status().ok()?.success();
        ok.then(|| Image { mnt: fs::canonicalize(&mnt).unwrap(), _dir: dir })
    }
}

impl Drop for Image {
    fn drop(&mut self) {
        let _ = Command::new("hdiutil").args(["detach", "-quiet", "-force"]).arg(&self.mnt).status();
    }
}

fn check(label: &str, base: &Path) {
    let d = base.join("pasta");
    fs::create_dir(&d).unwrap();
    fs::write(d.join("a.rs"), b"x").unwrap();
    let fd: OwnedFd = fs::File::open(&d).unwrap().into();
    let before = listing::read_verified(&fd).map(|v| v.into_iter().filter(|e| !e.name.starts_with(b"._")).count());
    assert_eq!(before, Ok(1), "{label}: leitura normal");
    fs::remove_dir_all(&d).unwrap();
    let gone = listing::read_verified(&fd);
    println!("RB6 | {label} | apagada com o descritor aberto | {gone:?}");
    assert_eq!(gone, Err(ListError::NotFound), "{label}: pasta apagada não pode virar lista vazia");
    fs::create_dir(&d).unwrap();
    let replaced = listing::read_verified(&fd);
    println!("RB6 | {label} | outra pasta no mesmo caminho | {replaced:?}");
    assert_eq!(replaced, Err(ListError::NotFound), "{label}: a pasta nova não é a que foi aberta");
    fs::remove_dir_all(&d).unwrap();
}

#[test]
fn pasta_apagada_ou_substituida_depois_de_aberta() {
    let t = TempDir::new("proj-apagada");
    check("APFS interno", t.path());
    for fs_name in ["APFS", "Case-sensitive APFS", "HFS+", "ExFAT", "MS-DOS FAT32"] {
        match Image::new(fs_name) {
            Some(img) => check(fs_name, &img.mnt),
            None => println!("RB6 | {fs_name} | imagem não criada; não executado"),
        }
    }
}
