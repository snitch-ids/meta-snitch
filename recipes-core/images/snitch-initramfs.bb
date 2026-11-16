SUMMARY = "initramfs that loads snitch's BPF programs, then switches to the root file system"
DESCRIPTION = "Bundled into the kernel image (INITRAMFS_IMAGE_BUNDLE), so the \
BPF programs and their self-protection are in place before any program from \
the root file system runs."
LICENSE = "MIT"

PACKAGE_INSTALL = "\
    initramfs-framework-base \
    initramfs-module-rootfs \
    initramfs-module-snitch \
    ${VIRTUAL-RUNTIME_base-utils} \
    base-passwd \
"

# Do not pollute the initrd image with rootfs features
IMAGE_FEATURES = ""
PACKAGE_EXCLUDE = "kernel-image-*"
IMAGE_NAME_SUFFIX ?= ""
IMAGE_LINGUAS = ""
IMAGE_FSTYPES = "${INITRAMFS_FSTYPES}"

inherit core-image

IMAGE_ROOTFS_SIZE = "8192"
IMAGE_ROOTFS_EXTRA_SPACE = "0"
