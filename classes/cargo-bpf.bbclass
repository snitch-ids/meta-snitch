# Build Rust BPF programs (aya-ebpf) inside a cargo recipe.
#
# The BPF crates are compiled with rust-native for the built-in
# bpfel-unknown-none target. That target has no prebuilt core library, so
# core is compiled from rust-native's library sources with -Z build-std.
# RUSTC_BOOTSTRAP=1 enables -Z on the stable toolchain; the crates the
# standard library workspace depends on come from rust-library-crates.inc.
#
# Usage in a recipe:
#   inherit cargo cargo-bpf
#   CARGO_BPF_PROGRAMS = "spike-ebpf/Cargo.toml:spike-ebpf:SPIKE_BPF_OBJ"
# Each entry is manifest (relative to S) : binary name : environment
# variable that receives the object's path for the userspace build.
# Big-endian targets would need bpfeb-unknown-none; none are supported yet.
# An empty CARGO_BPF_PROGRAMS (e.g. set from PACKAGECONFIG) builds nothing.

DEPENDS += "${@'bpf-linker-native' if d.getVar('CARGO_BPF_PROGRAMS') else ''}"

require recipes-devtools/rust/rust-library-crates.inc

CARGO_BPF_PROGRAMS ??= ""
CARGO_BPF_TARGET ??= "bpfel-unknown-none"
CARGO_BPF_TARGET_DIR ??= "${B}/bpf-target"

python () {
    rust = (d.getVar('RUSTVERSION') or '').rstrip('%')
    lib = d.getVar('RUST_LIBRARY_CRATES_VERSION')
    if rust and lib and rust != lib:
        bb.fatal("cargo-bpf: rust-library-crates.inc is for Rust %s but RUSTVERSION is %s. "
                 "Regenerate it with scripts/cargo-lock-to-crates-inc from "
                 "library/Cargo.lock of the new Rust source." % (lib, rust))
}

cargo_bpf_build () {
	for entry in ${CARGO_BPF_PROGRAMS}; do
		manifest=$(echo $entry | cut -d: -f1)
		bin=$(echo $entry | cut -d: -f2)
		var=$(echo $entry | cut -d: -f3)
		bbnote "Building BPF program $bin from $manifest"
		(
			# RUSTFLAGS from the rust classes point at the target's std;
			# they must not leak into the BPF build.
			unset RUSTFLAGS CARGO_BUILD_TARGET CARGO_ENCODED_RUSTFLAGS
			export RUSTC_BOOTSTRAP=1
			"${CARGO}" build -v --frozen --release \
				--manifest-path "${S}/$manifest" \
				--target ${CARGO_BPF_TARGET} \
				-Z build-std=core \
				--target-dir "${CARGO_BPF_TARGET_DIR}"
		)
		obj="${CARGO_BPF_TARGET_DIR}/${CARGO_BPF_TARGET}/release/$bin"
		[ -f "$obj" ] || bbfatal "BPF object $obj was not produced"
		export $var="$obj"
	done
}

do_compile:prepend () {
	cargo_bpf_build
}
