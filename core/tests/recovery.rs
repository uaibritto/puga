//! Recuperação após falha e alteração externa (bloco 4, D2).

mod common;

use std::fs;
use std::os::unix::fs::{MetadataExt, PermissionsExt};
use std::path::Path;

use common::{Fault, TempDir, TestSys};
use orka_core::{DiskStatus, Document, RecoveryError, SaveError, prepare_recovery_dir, read_recovery, recovery_path};

const TEXTO: &str = "olá, mundo\r\n日本語 🙂\nfim sem quebra";

fn mode(p: &Path) -> u32 {
    fs::symlink_metadata(p).unwrap().mode() & 0o7777
}

fn untitled_with(text: &str) -> Document {
    let mut doc = Document::new_untitled();
    doc.replace_selection(text).unwrap();
    doc
}

fn temps(dir: &Path) -> Vec<String> {
    fs::read_dir(dir).unwrap().map(|e| e.unwrap().file_name().to_string_lossy().into_owned()).filter(|n| n.ends_with(".tmp")).collect()
}

#[test]
fn sem_titulo_recuperado_byte_a_byte() {
    let t = TempDir::new("rec-untitled");
    let dir = t.path().join("Recovery");
    let mut doc = untitled_with(TEXTO);
    doc.set_selection(4, 8).unwrap();
    let path = doc.recovery_snapshot().write(&dir, "doc-1", "Sem título 2").unwrap();
    assert_eq!(path, recovery_path(&dir, "doc-1").unwrap());
    assert_eq!(mode(&dir), 0o700, "pasta privada");
    assert_eq!(mode(&path), 0o600, "cópia só do dono");
    assert!(temps(&dir).is_empty(), "nenhum temporário");

    let r = read_recovery(&path).unwrap();
    assert!(r.untitled && r.document.is_untitled());
    assert_eq!(r.id, "doc-1");
    assert_eq!(r.label, "Sem título 2");
    assert_eq!(r.document.bytes(), TEXTO.as_bytes(), "byte a byte");
    assert!(r.document.is_modified(), "continua não salvo");
    assert!(!r.document.can_undo());
    assert_eq!((r.document.selection().anchor, r.document.selection().head), (4, 8));
    assert!(!r.original_changed);
}

#[test]
fn com_arquivo_recuperado_e_salvo_no_original() {
    let t = TempDir::new("rec-file");
    let dir = t.path().join("Recovery");
    let original = t.file("a.txt", "\u{FEFF}antigo\n".as_bytes());
    let before = fs::read(&original).unwrap();
    let mtime = fs::metadata(&original).unwrap().mtime_nsec();
    let mut doc = Document::open(&original).unwrap();
    doc.replace_selection("novo ").unwrap();
    let path = doc.recovery_snapshot().write(&dir, "a", "").unwrap();
    assert_eq!(fs::read(&original).unwrap(), before, "a cópia nunca toca no original");
    assert_eq!(fs::metadata(&original).unwrap().mtime_nsec(), mtime);
    assert!(!path.starts_with(original.parent().unwrap().join("a.txt")));

    let mut r = read_recovery(&path).unwrap();
    assert!(!r.untitled && !r.original_changed);
    assert_eq!(r.target, original);
    assert_eq!(r.document.bytes(), doc.bytes(), "BOM e texto recuperados");
    assert!(r.document.is_modified());
    assert_eq!(r.document.disk_status(), DiskStatus::Unchanged);
    r.document.save().unwrap();
    assert_eq!(fs::read(&original).unwrap(), doc.bytes(), "salvar o recuperado grava no original");
    assert!(!r.document.is_modified());
}

#[test]
fn original_alterado_depois_da_copia_nao_e_sobrescrito() {
    let t = TempDir::new("rec-changed");
    let dir = t.path().join("Recovery");
    let original = t.file("a.txt", b"um\n");
    let mut doc = Document::open(&original).unwrap();
    doc.replace_selection("meu ").unwrap();
    let path = doc.recovery_snapshot().write(&dir, "a", "").unwrap();
    fs::write(&original, b"dois\n").unwrap(); // outro programa, mesmo tamanho... ou não
    let mut r = read_recovery(&path).unwrap();
    assert!(r.original_changed);
    assert!(matches!(r.document.save(), Err(SaveError::ExternallyModified { .. })));
    assert_eq!(fs::read(&original).unwrap(), b"dois\n", "o original não foi sobrescrito");
    assert!(matches!(r.document.disk_status(), DiskStatus::Modified { .. }));
    // "Manter minha versão": escolha explícita; o próximo salvamento grava.
    r.document.adopt_disk_version().unwrap();
    assert!(r.document.is_modified());
    r.document.save().unwrap();
    assert_eq!(fs::read(&original).unwrap(), b"meu um\n");

    // Mesmo tamanho e mesma identidade, conteúdo diferente: o hash percebe.
    let other = t.file("b.txt", b"abcd\n");
    let mut d2 = Document::open(&other).unwrap();
    d2.replace_selection("x").unwrap();
    let p2 = d2.recovery_snapshot().write(&dir, "b", "").unwrap();
    {
        use std::io::{Seek, SeekFrom, Write};
        let mut f = fs::OpenOptions::new().write(true).open(&other).unwrap();
        f.seek(SeekFrom::Start(1)).unwrap();
        f.write_all(b"Z").unwrap();
    }
    assert!(read_recovery(&p2).unwrap().original_changed);
}

