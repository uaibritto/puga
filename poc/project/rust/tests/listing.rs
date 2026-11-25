//! As três formas de listar dão o mesmo resultado, e uma falha nunca vira pasta vazia.
use p0_listing::*;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::PathBuf;

fn tmp(name: &str) -> PathBuf {
    let d = std::env::temp_dir().join(format!("ORKA_P0_{name}_{}", std::process::id()));
    let _ = fs::remove_dir_all(&d);
    fs::create_dir_all(&d).unwrap();
    d
}

fn key(mut v: Vec<Entry>, with_meta: bool) -> Vec<(Vec<u8>, Kind, u64, u64)> {
    v.sort();
    v.into_iter().map(|e| (e.name, e.kind, e.id, if with_meta { e.size } else { 0 })).collect()
}

#[test]
fn tres_formas_iguais() {
    let d = tmp("iguais");
    fs::write(d.join("a.rs"), b"12345").unwrap();
    fs::write(d.join("a\u{0301}rvore.md"), b"").unwrap();
    fs::write(d.join("ação.md"), b"xy").unwrap();
    fs::write(d.join(".oculto"), b"").unwrap();
    fs::create_dir(d.join("pasta")).unwrap();
    std::os::unix::fs::symlink("/etc", d.join("fora")).unwrap();
    std::os::unix::fs::symlink("nada", d.join("quebrado")).unwrap();
    for i in 0..3000 {
        fs::write(d.join(format!("f{i}")), vec![0u8; i % 7]).unwrap();
    }
    let a = key(list_readdir(&d).unwrap(), false);
    let b = key(list_readdir_lstat(&d).unwrap(), true);
    let c = key(list_bulk(&d, 4096).unwrap(), true);
    let c0: Vec<_> = c.iter().map(|(n, k, i, _)| (n.clone(), *k, *i, 0)).collect();
    assert_eq!(a.len(), 3007);
    assert_eq!(a, c0);
    // Tamanhos: lstat e bulk iguais para arquivos (bulk não dá tamanho de pasta nem link).
    for (x, y) in b.iter().zip(c.iter()) {
        assert_eq!((&x.0, x.1, x.2), (&y.0, y.1, y.2));
        if x.1 == Kind::File {
            assert_eq!(x.3, y.3, "tamanho de {:?}", String::from_utf8_lossy(&x.0));
        }
    }
    // Links aparecem como links (não são seguidos).
    assert!(c.iter().any(|e| e.0 == b"fora" && e.1 == Kind::Link));
    assert!(c.iter().any(|e| e.0 == b"quebrado" && e.1 == Kind::Link));
    let _ = fs::remove_dir_all(&d);
}

#[test]
fn sem_permissao_e_erro_nao_vazio() {
    let d = tmp("perm");
    let l = d.join("trancada");
    fs::create_dir(&l).unwrap();
    fs::write(l.join("x"), b"").unwrap();
    fs::set_permissions(&l, fs::Permissions::from_mode(0o000)).unwrap();
    let r = list_bulk(&l, 4096);
    let r2 = list_readdir(&l);
    fs::set_permissions(&l, fs::Permissions::from_mode(0o755)).unwrap();
    assert!(r.is_err(), "pasta sem permissão listada como {:?}", r.map(|v| v.len()));
    assert!(r2.is_err());
    let _ = fs::remove_dir_all(&d);
}

#[test]
fn nao_segue_link_ao_abrir_pasta() {
    let d = tmp("link");
    fs::create_dir(d.join("real")).unwrap();
    std::os::unix::fs::symlink(d.join("real"), d.join("atalho")).unwrap();
    assert!(open_dir(&d.join("atalho")).is_err());
    let fd = open_dir(&d.join("real")).unwrap();
    close_fd(fd);
    let _ = fs::remove_dir_all(&d);
}

#[test]
fn percursos_iguais() {
    let d = tmp("walk");
    for a in 0..5 {
        for b in 0..5 {
            let p = d.join(format!("a{a}/b{b}"));
            fs::create_dir_all(&p).unwrap();
            for f in 0..4 {
                fs::write(p.join(format!("f{f}")), b"").unwrap();
            }
        }
    }
    std::os::unix::fs::symlink(&d, d.join("a0/volta")).unwrap(); // ciclo: não pode ser seguido
    let x = walk_readdir(&d).unwrap();
    let y = walk_bulk(&d).unwrap();
    assert_eq!(x, y);
    assert_eq!(x, (31, 131, 0));
    let _ = fs::remove_dir_all(&d);
}

#[test]
fn bulk_sem_metadados_igual() {
    let d = tmp("semmeta");
    for i in 0..500 {
        fs::write(d.join(format!("x{i}")), b"").unwrap();
    }
    fs::create_dir(d.join("p")).unwrap();
    let a = key(list_readdir(&d).unwrap(), false);
    let b = key(list_bulk_attrs(&d, 4096, false).unwrap(), false);
    assert_eq!(a, b);
    let _ = fs::remove_dir_all(&d);
}

#[test]
fn fdopendir_igual_readdir() {
    let d = tmp("fdopen");
    for i in 0..800 {
        fs::write(d.join(format!("y{i}")), b"").unwrap();
    }
    fs::create_dir(d.join("p")).unwrap();
    std::os::unix::fs::symlink("/etc", d.join("l")).unwrap();
    fs::write(d.join("a\u{0301}.md"), b"").unwrap();
    let a = key(list_readdir(&d).unwrap(), false);
    let b = key(list_fdopendir(open_dir(&d).unwrap()).unwrap(), false);
    assert_eq!(a, b);
    let _ = fs::remove_dir_all(&d);
}
