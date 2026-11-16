FILESEXTRAPATHS:prepend := "${THISDIR}/linux-yocto:"

SRC_URI += "file://snitch-lsm.cfg"

KERNEL_FEATURES:append = " features/bpf/bpf.scc"
# Lockdown only loads signed modules. Signs them with a key generated during
# the kernel build; products should set their own (CONFIG_MODULE_SIG_KEY).
KERNEL_FEATURES:append = " features/module-signing/signing.scc"

# Enables features/debug/debug-btf.scc and pulls in pahole-native, which the
# kernel needs to generate BTF. BPF LSM programs need vmlinux BTF to attach.
KERNEL_DEBUG = "True"

inherit snitch-kernel-check
