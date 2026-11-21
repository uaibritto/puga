#!/bin/sh
# PoC-2 — compila as três fronteiras e roda os benchmarks.
# Uso: ./build-and-run.sh   (a partir de poc/ffi)
set -eu

cd "$(dirname "$0")"
mkdir -p build

# Mesmas opções para as três: Swift 6 com concorrência estrita, alvo macOS 15
# (versão mínima decidida pelo fundador, D15).
SWIFT_FLAGS="-O -wmo -swift-version 6 -target arm64-apple-macosx15.0"

echo "==> Rust (release)" >&2
(cd rust && cargo build --release --quiet -p poc_ffi_c -p poc_ffi_uniffi -p poc_ffi_swift_bridge -p uniffi-bindgen)

echo "==> UniFFI: gerando bindings Swift" >&2
(cd rust && cargo run --release --quiet -p uniffi-bindgen -- generate \
    --library target/release/libpoc_ffi_uniffi.a --language swift --out-dir ../swift/uniffi/generated >&2)

echo "==> Swift: C ABI" >&2
swiftc $SWIFT_FLAGS -I swift/c \
    swift/Harness.swift swift/c/CBinding.swift swift/c/main.swift \
    -L rust/target/release -lpoc_ffi_c -o build/bench-c

echo "==> Swift: UniFFI" >&2
swiftc $SWIFT_FLAGS \
    -Xcc -fmodule-map-file=swift/uniffi/generated/poc_ffi_uniffiFFI.modulemap -I swift/uniffi/generated \
    swift/Harness.swift swift/uniffi/generated/poc_ffi_uniffi.swift swift/uniffi/UniFFIBinding.swift swift/uniffi/main.swift \
    -L rust/target/release -lpoc_ffi_uniffi -o build/bench-uniffi

echo "==> Swift: swift-bridge" >&2
swiftc $SWIFT_FLAGS -import-objc-header swift/swift-bridge/bridging-header.h \
    swift/Harness.swift swift/swift-bridge/generated/SwiftBridgeCore.swift \
    swift/swift-bridge/generated/poc_ffi_swift_bridge/poc_ffi_swift_bridge.swift \
    swift/swift-bridge/SwiftBridgeBinding.swift swift/swift-bridge/main.swift \
    -L rust/target/release -lpoc_ffi_swift_bridge -o build/bench-swift-bridge

echo "==> Benchmarks" >&2
echo "| Fronteira | Cenário | p50 | p99 | máx | amostras |"
echo "| --- | --- | --- | --- | --- | --- |"
(cd rust && cargo run --release --quiet -p poc_ffi_core --example core_reference)
./build/bench-c | tail -n +3
./build/bench-uniffi | tail -n +3
./build/bench-swift-bridge | tail -n +3
