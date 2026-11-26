//! Reserva e degradação controlada, num processo próprio (o limite vale para o processo
//! inteiro; por isso sem o executor de testes paralelo).
//!
//! Para cada limite flexível: calcula o orçamento, tenta registrar 1.100 observadores
//! de pastas amplas e, com eles registrados, executa as operações essenciais do pior
//! caso S3 (50 documentos com 2 descritores cada, um salvamento com 4 transitórios,
//! 8 listagens com 2 cada). Nenhuma operação essencial pode falhar por `EMFILE`.

#[path = "common/mod.rs"]
mod common;
use p1_root_a2::budget::{self, Observers, PLANNING_RESERVE, Registration};
use p1_root_a2::sys;
use std::os::fd::OwnedFd;
use std::path::Path;

const DOCS: usize = 50;
const SAVE_TRANSIENT: usize = 4;
const LISTINGS: usize = 8;

fn essential_ops(work: &Path) -> Result<(), String> {
    let mut held: Vec<OwnedFd> = Vec::new();
    for i in 0..DOCS {
        let f = work.join(format!("doc{i}.txt"));
        held.push(sys::open_path(&common::bytes(&f), sys::O_EVTONLY | sys::O_CLOEXEC).map_err(|e| format!("documento {i}: {e}"))?);
        held.push(sys::open_path(&common::bytes(work), sys::O_EVTONLY | sys::O_CLOEXEC).map_err(|e| format!("pasta do documento {i}: {e}"))?);
    }
    let mut transient = Vec::new();
    for k in 0..SAVE_TRANSIENT {
        transient.push(std::fs::File::create(work.join(format!("salvar{k}.tmp"))).map_err(|e| format!("salvamento {k}: {e}"))?);
    }
    drop(transient);
    for k in 0..LISTINGS {
        held.push(sys::open_path(&common::bytes(work), sys::O_RDONLY | sys::O_DIRECTORY | sys::O_CLOEXEC).map_err(|e| format!("listagem {k}: {e}"))?);
        held.push(sys::open_path(&common::bytes(work), sys::O_RDONLY | sys::O_DIRECTORY | sys::O_CLOEXEC).map_err(|e| format!("listagem {k} (pai): {e}"))?);
    }
    Ok(())
}

fn main() {
    let repo = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../..").canonicalize().unwrap();
    let work = repo.join("target/p1/a2/budget");
    let _ = std::fs::remove_dir_all(&work);
    std::fs::create_dir_all(&work).unwrap();
    for i in 0..DOCS { std::fs::write(work.join(format!("doc{i}.txt")), b"x").unwrap(); }
    let wb = common::bytes(&work);
    let kern = sys::max_files_per_proc().unwrap();
    let (orig_soft, _) = sys::nofile_limits();
    let start_fds = common::open_fds();
    let mut failures = 0;
    println!("kern.maxfilesperproc={kern} limite flexível inicial={orig_soft} reserva={PLANNING_RESERVE}");

    for soft in [256u64, 300, 1024, 1289, 2048, 4096, 20000] {
        sys::set_soft_nofile(soft).unwrap();
        let eff = budget::effective_limit();
        let b = budget::kqueue_budget(eff, PLANNING_RESERVE);
        let mut obs = Observers::new(b);
        let (mut observed, mut not_observed, mut failed) = (0, 0, 0);
        for _ in 0..1100 {
            match obs.register(&wb) {
                Registration::Observed => observed += 1,
                Registration::NotObserved => not_observed += 1,
                Registration::Failed(_) => failed += 1,
            }
        }
        let ops = essential_ops(&work);
        let ok = ops.is_ok() && failed == 0 && observed as u64 == b;
        if !ok { failures += 1; }
        println!("RESULTADO | pedido={soft} efetivo={eff} | orçamento={b} | observadas={observed} não observadas={not_observed} falhas={failed} | operações essenciais: {} | {}",
            ops.clone().err().unwrap_or_else(|| "todas ok".into()), if ok { "ok" } else { "FALHOU" });
        obs.release_all();
    }

    // Controle: sem orçamento (observadores até o sistema recusar), no limite do Finder.
    sys::set_soft_nofile(256).unwrap();
    let mut greedy = Observers::new(u64::MAX);
    let mut n = 0;
    while let Registration::Observed = greedy.register(&wb) { n += 1; }
    let ops = essential_ops(&work);
    println!("RESULTADO | controle sem orçamento, limite 256 | observadores até EMFILE={n} | operações essenciais: {}",
        ops.clone().err().unwrap_or_else(|| "todas ok".into()));
    if ops.is_ok() { failures += 1; println!("controle deveria falhar"); }
    greedy.release_all();

    sys::set_soft_nofile(orig_soft).unwrap();
    let end_fds = common::open_fds();
    println!("RESULTADO | liberação | descritores no início={start_fds} no fim={end_fds}");
    if end_fds != start_fds { failures += 1; }
    let _ = std::fs::remove_dir_all(&work);
    if failures > 0 { eprintln!("{failures} falha(s)"); std::process::exit(1); }
    println!("budget: ok");
}
