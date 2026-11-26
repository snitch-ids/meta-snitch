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

# With dm-verity (conf/distro/include/snitch-verity.inc): 80-dmverity from
# meta-security opens the root file system with the root hash from the
# build (dm-verity.env) and mounts it read-only, before 95-snitch.
SNITCH_VERITY ?= "${@bb.utils.contains('IMAGE_CLASSES', 'dm-verity-img', '1', '0', d)}"
PACKAGE_INSTALL += "${@'initramfs-module-dmverity cryptsetup' if d.getVar('SNITCH_VERITY') == '1' else ''}"

python __anonymous() {
    if d.getVar('SNITCH_VERITY') != '1':
        return
    image = d.getVar('DM_VERITY_IMAGE')
    fstype = d.getVar('DM_VERITY_IMAGE_TYPE')
    if not image or not fstype:
        bb.fatal('snitch-verity: set DM_VERITY_IMAGE and DM_VERITY_IMAGE_TYPE')
    d.appendVarFlag('do_rootfs', 'depends', ' %s:do_image_complete' % image)
    # A rebuilt image has another root hash (random salt), even when its
    # task hash is the same (e.g. after cleansstate). Making this small
    # rootfs in every build keeps the two together.
    d.setVarFlag('do_rootfs', 'nostamp', '1')
    d.appendVar('ROOTFS_POSTPROCESS_COMMAND', ' snitch_verity_env')
}

# Deployed next to the image by snitch-verity.bbclass.
snitch_verity_env() {
	install -D -m 0644 ${DEPLOY_DIR_IMAGE}/${SNITCH_VERITY_ENV} \
		${IMAGE_ROOTFS}${datadir}/misc/dm-verity.env
}
