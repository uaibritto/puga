//! A2 com conferência pelo descritor: cada cenário roda em todos os volumes de teste.
//! Cada asserção diz o volume e o cenário; a linha `RESULTADO` vai para o relatório.

mod common;
use common::*;
use p1_root_a2::{Identity, RootWatch, State, sys};
use std::path::Path;

fn report(vol: &str, scenario: &str, notes: p1_root_a2::Notes, state: &State) {
    println!("RESULTADO | {vol} | {scenario} | avisos=0x{:02x} | {}", notes.0, state.name());
}

fn names(state: &State) -> Vec<String> {
    match state {
        State::Found { dir, .. } => visible(sys::list_names(dir).unwrap()),
        _ => vec![],
    }
}

/// Nomes sem os arquivos AppleDouble (`._*`) que o macOS cria em volumes sem atributos
/// estendidos nativos, como o exFAT: são metadados do sistema, não conteúdo do projeto.
fn visible(names: Vec<Vec<u8>>) -> Vec<String> {
    names.iter().filter(|n| !n.starts_with(b"._")).map(|n| text(n)).collect()
}

fn expect_found_at(vol: &str, scenario: &str, state: &State, at: &Path) {
    match state {
        State::Found { path, .. } => assert_eq!(text(path), text(&bytes(at)), "{vol}: {scenario}: caminho"),
        other => panic!("{vol}: {scenario}: esperado encontrada em {at:?}, veio {}", other.name()),
    }
}

#[test]
fn renomeada() {
    for (vol, base) in volumes() {
        let w = workdir(&base, "renomeada");
        let r = w.join("projeto");
        make_root(&r, "main.rs");
        let mut rw = RootWatch::open(&bytes(&r)).unwrap();
        let to = w.join("projeto-renomeado");
        std::fs::rename(&r, &to).unwrap();
        settle();
        let (notes, st) = rw.check();
        report(&vol, "renomeada", notes, &st);
        assert!(notes.renamed(), "{vol}: RENAME esperado");
        expect_found_at(&vol, "renomeada", &st, &to);
        assert_eq!(names(&st), ["main.rs"], "{vol}: operações pelo descritor");
    }
}

#[test]
fn movida_e_substituta_no_caminho_antigo() {
    for (vol, base) in volumes() {
        let w = workdir(&base, "movida");
        let r = w.join("projeto");
        make_root(&r, "main.rs");
        let mut rw = RootWatch::open(&bytes(&r)).unwrap();
        std::fs::create_dir(w.join("outra")).unwrap();
        let to = w.join("outra/projeto");
        std::fs::rename(&r, &to).unwrap();
        make_root(&r, "SUBSTITUTA");
        settle();
        let (notes, st) = rw.check();
        report(&vol, "movida + pasta substituta no caminho antigo", notes, &st);
        expect_found_at(&vol, "movida", &st, &to);
        assert_eq!(names(&st), ["main.rs"], "{vol}: nunca a substituta");
        // A substituta tem outra identidade: aberta à parte, não confere.
        let sub = sys::open_path(&bytes(&r), sys::O_RDONLY | sys::O_DIRECTORY | sys::O_NOFOLLOW).unwrap();
        assert_ne!(Identity::of(&sub).unwrap(), rw.identity(), "{vol}: substituta com a mesma identidade");
    }
}

#[test]
fn pasta_acima_renomeada_sem_aviso() {
    for (vol, base) in volumes() {
        let w = workdir(&base, "acima");
        let r = w.join("acima/projeto");
        make_root(&r, "main.rs");
        let mut rw = RootWatch::open(&bytes(&r)).unwrap();
        std::fs::rename(w.join("acima"), w.join("acima-renomeada")).unwrap();
        settle();
        let (notes, st) = rw.check();
        report(&vol, "pasta acima renomeada", notes, &st);
        assert_eq!(notes.0, 0, "{vol}: a raiz não deveria receber aviso (por isso a conferência periódica)");
        expect_found_at(&vol, "acima", &st, &w.join("acima-renomeada/projeto"));
    }
}

