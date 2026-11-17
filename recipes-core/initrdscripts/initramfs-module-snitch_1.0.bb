SUMMARY = "initramfs-framework module: load and pin snitch's BPF programs before switch_root"
LICENSE = "MIT"
LIC_FILES_CHKSUM = "file://${COMMON_LICENSE_DIR}/MIT;md5=0835ade698e0bcf8506ecda2f7b4f302"

SRC_URI = "file://snitch"
S = "${UNPACKDIR}"

do_install() {
    install -d ${D}/init.d
    sed -e 's|@BINDIR@|${bindir}|g' -e 's|@SYSTEMD_UNITDIR@|${systemd_unitdir}|g' \
        ${S}/snitch > ${D}/init.d/95-snitch
    chmod 0755 ${D}/init.d/95-snitch
}

FILES:${PN} = "/init.d/95-snitch"
RDEPENDS:${PN} = "initramfs-framework-base initramfs-module-rootfs snitch-loader"
