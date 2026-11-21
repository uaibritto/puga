// Gera os arquivos Swift e o cabeçalho C a partir do módulo `#[swift_bridge::bridge]`.
use std::path::PathBuf;

fn main() {
    let bridges = vec!["src/lib.rs"];
    for path in &bridges {
        println!("cargo:rerun-if-changed={path}");
    }
    let out_dir = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../swift/swift-bridge/generated");
    swift_bridge_build::parse_bridges(bridges).write_all_concatenated(out_dir, env!("CARGO_PKG_NAME"));
}
