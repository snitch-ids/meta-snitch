SUMMARY = "Intrusion detection and file integrity monitoring"
DESCRIPTION = "snitch hashes the files in the configured directories and \
reports changes to them. On 64-bit targets it watches them with BPF LSM \
programs (snitch --watch-ebpf) and names the process behind each change; \
elsewhere it uses inotify (snitch --watch-files)."
HOMEPAGE = "https://github.com/snitch-ids/snitch"
LICENSE = "MIT"
LIC_FILES_CHKSUM = "file://LICENSE;md5=94e19b0b16e9c7c7807f5c7b690a8ee9"

# For a local checkout instead, see kas/snitch-src.yml.
SRC_URI = "git://github.com/snitch-ids/snitch.git;protocol=https;branch=ebpf-lsm \
           file://snitch.service \
           file://snitch-init.service \
"
SRCREV = "bd6aa99893e92893689e7515fa886d60845d4780"
PV = "0.1.9+git"

# Regenerate after Cargo.lock changes:
#   scripts/cargo-lock-to-crates-inc \
#     --header "from snitch/Cargo.lock and snitch/snitch-ebpf/Cargo.lock" \
#     snitch/Cargo.lock snitch/snitch-ebpf/Cargo.lock > snitch-crates.inc
require ${BPN}-crates.inc

inherit cargo cargo-bpf pkgconfig systemd

# BPF LSM needs BPF trampolines, which 32-bit kernels don't have, and
# cargo-bpf.bbclass builds little-endian BPF only.
SNITCH_EBPF_ARCHES ?= "x86_64 aarch64"
PACKAGECONFIG ??= "${@'ebpf' if d.getVar('TARGET_ARCH') in d.getVar('SNITCH_EBPF_ARCHES').split() else ''}"
PACKAGECONFIG[ebpf] = "--features ebpf"

CARGO_BPF_PROGRAMS = "${@bb.utils.contains('PACKAGECONFIG', 'ebpf', 'snitch-ebpf/Cargo.toml:snitch-ebpf:SNITCH_BPF_OBJ', '', d)}"

# reqwest with native-tls (through chatterbox)
DEPENDS += "openssl"

# Hashed by snitch-init.service on first boot, then watched by
# snitch.service. With usrmerge, /bin, /sbin and /lib are inside /usr.
SNITCH_DIRECTORIES ?= "/etc /usr"
SNITCH_ROOT ?= "${localstatedir}/lib/snitch"
SNITCH_WATCH ?= "${@bb.utils.contains('PACKAGECONFIG', 'ebpf', '--watch-ebpf', '--watch-files', d)}"

do_install:append () {
	install -d ${D}${sysconfdir}/snitch
	cat > ${D}${sysconfdir}/snitch/config.yaml <<EOF
# snitch configuration (meta-snitch). Template: snitch --demo-config
#
# snitch-init.service hashes these directories on first boot (when
# snitch_root has no database yet); snitch.service reports changes.
directories:
$(for dir in ${SNITCH_DIRECTORIES}; do echo "  - $dir"; done)
# Each sender (telegram, email, slack) is optional.
sender: {}
snitch_root: ${SNITCH_ROOT}
# With an empty token, messages are only logged (journalctl -u snitch).
url: https://api.snitch.cool
token: ""
EOF

	install -d ${D}${systemd_system_unitdir}
	for unit in snitch.service snitch-init.service; do
		sed -e 's|@BINDIR@|${bindir}|g' \
		    -e 's|@SNITCH_ROOT@|${SNITCH_ROOT}|g' \
		    -e 's|@SNITCH_WATCH@|${SNITCH_WATCH}|g' \
		    ${UNPACKDIR}/$unit > ${D}${systemd_system_unitdir}/$unit
		chmod 0644 ${D}${systemd_system_unitdir}/$unit
	done
}

# snitch-init.service has no [Install] section; snitch.service requires it.
SYSTEMD_SERVICE:${PN} = "snitch.service"
FILES:${PN} += "${systemd_system_unitdir}/snitch-init.service"
CONFFILES:${PN} = "${sysconfdir}/snitch/config.yaml"