#[test]
fn enviada_ao_lixo() {
    for (vol, base) in volumes() {
        let w = workdir(&base, "lixo");
        let r = w.join("projeto-lixo");
        make_root(&r, "main.rs");
        let mut rw = RootWatch::open(&bytes(&r)).unwrap();
        let Some(trashed) = trash(&r) else {
            println!("RESULTADO | {vol} | enviada ao Lixo | — | não executado (trash falhou)");
            continue;
        };
        settle();
        let (notes, st) = rw.check();
        report(&vol, "enviada ao Lixo", notes, &st);
        expect_found_at(&vol, "Lixo", &st, &trashed);
        let _ = std::fs::remove_dir_all(&trashed);
    }
}

#[test]
fn excluida() {
    for (vol, base) in volumes() {
        let w = workdir(&base, "excluida");
        let r = w.join("projeto");
        make_root(&r, "main.rs");
        let mut rw = RootWatch::open(&bytes(&r)).unwrap();
        std::fs::remove_dir_all(&r).unwrap();
        settle();
        let (notes, st) = rw.check();
        report(&vol, "excluída", notes, &st);
        assert!(notes.deleted(), "{vol}: DELETE esperado");
        assert!(matches!(st, State::NotFound { .. }), "{vol}: excluída deu {}", st.name());
    }
}

#[test]
fn excluida_e_substituta_no_mesmo_caminho() {
    for (vol, base) in volumes() {
        let w = workdir(&base, "substituida");
        let r = w.join("projeto");
        make_root(&r, "main.rs");
        let mut rw = RootWatch::open(&bytes(&r)).unwrap();
        std::fs::remove_dir_all(&r).unwrap();
        make_root(&r, "SUBSTITUTA");
        settle();
        let (notes, st) = rw.check();
        report(&vol, "excluída + pasta substituta no mesmo caminho", notes, &st);
        // O F_GETPATH devolve o caminho antigo; a conferência recusa a pasta nova.
        assert!(matches!(st, State::Replaced { .. }), "{vol}: substituta deu {}", st.name());
        // E continua recusando nas conferências seguintes.
        for _ in 0..5 {
            let (_, again) = rw.check();
            assert!(!matches!(again, State::Found { .. }), "{vol}: substituta aceita numa conferência seguinte");
        }
    }
}

#[test]
fn troca_so_de_maiusculas() {
    for (vol, base) in volumes() {
        let w = workdir(&base, "maiusculas");
        let r = w.join("projeto");
        make_root(&r, "main.rs");
        let mut rw = RootWatch::open(&bytes(&r)).unwrap();
        let to = w.join("Projeto");
        std::fs::rename(&r, &to).unwrap();
        settle();
        let (notes, st) = rw.check();
        report(&vol, "troca só de maiúsculas", notes, &st);
        expect_found_at(&vol, "maiúsculas", &st, &to);
    }
}

#[test]
fn operacoes_pelo_descritor_resistem_a_troca_depois_da_conferencia() {
    for (vol, base) in volumes() {
        let w = workdir(&base, "corrida");
        let r = w.join("projeto");
        make_root(&r, "main.rs");
        let mut rw = RootWatch::open(&bytes(&r)).unwrap();
        let (_, st) = rw.check();
        let State::Found { dir, .. } = st else { panic!("{vol}: raiz não encontrada") };
        // Entre a conferência e o uso, alguém troca a pasta no caminho.
        std::fs::rename(&r, w.join("longe")).unwrap();
        make_root(&r, "SUBSTITUTA");
        let listed = visible(sys::list_names(&dir).unwrap());
        println!("RESULTADO | {vol} | pasta trocada entre conferir e usar | — | lista pelo descritor: {listed:?}");
        assert_eq!(listed, ["main.rs"], "{vol}: o descritor conferido seguiu a pasta original");
        let f = sys::open_at(&dir, b"main.rs", sys::O_RDONLY | sys::O_NOFOLLOW | sys::O_CLOEXEC);
        assert!(f.is_ok(), "{vol}: openat relativo ao descritor");
    }
}

