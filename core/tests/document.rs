//! Testes do bloco 1, critérios B5.1 a B5.12 (núcleo). Rodam em macOS real.

mod common;

use std::fs;
use std::os::unix::fs::{MetadataExt, PermissionsExt};
use std::path::Path;
use std::time::Instant;

use common::{Fault, TempDir, TestSys, run, sha256};
use orka_core::{Document, Durability, Encoding, LineEndings, OpenError, SaveError, SaveStage};

/// Estado observável de um arquivo: bytes, modo, inode, ACL e atributos estendidos.
#[derive(Debug, PartialEq)]
struct FileState {
    bytes: Vec<u8>,
    mode: u32,
    acl: String,
    xattrs: String,
}

fn state(p: &Path) -> FileState {
    let s = p.to_str().unwrap();
    let acl: String = run("/bin/ls", &["-le", s]).lines().skip(1).collect::<Vec<_>>().join("\n");
    FileState { bytes: fs::read(p).unwrap(), mode: fs::metadata(p).unwrap().permissions().mode(), acl, xattrs: run("/usr/bin/xattr", &["-l", s]) }
}

fn decorate(p: &Path) {
    let s = p.to_str().unwrap();
    fs::set_permissions(p, fs::Permissions::from_mode(0o640)).unwrap();
    run("/bin/chmod", &["+a", "everyone allow read", s]);
    run("/usr/bin/xattr", &["-w", "dev.orka.teste", "valor com acentuação", s]);
    run("/usr/bin/xattr", &["-w", "com.apple.quarantine", "0081;00000000;OrkaTeste;", s]);
}

const CASES: &[(&str, &[u8])] = &[
    ("lf", b"linha 1\nlinha 2\n"),
    ("crlf", b"linha 1\r\nlinha 2\r\n"),
    ("misto", b"a\nb\r\nc\rd"),
    ("bom", b"\xEF\xBB\xBFcom BOM\n"),
    ("bom-vazio", b"\xEF\xBB\xBF"),
    ("vazio", b""),
    ("sem-quebra-final", b"sem quebra final"),
    ("multibyte", "ação, 漢字, 🎉 e 𐐀\r\n".as_bytes()),
];

// ───────────── B5.1 ida e volta byte a byte ─────────────

#[test]
fn b5_1_ida_e_volta_byte_a_byte() {
    let d = TempDir::new("b51");
    for (name, bytes) in CASES {
        let p = d.file(name, bytes);
        let before = sha256(&p);
        let mut doc = Document::open(&p).unwrap();
        let report = doc.save().unwrap();
        assert_eq!(fs::read(&p).unwrap(), *bytes, "{name}: bytes diferentes");
        assert_eq!(sha256(&p), before, "{name}: SHA-256 diferente");
        assert_eq!(report.durability, Durability::Complete, "{name}");
        // Salvar de novo (o instantâneo foi atualizado) continua idêntico.
        doc.save().unwrap();
        assert_eq!(fs::read(&p).unwrap(), *bytes, "{name}: segundo salvamento");
    }
    assert_eq!(d.entries().len(), CASES.len(), "nenhum temporário deixado: {:?}", d.entries());
}

#[test]
fn b5_1_informacoes_do_documento() {
    let d = TempDir::new("b51i");
    let info = |bytes: &[u8]| Document::open(&d.file("x", bytes)).unwrap().info();
    let i = info(b"\xEF\xBB\xBFa\r\nb");
    assert_eq!((i.size_bytes, i.lines, i.encoding, i.line_endings), (7, 2, Encoding::Utf8WithBom, LineEndings::Crlf));
    let i = info(b"a\nb\n");
    assert_eq!((i.lines, i.encoding, i.line_endings), (2, Encoding::Utf8, LineEndings::Lf));
    assert_eq!(info(b"").lines, 0);
    assert_eq!(info(b"a\nb\r\n").line_endings, LineEndings::Mixed);
    assert_eq!(info(b"abc").line_endings, LineEndings::None);
}

// ───────────── B5.2 abrir não modifica ─────────────

