SUMMARY = "Development image for snitch eBPF work (root login without password, ssh, bpftool where snitch uses BPF)"
LICENSE = "MIT"

inherit core-image snitch-baseline

IMAGE_FEATURES += "ssh-server-dropbear empty-root-password allow-empty-password allow-root-login"

IMAGE_INSTALL += "\
    packagegroup-core-boot \
    ${@'bpftool' if d.getVar('TARGET_ARCH') in d.getVar('SNITCH_EBPF_ARCHES').split() else ''} \
    snitch \
    ${CORE_IMAGE_EXTRA_INSTALL} \
"

# overlayfs-etc on a read-only root (kas/verity-data.yml): the mount point
# has to be in the image.
ROOTFS_POSTPROCESS_COMMAND += "${@bb.utils.contains('IMAGE_FEATURES', 'overlayfs-etc', 'snitch_dev_mount_point', '', d)}"
snitch_dev_mount_point() {
	install -d ${IMAGE_ROOTFS}${OVERLAYFS_ETC_MOUNT_POINT}
}
