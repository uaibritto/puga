//! Apoio aos testes: volumes de teste e raízes descartáveis.
#![allow(dead_code)]

use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::process::Command;

/// Volumes de teste: o APFS interno (sempre) e os de `P1_A2_VOLUMES`
/// ("rótulo=pasta-base;rótulo=pasta-base"), montados pelo `run.sh`.
pub fn volumes() -> Vec<(String, PathBuf)> {
    let repo = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../..").canonicalize().unwrap();
    let mut v = vec![("APFS interno".to_string(), repo.join("target/p1/a2/work"))];
    if let Ok(list) = std::env::var("P1_A2_VOLUMES") {
        for item in list.split(';').filter(|s| !s.is_empty()) {
            let (label, base) = item.split_once('=').expect("rótulo=pasta");
            v.push((label.to_string(), PathBuf::from(base)));
        }
    }
    v
}

/// Pasta de trabalho exclusiva de um teste num volume (os testes rodam em paralelo).
pub fn workdir(base: &Path, test: &str) -> PathBuf {
    let d = base.join(test);
    let _ = std::fs::remove_dir_all(&d);
    std::fs::create_dir_all(&d).unwrap();
    // Caminho canônico (sem links), como o app entregaria ao abrir a pasta.
    d.canonicalize().unwrap()
}

/// Cria uma raiz com um arquivo de marca, para distinguir pastas pelo conteúdo.
pub fn make_root(path: &Path, marker: &str) {
    std::fs::create_dir_all(path).unwrap();
    std::fs::write(path.join(marker), b"fn main() {}\n").unwrap();
}

pub fn bytes(p: &Path) -> Vec<u8> {
    p.as_os_str().as_bytes().to_vec()
}

pub fn text(b: &[u8]) -> String {
    String::from_utf8_lossy(b).into_owned()
}

/// Envia ao Lixo pelo `/usr/bin/trash` do sistema (mesma API do Finder) e devolve o
/// caminho no Lixo.
pub fn trash(path: &Path) -> Option<PathBuf> {
    let out = Command::new("/usr/bin/trash").arg("-v").arg(path).output().ok()?;
    let s = String::from_utf8_lossy(&out.stdout).into_owned();
    let to = s.rsplit_once(" to \"")?.1.trim_end().trim_end_matches('"');
    Some(PathBuf::from(to))
}

/// Descritores abertos deste processo.
pub fn open_fds() -> usize {
    std::fs::read_dir("/dev/fd").map(|d| d.count()).unwrap_or(0)
}

pub fn settle() {
    std::thread::sleep(std::time::Duration::from_millis(50));
}