#[test]
fn b5_2_abrir_nao_modifica() {
    let d = TempDir::new("b52");
    let ok = d.file("ok.txt", "conteúdo\n".as_bytes());
    let bad = d.file("bad.txt", b"abc\xFFdef");
    for p in [&ok, &bad] {
        decorate(p);
        let before = state(p);
        let ino = fs::metadata(p).unwrap().ino();
        let _ = Document::open(p);
        assert_eq!(state(p), before, "{p:?} mudou ao abrir");
        assert_eq!(fs::metadata(p).unwrap().ino(), ino);
    }
    assert!(Document::open(&bad).is_err());
    assert_eq!(d.entries(), vec!["bad.txt", "ok.txt"]);
}

// ───────────── B5.3 falhas de leitura ─────────────

#[test]
fn b5_3_falhas_de_leitura() {
    let d = TempDir::new("b53");
    assert_eq!(Document::open(&d.path().join("nao-existe")).err(), Some(OpenError::NotFound));

    let locked = d.file("trancado", b"x");
    let before = state(&locked);
    fs::set_permissions(&locked, fs::Permissions::from_mode(0o000)).unwrap();
    assert_eq!(Document::open(&locked).err(), Some(OpenError::PermissionDenied));
    fs::set_permissions(&locked, fs::Permissions::from_mode(before.mode)).unwrap();
    assert_eq!(state(&locked), before);

    fs::create_dir(d.path().join("pasta")).unwrap();
    assert_eq!(Document::open(&d.path().join("pasta")).err(), Some(OpenError::IsDirectory));

    let fifo = d.path().join("fifo");
    run("/usr/bin/mkfifo", &[fifo.to_str().unwrap()]);
    assert_eq!(Document::open(&fifo).err(), Some(OpenError::NotRegularFile));

    let bad = d.file("latin1", b"caf\xE9\n");
    assert_eq!(Document::open(&bad).err(), Some(OpenError::InvalidUtf8 { offset: 3 }));
    let bad_bom = d.file("bom-invalido", b"\xEF\xBB\xBFok\xC3");
    assert_eq!(Document::open(&bad_bom).err(), Some(OpenError::InvalidUtf8 { offset: 2 }));

    let utf16 = d.file("utf16", b"\xFF\xFEa\x00\n\x00");
    assert_eq!(Document::open(&utf16).err(), Some(OpenError::UnsupportedEncoding { encoding: "UTF-16 LE".into() }));
    assert_eq!(fs::read(&utf16).unwrap(), b"\xFF\xFEa\x00\n\x00");

    // Um documento já aberto não é afetado por uma abertura que falha.
    let good = d.file("bom", b"intacto\n");
    let doc = Document::open(&good).unwrap();
    assert!(Document::open(&bad).is_err());
    assert_eq!(doc.info().size_bytes, 8);
}

// ───────────── B5.4 falhas de escrita e substituição ─────────────

fn assert_intact(d: &TempDir, p: &Path, before: &FileState, expected_entries: &[&str]) {
    assert_eq!(&state(p), before, "original alterado");
    assert_eq!(d.entries(), expected_entries, "temporário deixado para trás");
}

#[test]
fn b5_4_pasta_sem_permissao_de_escrita() {
    let d = TempDir::new("b54a");
    let p = d.file("f.txt", b"original\n");
    let mut doc = Document::open(&p).unwrap();
    let before = state(&p);
    fs::set_permissions(d.path(), fs::Permissions::from_mode(0o555)).unwrap();
    let r = doc.save();
    fs::set_permissions(d.path(), fs::Permissions::from_mode(0o755)).unwrap();
    assert_eq!(r, Err(SaveError::PermissionDenied { stage: SaveStage::CreateTemp }));
    assert_intact(&d, &p, &before, &["f.txt"]);
}

