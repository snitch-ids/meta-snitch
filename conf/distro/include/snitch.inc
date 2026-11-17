# snitch on any machine and kernel. In local.conf or a distro configuration:
#
#   require conf/distro/include/snitch.inc
#
# Needs systemd as init manager (INIT_MANAGER = "systemd").

# Kernel options for snitch, for every kernel recipe (snitch-kernel.bbclass).
KERNEL_CLASSES:append = " snitch-kernel"

# Load snitch's BPF programs from an initramfs bundled into the kernel image,
# before any program from the root file system runs (where snitch uses BPF).
# A BSP with an initramfs of its own: add initramfs-module-snitch to it.
INITRAMFS_IMAGE ?= "${@'snitch-initramfs' if d.getVar('TARGET_ARCH') in d.getVar('SNITCH_EBPF_ARCHES').split() else ''}"
INITRAMFS_IMAGE_BUNDLE ?= "${@'1' if d.getVar('INITRAMFS_IMAGE') else ''}"

# snitch in every core-image, with its hash database from the build.
CORE_IMAGE_EXTRA_INSTALL:append = " snitch"
IMAGE_CLASSES:append = " snitch-baseline"
