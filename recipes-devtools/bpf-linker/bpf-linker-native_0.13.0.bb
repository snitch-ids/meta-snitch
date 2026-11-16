SUMMARY = "Static linker for BPF programs written in Rust"
HOMEPAGE = "https://github.com/aya-rs/bpf-linker"
LICENSE = "MIT | Apache-2.0"
LIC_FILES_CHKSUM = "\
    file://LICENSE-MIT;md5=313355b81b97f50c667a04044fb3dc55 \
    file://LICENSE-APACHE;md5=860f47efb2323e43ede6058c59fa1c3c \
"

inherit cargo cargo-update-recipe-crates native

SRC_URI = "crate://crates.io/bpf-linker/${PV};name=bpf-linker"
SRC_URI[bpf-linker.sha256sum] = "998bea250d009a4719ed16ab6d772d519b77b031a0261e69223a35013972594b"
S = "${CARGO_VENDORING_DIRECTORY}/${BP}"

require ${BPN}-native-crates.inc

# Link against the same LLVM that rust-native uses, so the bitcode rustc
# emits for bpfel-unknown-none is read by the same LLVM version.
DEPENDS += "llvm-native"
CARGO_BUILD_FLAGS += "--no-default-features --features llvm-22"
export LLVM_PREFIX = "${STAGING_DIR_NATIVE}${prefix_native}"
