SUMMARY = "Phase 0 spike: Rust BPF LSM program with load-time BTF offsets"
DESCRIPTION = "Throwaway. Answers whether a Rust BPF program builds inside \
Yocto and attaches to a BPF LSM hook on the target kernel."
LICENSE = "MIT"
LIC_FILES_CHKSUM = "file://${COMMON_LICENSE_DIR}/MIT;md5=0835ade698e0bcf8506ecda2f7b4f302"

inherit cargo cargo-bpf externalsrc

# Path to the ebpf-spike checkout, passed in from the environment by kas.
SNITCH_SPIKE_SRC ??= ""
EXTERNALSRC = "${SNITCH_SPIKE_SRC}"
EXTERNALSRC_BUILD = "${WORKDIR}/build"

require ${BPN}-crates.inc

CARGO_BPF_PROGRAMS = "spike-ebpf/Cargo.toml:spike-ebpf:SPIKE_BPF_OBJ"

python () {
    if not d.getVar('SNITCH_SPIKE_SRC'):
        raise bb.parse.SkipRecipe("set SNITCH_SPIKE_SRC to the ebpf-spike checkout (see kas/spike.yml)")
}

# Test file that the initramfs-loaded program protects (enforce mode).
do_install:append() {
    install -d ${D}${sysconfdir}
    echo "protected by the snitch spike BPF LSM program" > ${D}${sysconfdir}/snitch-spike-protected
}
FILES:${PN} += "${sysconfdir}/snitch-spike-protected"