#[test]
fn b5_4_falhas_injetadas_de_escrita_metadados_e_troca() {
    for (fault, stage) in [(Fault::Write, SaveStage::Write), (Fault::Metadata, SaveStage::Metadata), (Fault::Rename, SaveStage::Rename)] {
        let d = TempDir::new("b54b");
        let p = d.file("f.txt", b"original\n");
        decorate(&p);
        let mut doc = Document::open(&p).unwrap();
        let before = state(&p);
        let sys = TestSys::new(&[fault]);
        match doc.save_with(&sys) {
            Err(SaveError::Io { stage: s, .. }) => assert_eq!(s, stage, "{fault:?}"),
            other => panic!("{fault:?}: esperado erro em {stage:?}, veio {other:?}"),
        }
        assert_intact(&d, &p, &before, &["f.txt"]);
        // O documento continua salvável depois da falha.
        assert!(doc.save().is_ok(), "{fault:?}: salvar de novo falhou");
        assert_eq!(fs::read(&p).unwrap(), b"original\n");
    }
}

// ───────────── B5.5 a B5.8 sincronização ─────────────

#[test]
fn b5_5_full_fsync_bem_sucedido_em_apfs() {
    let d = TempDir::new("b55");
    let dev = run("/bin/df", &["-P", d.path().to_str().unwrap()]).lines().nth(1).unwrap().split_whitespace().next().unwrap().to_string();
    let mount = run("/sbin/mount", &[]);
    let line = mount.lines().find(|l| l.starts_with(&format!("{dev} on "))).unwrap().to_string();
    assert!(line.contains("(apfs"), "o teste precisa de um volume APFS: {line}");
    let p = d.file("f.txt", b"dados\n");
    let mut doc = Document::open(&p).unwrap();
    let sys = TestSys::new(&[]);
    let report = doc.save_with(&sys).unwrap();
    assert!(sys.called("full_fsync:ok"), "chamadas: {:?}", sys.calls.borrow());
    assert!(!sys.called("fsync"), "fsync alternativo não deveria ser usado");
    assert!(sys.called("fsync_dir"));
    assert_eq!(report.durability, Durability::Complete);
    assert_eq!(report.note, None);
}

#[test]
fn b5_6_alternativa_fsync_quando_nao_suportado() {
    let d = TempDir::new("b56");
    let p = d.file("f.txt", b"dados\n");
    let mut doc = Document::open(&p).unwrap();
    let ino = fs::metadata(&p).unwrap().ino();
    let sys = TestSys::new(&[Fault::FullSyncUnsupported]);
    let report = doc.save_with(&sys).unwrap();
    assert!(sys.called("full_fsync:unsupported") && sys.called("fsync"));
    assert_eq!(report.durability, Durability::Reduced);
    assert!(report.note.unwrap().contains("fsync"));
    assert_ne!(fs::metadata(&p).unwrap().ino(), ino, "a troca aconteceu");
    assert_eq!(fs::read(&p).unwrap(), b"dados\n");
}

#[test]
fn b5_7_falha_de_sincronizacao_antes_da_troca() {
    // (a) F_FULLFSYNC falha por outro motivo: aborta SEM recorrer ao fsync.
    // (b) F_FULLFSYNC não suportado e o fsync alternativo falha: aborta.
    for (faults, must_not_fsync) in [(&[Fault::FullSyncFailed][..], true), (&[Fault::FullSyncUnsupported, Fault::FsyncFailed][..], false)] {
        let d = TempDir::new("b57");
        let p = d.file("f.txt", b"original\n");
        decorate(&p);
        let mut doc = Document::open(&p).unwrap();
        let before = state(&p);
        let ino = fs::metadata(&p).unwrap().ino();
        let sys = TestSys::new(faults);
        match doc.save_with(&sys) {
            Err(SaveError::Io { stage: SaveStage::Sync, .. }) => {}
            other => panic!("{faults:?}: {other:?}"),
        }
        assert_eq!(!sys.called("fsync"), must_not_fsync, "{faults:?}: chamadas {:?}", sys.calls.borrow());
        assert!(!sys.called("rename"), "{faults:?}: a troca não pode acontecer");
        assert_eq!(fs::metadata(&p).unwrap().ino(), ino);
        assert_intact(&d, &p, &before, &["f.txt"]);
    }
}

