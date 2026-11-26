//! Raízes amplas (ADR 0006, D7): o critério é o mesmo do ADR 0005, seção 3.1, item 3,
//! e existe uma vez só, aqui, para a abertura (este ADR) e para a confiança futura.
//!
//! São amplas: `/`, a pasta do usuário, a raiz de qualquer volume (inclusive removíveis
//! e imagens) e as pastas contêineres de projetos, incluindo `~/Developer`. Outros
//! contêineres são definidos na implementação **sem criar restrições além das
//! aprovadas** (ADR 0005, seção 8): por isso, nesta versão, a única pasta contêiner é
//! `~/Developer`.

use std::os::fd::OwnedFd;

use super::os;

/// Por que a pasta é ampla.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BroadReason {
    SystemRoot,
    Home,
    VolumeRoot,
    Container,
}

/// Classifica a raiz pelo caminho canônico e pela pasta do usuário (ambos sem links e
/// sem barra final). `dir` é a raiz aberta (para saber o ponto de montagem do volume).
pub fn classify(canonical: &[u8], home: &[u8], dir: &OwnedFd) -> Option<BroadReason> {
    let path = trim(canonical);
    let home = trim(home);
    if path == b"/" {
        return Some(BroadReason::SystemRoot);
    }
    if path == home {
        return Some(BroadReason::Home);
    }
    if !home.is_empty() && path.len() == home.len() + b"/Developer".len() && path.starts_with(home) && &path[home.len()..] == b"/Developer" {
        return Some(BroadReason::Container);
    }
    // Raiz de volume: a pasta é o próprio ponto de montagem. (Uma comparação de
    // dispositivos com a pasta pai marcaria `/Users`, que fica noutro volume por causa
    // dos firmlinks do macOS, e criaria uma restrição não aprovada.)
    if let Ok(mnt) = os::mount_point(dir)
        && trim(&mnt) == path
    {
        return Some(BroadReason::VolumeRoot);
    }
    None
}

fn trim(p: &[u8]) -> &[u8] {
    if p.len() > 1 && p.ends_with(b"/") { &p[..p.len() - 1] } else { p }
}