#[test]
fn link_simbolico_nunca_seguido() {
    for (vol, base) in volumes() {
        let w = workdir(&base, "link");
        let r = w.join("projeto");
        make_root(&r, "main.rs");
        let link = w.join("atalho");
        if std::os::unix::fs::symlink(&r, &link).is_err() {
            println!("RESULTADO | {vol} | link simbólico | — | volume não aceita links");
            continue;
        }
        let refused = RootWatch::open(&bytes(&link));
        println!("RESULTADO | {vol} | abrir a raiz por um link | — | {}", match &refused { Ok(_) => "aceito (ERRO)".into(), Err(e) => format!("recusado: {e}") });
        assert!(refused.is_err(), "{vol}: link no último componente não pode ser seguido");
        // Raiz movida e um link no caminho antigo apontando para ela: o candidato é o
        // caminho real, nunca o link.
        let mut rw = RootWatch::open(&bytes(&r)).unwrap();
        let to = w.join("real");
        std::fs::rename(&r, &to).unwrap();
        std::os::unix::fs::symlink(&to, &r).unwrap();
        settle();
        let (notes, st) = rw.check();
        report(&vol, "movida + link no caminho antigo", notes, &st);
        expect_found_at(&vol, "link", &st, &to);
    }
}

#[test]
fn movida_para_outro_volume() {
    let vols = volumes();
    if vols.len() < 2 {
        println!("RESULTADO | — | movida para outro volume | — | não executado (um volume só)");
        return;
    }
    let (vol, base) = &vols[0];
    let (other, obase) = &vols[1];
    let w = workdir(base, "outro-volume");
    let r = w.join("projeto");
    make_root(&r, "main.rs");
    let mut rw = RootWatch::open(&bytes(&r)).unwrap();
    let dst = workdir(obase, "outro-volume").join("projeto");
    let ok = std::process::Command::new("/bin/mv").arg(&r).arg(&dst).status().unwrap().success();
    assert!(ok);
    settle();
    let (notes, st) = rw.check();
    report(&format!("{vol} → {other}"), "movida para outro volume (cópia + exclusão)", notes, &st);
    assert!(!matches!(st, State::Found { .. }), "a cópia em outro volume tem outra identidade");
    assert!(!matches!(rw.reacquire(), State::Found { .. }));
}

#[test]
fn excluir_e_recriar_50_vezes() {
    for (vol, base) in volumes() {
        let w = workdir(&base, "recriar");
        let r = w.join("projeto");
        let mut accepted = 0;
        for i in 0..50 {
            make_root(&r, "main.rs");
            let mut rw = RootWatch::open(&bytes(&r)).unwrap();
            std::fs::remove_dir_all(&r).unwrap();
            make_root(&r, &format!("nova{i}"));
            if let (_, State::Found { .. }) = rw.check() { accepted += 1; }
            std::fs::remove_dir_all(&r).unwrap();
        }
        println!("RESULTADO | {vol} | excluir e recriar 50 vezes | — | pasta nova aceita {accepted}/50");
        assert_eq!(accepted, 0, "{vol}: uma pasta recriada foi aceita como a raiz");
    }
}

#[test]
fn conferencia_periodica_custo_e_sem_vazamento() {
    for (vol, base) in volumes() {
        let w = workdir(&base, "periodica");
        let r = w.join("projeto");
        make_root(&r, "main.rs");
        let mut rw = RootWatch::open(&bytes(&r)).unwrap();
        let _ = rw.check();
        let before = open_fds();
        let n = 2000;
        let t = std::time::Instant::now();
        for _ in 0..n {
            let (_, st) = rw.check();
            assert!(matches!(st, State::Found { moved: false, .. }));
        }
        let us = t.elapsed().as_secs_f64() * 1e6 / n as f64;
        let after = open_fds();
        println!("RESULTADO | {vol} | conferência periódica | — | {us:.1} µs por conferência; descritores antes={before} depois={after}");
        assert!(after <= before + 1, "{vol}: vazamento de descritores na conferência");
    }
}