#[test]
fn b5_8_falha_do_fsync_da_pasta_depois_da_troca() {
    let d = TempDir::new("b58");
    let p = d.file("f.txt", b"dados\n");
    let mut doc = Document::open(&p).unwrap();
    let ino = fs::metadata(&p).unwrap().ino();
    let sys = TestSys::new(&[Fault::DirSync]);
    let report = doc.save_with(&sys).unwrap();
    assert_eq!(report.durability, Durability::NoGuarantee);
    assert!(report.note.unwrap().contains("sem garantia"));
    assert_ne!(fs::metadata(&p).unwrap().ino(), ino, "o arquivo novo está no lugar");
    assert_eq!(fs::read(&p).unwrap(), b"dados\n");
    assert_eq!(d.entries(), vec!["f.txt"]);
    // O instantâneo acompanhou a troca: salvar de novo não acusa alteração externa.
    assert!(doc.save().is_ok());
}

// ───────────── B5.9 alteração externa ─────────────

fn refused(doc: &mut Document) -> bool {
    matches!(doc.save(), Err(SaveError::ExternallyModified { .. }))
}

#[test]
fn b5_9_alteracao_externa_mesmo_tamanho_e_data() {
    let d = TempDir::new("b59a");
    let p = d.file("f.txt", b"versao A\n");
    let mut doc = Document::open(&p).unwrap();
    let mtime = fs::metadata(&p).unwrap().modified().unwrap();
    let ino = fs::metadata(&p).unwrap().ino();
    fs::write(&p, b"versao B\n").unwrap(); // mesmo tamanho, gravado no mesmo inode
    fs::File::options().write(true).open(&p).unwrap().set_modified(mtime).unwrap();
    let meta = fs::metadata(&p).unwrap();
    assert_eq!((meta.len(), meta.modified().unwrap(), meta.ino()), (9, mtime, ino), "pré-condição: tamanho, data e inode iguais");
    assert!(refused(&mut doc));
    assert_eq!(fs::read(&p).unwrap(), b"versao B\n", "a alteração externa foi preservada");
    assert_eq!(d.entries(), vec!["f.txt"]);
}

#[test]
fn b5_9_alteracao_externa_substituido_e_apagado() {
    let d = TempDir::new("b59b");
    let p = d.file("f.txt", b"original\n");
    let mut doc = Document::open(&p).unwrap();
    let other = d.file("outro", b"original\n"); // mesmo conteúdo, outro arquivo
    fs::rename(&other, &p).unwrap();
    assert!(refused(&mut doc), "substituído por outro arquivo");

    let mut doc = Document::open(&p).unwrap();
    fs::remove_file(&p).unwrap();
    assert!(refused(&mut doc), "apagado");
    assert!(!p.exists(), "nada foi gravado");
    assert!(d.entries().is_empty());

    let p = d.file("g.txt", b"abc");
    let mut doc = Document::open(&p).unwrap();
    fs::write(&p, b"abcd").unwrap();
    assert!(refused(&mut doc), "tamanho diferente");
}

// ───────────── B5.10 metadados em macOS real ─────────────

#[test]
fn b5_10_metadados_preservados() {
    let d = TempDir::new("b510");
    let p = d.file("f.txt", b"dados\n");
    decorate(&p);
    let before = state(&p);
    assert!(before.acl.contains("everyone allow read"), "ACL presente: {}", before.acl);
    assert!(before.xattrs.contains("com.apple.quarantine") && before.xattrs.contains("dev.orka.teste"));
    let ino = fs::metadata(&p).unwrap().ino();
    Document::open(&p).unwrap().save().unwrap();
    assert_ne!(fs::metadata(&p).unwrap().ino(), ino, "o arquivo foi substituído");
    assert_eq!(state(&p), before, "permissões, ACL, xattrs e conteúdo preservados");
}

