//! Medição da listagem em Rust (bloco 8, P0). Uso: bench <pasta-base> [<pasta-real>...]
//! Cache quente: a primeira execução de cada caso é descartada.
use p0_listing::*;
use std::path::Path;
use std::time::Instant;

const RUNS: usize = 9;

fn stats(mut v: Vec<f64>) -> String {
    v.sort_by(|a, b| a.partial_cmp(b).unwrap());
    format!("mediana {:8.2} ms  mín {:8.2}  máx {:8.2}", v[v.len() / 2], v[0], v[v.len() - 1])
}

fn time<T>(mut f: impl FnMut() -> T) -> (Vec<f64>, T) {
    let mut last = f(); // aquecimento
    let mut v = Vec::new();
    for _ in 0..RUNS {
        let t = Instant::now();
        last = f();
        v.push(t.elapsed().as_secs_f64() * 1e3);
    }
    (v, last)
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let base = Path::new(&args[0]);
    let flat = base.join("flat");
    println!("== pasta com 100 mil entradas ({})", flat.display());
    let (v, n) = time(|| list_readdir(&flat).unwrap().len());
    println!("readdir (nome, tipo, inode)        {}  [{n}]", stats(v));
    let (v, n) = time(|| list_fdopendir(open_dir(&flat).unwrap()).unwrap().len());
    println!("openat + fdopendir/readdir         {}  [{n}]", stats(v));
    let (v, n) = time(|| list_readdir_lstat(&flat).unwrap().len());
    println!("readdir + lstat                    {}  [{n}]", stats(v));
    for bs in [16 * 1024, 64 * 1024, 256 * 1024] {
        let (v, n) = time(|| list_bulk(&flat, bs).unwrap().len());
        println!("getattrlistbulk buf {:4} KiB      {}  [{n}]", bs / 1024, stats(v));
    }
    let (v, n) = time(|| list_bulk_attrs(&flat, 64 * 1024, false).unwrap().len());
    println!("getattrlistbulk só nome/tipo/id    {}  [{n}]", stats(v));
    let (v, n) = time(|| pack(&list_bulk(&flat, 64 * 1024).unwrap()).len());
    println!("getattrlistbulk + empacotar        {}  [{n} bytes]", stats(v));
    let (v, _) = time(|| {
        let mut l = list_bulk(&flat, 64 * 1024).unwrap();
        l.sort_by(|a, b| a.name.cmp(&b.name));
        l.len()
    });
    println!("getattrlistbulk + ordenar bytes    {}", stats(v));

    let tree = base.join("tree");
    println!("== percurso completo: 100 mil arquivos em 5 mil pastas ({})", tree.display());
    let (v, r) = time(|| walk_readdir(&tree).unwrap());
    println!("read_dir por caminho               {}  [pastas, entradas, erros = {r:?}]", stats(v));
    let (v, r) = time(|| walk_bulk(&tree).unwrap());
    println!("getattrlistbulk por descritor      {}  [pastas, entradas, erros = {r:?}]", stats(v));
    let leaf = tree.join("mod3/sub7/leaf11");
    let (v, n) = time(|| list_bulk(&leaf, 64 * 1024).unwrap().len());
    println!("uma pasta de 20 entradas (bulk)    {}  [{n}]", stats(v));

    for real in &args[1..] {
        let p = Path::new(real);
        println!("== árvore real ({})", p.display());
        let (v, r) = time(|| walk_readdir(p).unwrap());
        println!("read_dir por caminho               {}  [{r:?}]", stats(v));
        let (v, r) = time(|| walk_bulk(p).unwrap());
        println!("getattrlistbulk por descritor      {}  [{r:?}]", stats(v));
    }
}
