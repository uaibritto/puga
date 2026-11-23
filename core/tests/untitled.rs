//! Documento novo, sem arquivo (bloco 4, D1).

use std::fs;
use std::path::PathBuf;

use orka_core::{Document, SaveError};

fn temp_dir(name: &str) -> PathBuf {
    let d = std::env::temp_dir().join(format!("orka-untitled-{}-{}", std::process::id(), name));
    let _ = fs::remove_dir_all(&d);
    fs::create_dir_all(&d).unwrap();
    d
}

#[test]
fn novo_documento_vazio_sem_arquivo() {
    let doc = Document::new_untitled();
    assert!(doc.is_untitled());
    assert!(doc.bytes().is_empty());
    assert!(!doc.is_modified());
    assert!(!doc.can_undo());
    let info = doc.info();
    assert_eq!(info.name, "");
    assert_eq!(info.path, PathBuf::new());
    assert_eq!(info.size_bytes, 0);
}

#[test]
fn salvar_sem_arquivo_e_recusado_sem_gravar_nada() {
    let dir = temp_dir("recusa");
    let cwd_before: Vec<_> = fs::read_dir(&dir).unwrap().collect();
    let mut doc = Document::new_untitled();
    doc.replace_selection("olá\n").unwrap();
    assert!(doc.is_modified());
    assert_eq!(doc.save(), Err(SaveError::Untitled));
    assert_eq!(doc.verify_unchanged(), Err(SaveError::Untitled));
    // Continua modificado, com o texto intacto.
    assert!(doc.is_modified());
    assert_eq!(doc.bytes(), "olá\n".as_bytes());
    assert_eq!(fs::read_dir(&dir).unwrap().count(), cwd_before.len());
    fs::remove_dir_all(&dir).unwrap();
}

#[test]
fn salvar_como_da_um_arquivo_e_o_salvar_passa_a_funcionar() {
    let dir = temp_dir("salvar-como");
    let path = dir.join("novo.txt");
    let mut doc = Document::new_untitled();
    doc.replace_selection("primeira linha\n").unwrap();
    doc.save_as(&path).unwrap();
    assert!(!doc.is_untitled());
    assert!(!doc.is_modified());
    assert_eq!(fs::read(&path).unwrap(), b"primeira linha\n");
    assert_eq!(doc.info().name, "novo.txt");
    // Permissões de arquivo novo, como no "Salvar como…" do bloco 3.
    use std::os::unix::fs::PermissionsExt;
    assert_eq!(fs::metadata(&path).unwrap().permissions().mode() & 0o777, 0o644);
    doc.replace_selection("segunda\n").unwrap();
    doc.save().unwrap();
    assert_eq!(fs::read(&path).unwrap(), b"primeira linha\nsegunda\n");
    // Nenhum temporário ficou para trás.
    assert_eq!(fs::read_dir(&dir).unwrap().count(), 1);
    fs::remove_dir_all(&dir).unwrap();
}

#[test]
fn desfazer_ate_o_vazio_volta_a_nao_modificado() {
    let mut doc = Document::new_untitled();
    doc.replace_selection("abc").unwrap();
    assert!(doc.is_modified());
    doc.undo();
    assert!(doc.bytes().is_empty());
    assert!(!doc.is_modified());
    doc.redo();
    assert_eq!(doc.bytes(), b"abc");
}
