//! Ejeção, remontagem e readoção (imagens de disco de `P1_A2_IMAGES`:
//! "rótulo=ponto-de-montagem=imagem.dmg;..."). Sem imagens, o teste avisa e não roda.

mod common;
use common::*;
use p1_root_a2::{RootWatch, State};
use std::path::Path;
use std::process::Command;

fn detach(mnt: &Path) { assert!(Command::new("hdiutil").args(["detach", "-quiet"]).arg(mnt).status().unwrap().success()); }
fn attach(mnt: &Path, dmg: &str) {
    assert!(Command::new("hdiutil").args(["attach", "-quiet", "-nobrowse", "-mountpoint"]).arg(mnt).arg(dmg).status().unwrap().success());
}

#[test]
fn ejetar_remontar_e_readotar() {
    let Ok(list) = std::env::var("P1_A2_IMAGES") else {
        println!("RESULTADO | — | ejeção e readoção | — | não executado (sem imagens)");
        return;
    };
    for item in list.split(';').filter(|s| !s.is_empty()) {
        let mut parts = item.splitn(3, '=');
        let (vol, mnt, dmg) = (parts.next().unwrap(), Path::new(parts.next().unwrap()), parts.next().unwrap());
        let w = workdir(&mnt.join("work"), "ejecao");
        let r = w.join("projeto");
        make_root(&r, "main.rs");
        let mut rw = RootWatch::open(&bytes(&r)).unwrap();
        let before = open_fds();

        // 1. Ejetado com o descritor aberto: REVOKE, "volume indisponível", descritor solto.
        detach(mnt);
        settle();
        let (notes, st) = rw.check();
        println!("RESULTADO | {vol} | volume ejetado | avisos=0x{:02x} | {}", notes.0, st.name());
        assert!(matches!(st, State::VolumeGone), "{vol}: ejeção deu {}", st.name());
        assert!(!rw.is_armed());
        assert!(open_fds() < before, "{vol}: descritor da raiz fechado depois da ejeção");

        // 2. Volume de volta: readoção só pela identidade conferida.
        let gone = rw.reacquire();
        println!("RESULTADO | {vol} | readoção com o volume ausente | — | {}", gone.name());
        assert!(!matches!(gone, State::Found { .. }));
        attach(mnt, dmg);
        let back = rw.reacquire();
        println!("RESULTADO | {vol} | readoção depois de remontar | — | {}", back.name());
        assert!(matches!(back, State::Found { .. }), "{vol}: readoção deu {}", back.name());
        assert!(rw.is_armed(), "{vol}: volta a observar");

        // 3. Observação funciona depois da readoção.
        let to = w.join("projeto-depois");
        std::fs::rename(&r, &to).unwrap();
        settle();
        let (notes, st) = rw.check();
        println!("RESULTADO | {vol} | renomeada depois da readoção | avisos=0x{:02x} | {}", notes.0, st.name());
        assert!(notes.renamed() && matches!(st, State::Found { moved: true, .. }));

        // 3b. Controle: um descritor comum (O_RDONLY) da pasta impede ejetar. É por isso
        //     que o candidato conferido é aberto com O_EVTONLY.
        let plain = p1_root_a2::sys::open_path(&bytes(&to), p1_root_a2::sys::O_RDONLY | p1_root_a2::sys::O_DIRECTORY | p1_root_a2::sys::O_CLOEXEC).unwrap();
        let refused = !Command::new("hdiutil").args(["detach", "-quiet"]).arg(mnt).stderr(std::process::Stdio::null()).status().unwrap().success();
        println!("RESULTADO | {vol} | controle: ejetar com descritor O_RDONLY da pasta aberto | — | {}", if refused { "recusado (volume em uso)" } else { "ejetado" });
        assert!(refused, "{vol}: esperado que O_RDONLY impedisse a ejeção");
        drop(plain);

        // 4. O descritor conferido (`st`, ainda aberto) não impede ejetar. Depois,
        //    remontar e achar OUTRA pasta no caminho: nunca readotada.
        let State::Found { dir: held, .. } = st else { unreachable!() };
        let ejected = Command::new("hdiutil").args(["detach", "-quiet"]).arg(mnt).status().unwrap().success();
        println!("RESULTADO | {vol} | ejetar com o descritor conferido aberto | — | {}", if ejected { "ejetado" } else { "RECUSADO (volume em uso)" });
        assert!(ejected, "{vol}: o descritor conferido impediu a ejeção");
        drop(held);
        let _ = rw.check();
        attach(mnt, dmg);
        std::fs::remove_dir_all(&to).unwrap();
        make_root(&to, "SUBSTITUTA");
        let st = rw.reacquire();
        println!("RESULTADO | {vol} | remontado com outra pasta no caminho | — | {}", st.name());
        assert!(matches!(st, State::Replaced { .. }), "{vol}: substituta deu {}", st.name());
        let _ = std::fs::remove_dir_all(&w);
    }
}
