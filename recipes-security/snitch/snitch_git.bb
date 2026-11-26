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
           file://snitch-firstboot.service \
"
SRCREV = "742aee3ef32023be5f93455631778234acf54a7e"
PV = "0.1.9+git"

# Regenerate after Cargo.lock changes:
#   scripts/cargo-lock-to-crates-inc \
#     --header "from snitch/Cargo.lock and snitch/snitch-ebpf/Cargo.lock" \
#     snitch/Cargo.lock snitch/snitch-ebpf/Cargo.lock > snitch-crates.inc
require ${BPN}-crates.inc

inherit cargo cargo-bpf pkgconfig systemd

# BPF LSM needs BPF trampolines, which 32-bit kernels don't have, and
# cargo-bpf.bbclass builds little-endian BPF only.
PACKAGECONFIG ??= "${@'ebpf' if d.getVar('TARGET_ARCH') in d.getVar('SNITCH_EBPF_ARCHES').split() else ''}"
# Also builds snitch-ebpf-load (package snitch-loader), which pins the BPF
# programs from the initramfs (snitch-initramfs).
PACKAGECONFIG[ebpf] = "-p snitch -p snitch-ebpf-loader --features snitch/ebpf"

# snitch-native hashes image root file systems (snitch-baseline.bbclass).
BBCLASSEXTEND = "native"
PACKAGECONFIG:class-native = ""

CARGO_BPF_PROGRAMS = "${@bb.utils.contains('PACKAGECONFIG', 'ebpf', 'snitch-ebpf/Cargo.toml:snitch-ebpf:SNITCH_BPF_OBJ', '', d)}"

# reqwest with native-tls (through chatterbox)
DEPENDS += "openssl"

# Hashed by snitch-init.service on first boot (or at build time, see
# snitch-baseline.bbclass), then watched by snitch.service. With usrmerge,
# /bin, /sbin and /lib are inside /usr.
SNITCH_DIRECTORIES ?= "/etc /usr"
SNITCH_ROOT ?= "${localstatedir}/lib/snitch"
# Backend for messages and heartbeats. Without a token, snitch only logs.
# The token ends up in the image, and in bitbake's signature data (sstate):
# don't share that sstate publicly.
SNITCH_BACKEND_URL ?= "https://api.snitch.cool"
SNITCH_BACKEND_TOKEN ?= ""
SNITCH_HEARTBEAT_INTERVAL ?= "60"
# --watch: BPF LSM programs where the kernel has them active (and snitch is
# built with ebpf), inotify otherwise. If BPF isn't available at a boot,
# snitch still watches, and the backend reports the mode change.
SNITCH_WATCH ?= "--watch"

do_install:append () {
	install -d ${D}${sysconfdir}/snitch
	cat > ${D}${sysconfdir}/snitch/config.yaml <<EOF
# snitch configuration (meta-snitch). Template: snitch --demo-config
#
# snitch-init.service hashes these directories on first boot (when
# snitch_root has no database yet, i.e. the image wasn't built with
# snitch-baseline.bbclass); snitch.service reports changes.
directories:
$(for dir in ${SNITCH_DIRECTORIES}; do echo "  - $dir"; done)
# Each sender (telegram, email, slack) is optional.
sender: {}
snitch_root: ${SNITCH_ROOT}
# With an empty token, messages are only logged (journalctl -u snitch).
# Build variables: SNITCH_BACKEND_URL, SNITCH_BACKEND_TOKEN.
url: ${SNITCH_BACKEND_URL}
token: "${SNITCH_BACKEND_TOKEN}"
# With a token: seconds between heartbeats. The backend alerts when they
# stop (dead-man switch), and on restarts and reboots. 0 turns them off.
heartbeat_interval: ${SNITCH_HEARTBEAT_INTERVAL}
EOF
	# The token lets anyone send messages and heartbeats in the host's name.
	chmod 0600 ${D}${sysconfdir}/snitch/config.yaml

	install -d ${D}${systemd_system_unitdir}
	for unit in snitch.service snitch-init.service snitch-firstboot.service; do
		sed -e 's|@BINDIR@|${bindir}|g' \
		    -e 's|@SNITCH_ROOT@|${SNITCH_ROOT}|g' \
		    -e 's|@SNITCH_WATCH@|${SNITCH_WATCH}|g' \
		    ${UNPACKDIR}/$unit > ${D}${systemd_system_unitdir}/$unit
		chmod 0644 ${D}${systemd_system_unitdir}/$unit
	done

	if [ -e ${D}${bindir}/snitch-ebpf-load ]; then
		install -d ${D}${sbindir}
		mv ${D}${bindir}/snitch-ebpf-load ${D}${sbindir}/
	fi
}

PACKAGES =+ "${PN}-loader"
SUMMARY:${PN}-loader = "Loads and pins snitch's BPF programs at boot (for the initramfs)"
FILES:${PN}-loader = "${sbindir}/snitch-ebpf-load"

# snitch-init.service and snitch-firstboot.service have no [Install]
# section; snitch.service pulls them in.
SYSTEMD_SERVICE:${PN} = "snitch.service"
FILES:${PN} += "${systemd_system_unitdir}/snitch-init.service \
                ${systemd_system_unitdir}/snitch-firstboot.service"
CONFFILES:${PN} = "${sysconfdir}/snitch/config.yaml"