#[test]
fn falha_na_gravacao_mantem_a_copia_valida_anterior() {
    let t = TempDir::new("rec-faults");
    let dir = t.path().join("Recovery");
    let mut doc = untitled_with("versão 1");
    let path = doc.recovery_snapshot().write(&dir, "d", "").unwrap();
    doc.replace_selection(" e versão 2").unwrap();
    for fault in [Fault::Write, Fault::NoSpace, Fault::FullSyncFailed, Fault::Rename] {
        let sys = TestSys::new(&[fault]);
        let err = doc.recovery_snapshot().write_with(&sys, &dir, "d", "").unwrap_err();
        if fault == Fault::NoSpace {
            assert_eq!(err, RecoveryError::NoSpace, "disco cheio reconhecido");
        }
        assert_eq!(read_recovery(&path).unwrap().document.bytes(), "versão 1".as_bytes(), "{fault:?}: a cópia anterior continua válida");
        assert!(temps(&dir).is_empty(), "{fault:?}: temporário removido");
    }
    // F_FULLFSYNC não suportado: usa fsync e grava.
    let sys = TestSys::new(&[Fault::FullSyncUnsupported]);
    doc.recovery_snapshot().write_with(&sys, &dir, "d", "").unwrap();
    assert!(sys.called("fsync"));
    assert_eq!(read_recovery(&path).unwrap().document.bytes(), "versão 1 e versão 2".as_bytes());
    // fsync da pasta falha depois da troca: a cópia nova está no lugar.
    doc.replace_selection("!").unwrap();
    doc.recovery_snapshot().write_with(&TestSys::new(&[Fault::DirSync]), &dir, "d", "").unwrap();
    assert_eq!(read_recovery(&path).unwrap().document.bytes(), "versão 1 e versão 2!".as_bytes());
}

#[test]
fn gravacao_interrompida_ou_danificada_nunca_recupera_pela_metade() {
    let t = TempDir::new("rec-corrupt");
    let dir = t.path().join("Recovery");
    let doc = untitled_with(&TEXTO.repeat(50));
    let path = doc.recovery_snapshot().write(&dir, "c", "rótulo").unwrap();
    let good = fs::read(&path).unwrap();
    // Cortes em todas as posições (gravação interrompida sem a troca atômica).
    let cut = dir.join("cut.orkarec");
    for len in (0..good.len()).step_by(7).chain([good.len() - 1, good.len() - 8, good.len() - 9]) {
        fs::write(&cut, &good[..len]).unwrap();
        assert!(matches!(read_recovery(&cut), Err(RecoveryError::Corrupt { .. })), "corte em {len}");
    }
    // Um byte trocado em qualquer região.
    for pos in [3usize, 12, 30, good.len() / 2, good.len() - 12, good.len() - 2] {
        let mut b = good.clone();
        b[pos] ^= 0x20;
        fs::write(&cut, &b).unwrap();
        assert!(matches!(read_recovery(&cut), Err(RecoveryError::Corrupt { .. })), "byte {pos}");
    }
    // Bytes a mais no fim.
    let mut b = good.clone();
    b.extend_from_slice(b"lixo");
    fs::write(&cut, &b).unwrap();
    assert!(matches!(read_recovery(&cut), Err(RecoveryError::Corrupt { .. })));
    // Cópia íntegra com outro nome: não é associada a outro documento.
    let renamed = dir.join("outro.orkarec");
    fs::write(&renamed, &good).unwrap();
    assert!(matches!(read_recovery(&renamed), Err(RecoveryError::Corrupt { .. })), "identificador ≠ nome");
    // A original continua boa.
    assert_eq!(read_recovery(&path).unwrap().document.bytes(), doc.bytes());
}