#[test]
fn b5_10_symlink_continua_symlink() {
    let d = TempDir::new("b510s");
    let target = d.file("alvo.txt", b"dados\n");
    let link = d.path().join("link.txt");
    std::os::unix::fs::symlink(&target, &link).unwrap();
    let ino = fs::metadata(&target).unwrap().ino();
    let mut doc = Document::open(&link).unwrap();
    assert_eq!(doc.info().path, target);
    doc.save().unwrap();
    assert!(fs::symlink_metadata(&link).unwrap().file_type().is_symlink(), "o link continua link");
    assert_eq!(fs::read_link(&link).unwrap(), target);
    assert_ne!(fs::metadata(&target).unwrap().ino(), ino, "o destino recebeu o arquivo novo");
    assert_eq!(fs::read(&target).unwrap(), b"dados\n");
}

// ───────────── B5.11 disco cheio real ─────────────

#[test]
#[ignore = "cria e monta uma imagem de disco local; rodar com --ignored"]
fn b5_11_disco_cheio_real() {
    let d = TempDir::new("b511");
    let img = d.path().join("cheio.dmg");
    let mnt = d.path().join("mnt");
    fs::create_dir(&mnt).unwrap();
    run("/usr/bin/hdiutil", &["create", "-size", "4m", "-fs", "HFS+", "-volname", "OrkaCheio", "-layout", "NONE", img.to_str().unwrap()]);
    run("/usr/bin/hdiutil", &["attach", "-nobrowse", "-noautoopen", "-mountpoint", mnt.to_str().unwrap(), img.to_str().unwrap()]);
    let detach = || {
        let _ = std::process::Command::new("/usr/bin/hdiutil").args(["detach", "-force", mnt.to_str().unwrap()]).status();
    };
    let result = std::panic::catch_unwind(|| {
        let p = mnt.join("f.txt");
        let content = vec![b'x'; 1 << 20];
        fs::write(&p, &content).unwrap();
        let mut doc = Document::open(&p).unwrap();
        // Enche o volume até não caber outra cópia do arquivo.
        let filler = mnt.join("enchimento");
        let mut f = fs::File::create(&filler).unwrap();
        let block = vec![0u8; 64 * 1024];
        while std::io::Write::write_all(&mut f, &block).is_ok() {}
        drop(f);
        let before = fs::read(&p).unwrap();
        let r = doc.save();
        assert!(matches!(r, Err(SaveError::Io { stage: SaveStage::Write, .. })), "esperado erro de gravação: {r:?}");
        assert_eq!(fs::read(&p).unwrap(), before, "original intacto");
        let mut left: Vec<String> = fs::read_dir(&mnt).unwrap().map(|e| e.unwrap().file_name().to_string_lossy().into_owned()).filter(|n| n.ends_with(".tmp")).collect();
        left.sort();
        assert!(left.is_empty(), "temporário deixado: {left:?}");
        println!("B5.11: disco cheio → {r:?}");
    });
    detach();
    result.unwrap();
}

// ───────────── B5.12 arquivo grande ─────────────

#[test]
#[ignore = "100 MiB; rodar em release com --ignored"]
fn b5_12_arquivo_de_100_mib() {
    let d = TempDir::new("b512");
    let line = "fn exemplo() { let ação = \"漢字 🎉\"; }\r\n".as_bytes();
    let mut content = Vec::with_capacity(100 << 20);
    while content.len() + line.len() <= 100 << 20 {
        content.extend_from_slice(line);
    }
    let p = d.file("grande.rs", &content);
    let before = sha256(&p);

    let t = Instant::now();
    let mut doc = Document::open(&p).unwrap();
    let open = t.elapsed();
    let t = Instant::now();
    let info = doc.info();
    let info_t = t.elapsed();
    let t = Instant::now();
    doc.verify_unchanged().unwrap();
    let verify = t.elapsed();
    let t = Instant::now();
    let report = doc.save().unwrap();
    let save = t.elapsed();

    assert_eq!(sha256(&p), before, "ida e volta idêntica");
    assert_eq!(report.durability, Durability::Complete);
    println!(
        "B5.12: {} bytes, {} linhas; abrir {open:?}; info {info_t:?}; verificação {verify:?}; salvar (verificação + gravação + F_FULLFSYNC + troca) {save:?}",
        content.len(),
        info.lines
    );
    assert!(open.as_secs_f64() < 1.0, "abrir 100 MiB levou {open:?} (limite 1 s)");
}
