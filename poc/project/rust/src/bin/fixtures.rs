//! Cria as pastas de medição da P0 (bloco 8). Uso: fixtures <pasta-base>
//!   flat/      100 mil arquivos vazios numa pasta só (nomes variados: números, maiúsculas,
//!              acentos em NFC e NFD, ponto inicial, espaços)
//!   tree/      100 mil arquivos em 5 mil pastas (10 × 20 × 25 pastas, 20 arquivos em cada folha)
//!   edge/      casos de borda: link para fora, link quebrado, link para pasta, pasta sem
//!              permissão (0o000), pasta vazia
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::Path;

fn name(i: usize) -> String {
    match i % 10 {
        0 => format!("file {i}.rs"),
        1 => format!("File{i}.txt"),
        2 => format!("ação_{i}.md"),                  // NFC
        3 => format!("a\u{0301}rvore_{i}.md"),         // NFD
        4 => format!(".oculto_{i}"),
        5 => format!("Ü-{i}.toml"),
        6 => format!("img{i}.png"),
        7 => format!("z_{i}"),
        8 => format!("_{i}.lock"),
        _ => format!("{i}"),
    }
}

fn main() {
    let base = std::env::args().nth(1).expect("pasta-base");
    let base = Path::new(&base);
    let flat = base.join("flat");
    if !flat.exists() {
        fs::create_dir_all(&flat).unwrap();
        for i in 0..100_000 {
            fs::write(flat.join(name(i)), b"").unwrap();
        }
    }
    let tree = base.join("tree");
    if !tree.exists() {
        let mut n = 0;
        for a in 0..10 {
            for b in 0..20 {
                for c in 0..25 {
                    let d = tree.join(format!("mod{a}")).join(format!("sub{b}")).join(format!("leaf{c}"));
                    fs::create_dir_all(&d).unwrap();
                    for f in 0..20 {
                        fs::write(d.join(name(n + f)), b"").unwrap();
                    }
                    n += 20;
                }
            }
        }
        assert_eq!(n, 100_000);
    }
    let edge = base.join("edge");
    if !edge.exists() {
        fs::create_dir_all(edge.join("inside/dir")).unwrap();
        fs::write(edge.join("inside/a.rs"), b"fn main() {}\n").unwrap();
        std::os::unix::fs::symlink("/etc", edge.join("link-out")).unwrap();
        std::os::unix::fs::symlink("nao-existe", edge.join("link-broken")).unwrap();
        std::os::unix::fs::symlink("inside", edge.join("link-dir")).unwrap();
        fs::create_dir_all(edge.join("empty")).unwrap();
        fs::create_dir_all(edge.join("locked")).unwrap();
        fs::write(edge.join("locked/secret"), b"x").unwrap();
        fs::set_permissions(edge.join("locked"), fs::Permissions::from_mode(0o000)).unwrap();
    }
    println!("ok {}", base.display());
}