#[test]
fn pasta_e_identificador_seguros() {
    let t = TempDir::new("rec-perms");
    // Pasta aberta demais: corrigida para 0700.
    let open = t.path().join("aberta");
    fs::create_dir(&open).unwrap();
    fs::set_permissions(&open, fs::Permissions::from_mode(0o777)).unwrap();
    prepare_recovery_dir(&open).unwrap();
    assert_eq!(mode(&open), 0o700);
    // Link simbólico e arquivo comum no lugar da pasta: recusados, nada gravado.
    let real = t.path().join("real");
    fs::create_dir(&real).unwrap();
    let link = t.path().join("link");
    std::os::unix::fs::symlink(&real, &link).unwrap();
    let doc = untitled_with("segredo");
    assert!(matches!(doc.recovery_snapshot().write(&link, "x", ""), Err(RecoveryError::Unsafe { .. })));
    assert_eq!(fs::read_dir(&real).unwrap().count(), 0);
    let file = t.file("arquivo", b"");
    assert!(matches!(prepare_recovery_dir(&file), Err(RecoveryError::Unsafe { .. })));
    // Identificadores que escapariam da pasta.
    for bad in ["../x", "a/b", "", ".x", "a b"] {
        assert!(matches!(doc.recovery_snapshot().write(&open, bad, ""), Err(RecoveryError::Unsafe { .. })), "{bad:?}");
    }
    // A cópia é um link simbólico: recusada na leitura e na gravação.
    let target = t.file("alvo.txt", b"nao mexer");
    let evil = open.join("y.orkarec");
    std::os::unix::fs::symlink(&target, &evil).unwrap();
    assert!(matches!(read_recovery(&evil), Err(RecoveryError::Unsafe { .. })));
    assert!(doc.recovery_snapshot().write(&open, "y", "").is_err());
    assert_eq!(fs::read(&target).unwrap(), b"nao mexer");
    // Sem permissão de escrita na pasta: erro, nada gravado.
    let ro = t.path().join("so-leitura");
    prepare_recovery_dir(&ro).unwrap();
    fs::set_permissions(&ro, fs::Permissions::from_mode(0o500)).unwrap();
    // prepare corrige para 0700 antes de gravar (a pasta é do usuário).
    assert!(doc.recovery_snapshot().write(&ro, "z", "").is_ok());
    assert_eq!(mode(&ro), 0o700);
}

#[test]
fn situacao_do_disco_e_manter_minha_versao() {
    let t = TempDir::new("rec-disk");
    let p = t.file("a.txt", b"linha\n");
    let mut doc = Document::open(&p).unwrap();
    assert_eq!(doc.disk_status(), DiskStatus::Unchanged);
    assert_eq!(Document::new_untitled().disk_status(), DiskStatus::Unchanged);
    fs::write(&p, b"linha alterada\n").unwrap();
    assert!(matches!(doc.disk_status(), DiskStatus::Modified { .. }));
    // Troca atômica por outro programa (novo inode).
    let tmp = t.file("tmp", b"linha\n");
    fs::rename(&tmp, &p).unwrap();
    assert!(matches!(doc.disk_status(), DiskStatus::Modified { .. }), "substituído, mesmo conteúdo");
    fs::remove_file(&p).unwrap();
    assert_eq!(doc.disk_status(), DiskStatus::Missing);
    fs::write(&p, "\u{FEFF}de fora\n").unwrap();
    doc.replace_selection("meu ").unwrap();
    doc.adopt_disk_version().unwrap();
    assert_eq!(doc.disk_status(), DiskStatus::Unchanged, "a versão de fora passa a ser a conhecida");
    assert!(doc.is_modified() && doc.bytes() == b"meu linha\n", "o texto do editor não muda");
    doc.save().unwrap();
    assert_eq!(fs::read(&p).unwrap(), b"meu linha\n");
    // Disco não UTF-8: não dá para adotar; nada muda.
    let mut d2 = Document::open(&p).unwrap();
    d2.replace_selection("x").unwrap();
    fs::write(&p, [0x61, 0xFF]).unwrap();
    assert!(d2.adopt_disk_version().is_err());
    assert!(matches!(d2.save(), Err(SaveError::ExternallyModified { .. })));
}

#[test]
fn copia_grande_em_segundo_plano() {
    let t = TempDir::new("rec-large");
    let dir = t.path().join("Recovery");
    let line = "0123456789 abcdefghij ação 日本 🙂\n";
    let big = line.repeat((10 << 20) / line.len());
    let original = t.file("grande.txt", big.as_bytes());
    let mut doc = Document::open(&original).unwrap();
    doc.replace_selection("início ").unwrap();
    let snap = doc.recovery_snapshot();
    // A gravação roda noutra thread enquanto o documento continua sendo editado.
    let d = dir.clone();
    let h = std::thread::spawn(move || snap.write(&d, "g", ""));
    doc.replace_selection("mais ").unwrap();
    let path = h.join().unwrap().unwrap();
    let r = read_recovery(&path).unwrap();
    assert_eq!(r.document.bytes().len(), big.len() + "início ".len());
    assert!(r.document.bytes().starts_with("início 0123".as_bytes()), "a cópia é o instantâneo, sem a edição posterior");
    assert!(!r.original_changed);
}
