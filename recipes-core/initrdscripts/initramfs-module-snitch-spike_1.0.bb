SUMMARY = "initramfs-framework module: pin the snitch spike BPF program before switch_root"
LICENSE = "MIT"
LIC_FILES_CHKSUM = "file://${COMMON_LICENSE_DIR}/MIT;md5=0835ade698e0bcf8506ecda2f7b4f302"

SRC_URI = "file://snitch"
S = "${UNPACKDIR}"

do_install() {
    install -d ${D}/init.d
    install -m 0755 ${S}/snitch ${D}/init.d/95-snitch
}

FILES:${PN} = "/init.d/95-snitch"
RDEPENDS:${PN} = "initramfs-framework-base initramfs-module-rootfs snitch-spike"
