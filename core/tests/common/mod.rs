//! Utilidades dos testes: pastas temporárias, comandos do sistema e um `Sys` que grava
//! as chamadas e injeta falhas.

#![allow(dead_code)]

use std::cell::RefCell;
use std::fs::{self, File};
use std::io;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::atomic::{AtomicU64, Ordering};

use orka_core::sys::{FullSyncError, RealSys, Sys};

/// Pasta temporária apagada ao sair do escopo (restaura permissões antes).
pub struct TempDir(pub PathBuf);

impl TempDir {
    pub fn new(label: &str) -> TempDir {
        static N: AtomicU64 = AtomicU64::new(0);
        let p = std::env::temp_dir().join(format!("orka-core-{label}-{}-{}", std::process::id(), N.fetch_add(1, Ordering::Relaxed)));
        let _ = fs::remove_dir_all(&p);
        fs::create_dir_all(&p).unwrap();
        TempDir(fs::canonicalize(&p).unwrap())
    }
    pub fn path(&self) -> &Path {
        &self.0
    }
    pub fn file(&self, name: &str, bytes: &[u8]) -> PathBuf {
        let p = self.0.join(name);
        fs::write(&p, bytes).unwrap();
        p
    }
    /// Nomes na pasta, ordenados (para provar que nenhum temporário ficou).
    pub fn entries(&self) -> Vec<String> {
        let mut v: Vec<String> = fs::read_dir(&self.0).unwrap().map(|e| e.unwrap().file_name().to_string_lossy().into_owned()).collect();
        v.sort();
        v
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = Command::new("/bin/chmod").args(["-R", "u+rwx"]).arg(&self.0).status();
        let _ = fs::remove_dir_all(&self.0);
    }
}

/// Executa um comando do sistema e devolve a saída padrão; falha o teste se der erro.
pub fn run(program: &str, args: &[&str]) -> String {
    let out = Command::new(program).args(args).output().unwrap();
    assert!(out.status.success(), "{program} {args:?}: {}", String::from_utf8_lossy(&out.stderr));
    String::from_utf8_lossy(&out.stdout).into_owned()
}

pub fn sha256(path: &Path) -> String {
    run("/usr/bin/shasum", &["-a", "256", path.to_str().unwrap()]).split_whitespace().next().unwrap().to_string()
}

/// Falha injetada em uma operação.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Fault {
    Write,
    /// `write` falha com `ENOSPC` (disco cheio).
    NoSpace,
    Metadata,
    FullSyncUnsupported,
    FullSyncFailed,
    FsyncFailed,
    Rename,
    DirSync,
}

/// `Sys` que delega ao sistema real, grava as chamadas e injeta as falhas pedidas.
pub struct TestSys {
    pub faults: Vec<Fault>,
    pub calls: RefCell<Vec<String>>,
}

impl TestSys {
    pub fn new(faults: &[Fault]) -> TestSys {
        TestSys { faults: faults.to_vec(), calls: RefCell::new(Vec::new()) }
    }
    fn has(&self, f: Fault) -> bool {
        self.faults.contains(&f)
    }
    fn log(&self, s: &str) {
        self.calls.borrow_mut().push(s.into());
    }
    pub fn called(&self, s: &str) -> bool {
        self.calls.borrow().iter().any(|c| c == s)
    }
}

fn injected() -> io::Error {
    io::Error::other("falha injetada")
}

impl Sys for TestSys {
    fn write_all(&self, file: &mut File, bytes: &[u8]) -> io::Result<()> {
        self.log("write");
        if self.has(Fault::NoSpace) {
            return Err(io::Error::from_raw_os_error(28));
        }
        if self.has(Fault::Write) { Err(injected()) } else { RealSys.write_all(file, bytes) }
    }
    fn full_fsync(&self, file: &File) -> Result<(), FullSyncError> {
        if self.has(Fault::FullSyncUnsupported) {
            self.log("full_fsync:unsupported");
            return Err(FullSyncError::Unsupported);
        }
        if self.has(Fault::FullSyncFailed) {
            self.log("full_fsync:failed");
            return Err(FullSyncError::Failed(io::Error::from_raw_os_error(5))); // EIO
        }
        let r = RealSys.full_fsync(file);
        self.log(if r.is_ok() { "full_fsync:ok" } else { "full_fsync:real_error" });
        r
    }
    fn fsync(&self, file: &File) -> io::Result<()> {
        self.log("fsync");
        if self.has(Fault::FsyncFailed) { Err(injected()) } else { RealSys.fsync(file) }
    }
    fn copy_metadata(&self, from: &Path, to: &Path) -> io::Result<()> {
        self.log("copy_metadata");
        if self.has(Fault::Metadata) { Err(injected()) } else { RealSys.copy_metadata(from, to) }
    }
    fn rename(&self, from: &Path, to: &Path) -> io::Result<()> {
        self.log("rename");
        if self.has(Fault::Rename) { Err(injected()) } else { RealSys.rename(from, to) }
    }
    fn fsync_dir(&self, dir: &Path) -> io::Result<()> {
        self.log("fsync_dir");
        if self.has(Fault::DirSync) { Err(injected()) } else { RealSys.fsync_dir(dir) }
    }
}
