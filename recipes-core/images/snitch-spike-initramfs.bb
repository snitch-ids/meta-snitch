SUMMARY = "Phase 0 spike initramfs: pin the snitch BPF program, then switch to the real rootfs"
LICENSE = "MIT"

PACKAGE_INSTALL = "\
    initramfs-framework-base \
    initramfs-module-rootfs \
    initramfs-module-snitch-spike \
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
