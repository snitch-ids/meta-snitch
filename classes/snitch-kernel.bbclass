# Kernel configuration for snitch, for any kernel recipe.
#
# conf/distro/include/snitch.inc applies it to every kernel through
# KERNEL_CLASSES. To use it on one kernel only, inherit it there
# (a bbappend with "inherit snitch-kernel").
#
# - Only where snitch uses BPF (SNITCH_KERNEL_BPF, from SNITCH_EBPF_ARCHES):
#   BPF, BTF and the BPF LSM. Elsewhere (armv7, for example) snitch watches
#   with inotify, and the kernel gets nothing from this class except
#   dm-verity, and lockdown if SNITCH_KERNEL_LOCKDOWN is set to "1".
# - Kernels that fetch the yocto-kernel-cache (linux-yocto) get its
#   bpf, debug-btf and module-signing features, plus snitch-lsm.cfg.
# - Other kernels get complete fragments (snitch-bpf.cfg, snitch-lsm.cfg,
#   snitch-signing.cfg). kernel-yocto merges them; for recipes without
#   kernel-yocto, this class merges them after do_configure.
# - CONFIG_LSM: the kernel's own list, minus entries that aren't built,
#   plus SNITCH_LSMS. A BSP's SELinux or AppArmor stays on.
# - With dm-verity (snitch-verity.inc, i.e. dm-verity-img in IMAGE_CLASSES):
#   device-mapper and dm-verity built in, for the verified root, and
#   overlayfs for its writable parts.
# - snitch-kernel-check fails the build if something is still missing.

# BPF, BTF and the BPF LSM, for snitch's BPF programs.
SNITCH_KERNEL_BPF ?= "${@'1' if d.getVar('TARGET_ARCH') in d.getVar('SNITCH_EBPF_ARCHES').split() else '0'}"

# Lockdown (integrity, forced at build time), yama and module signing: they
# protect snitch's BPF programs, so the default follows SNITCH_KERNEL_BPF.
# Turn off if the product needs /dev/mem, debugfs or unsigned modules;
# snitch's protection is then weaker (root can load a module that disarms
# it).
SNITCH_KERNEL_LOCKDOWN ?= "${SNITCH_KERNEL_BPF}"
SNITCH_LSMS ?= "${@' '.join((['lockdown', 'yama'] if d.getVar('SNITCH_KERNEL_LOCKDOWN') == '1' else []) + (['bpf'] if d.getVar('SNITCH_KERNEL_BPF') == '1' else []))}"

FILESEXTRAPATHS:prepend = "${SNITCH_LAYERDIR}/recipes-kernel/linux/files:"

# The root file system is dm-verity (snitch-verity.inc).
SNITCH_VERITY ?= "${@bb.utils.contains('IMAGE_CLASSES', 'dm-verity-img', '1', '0', d)}"

python __anonymous() {
    bpf = d.getVar('SNITCH_KERNEL_BPF') == '1'
    lockdown = d.getVar('SNITCH_KERNEL_LOCKDOWN') == '1'
    verity = d.getVar('SNITCH_VERITY') == '1'
    frags = []
    if 'yocto-kernel-cache' in (d.getVar('SRC_URI') or ''):
        if bpf:
            # BTF needs pahole (and debug-btf.scc).
            d.setVar('KERNEL_DEBUG', 'True')
            d.appendVar('KERNEL_FEATURES', ' features/bpf/bpf.scc')
            frags.append('snitch-lsm.cfg')
        if lockdown:
            d.appendVar('KERNEL_FEATURES', ' features/module-signing/signing.scc')
            frags.append('snitch-lockdown.cfg')
        if verity:
            d.appendVar('KERNEL_FEATURES', ' features/device-mapper/dm-verity.scc features/overlayfs/overlayfs.scc')
    else:
        if bpf:
            frags += ['snitch-bpf.cfg', 'snitch-lsm.cfg']
            d.appendVar('DEPENDS', ' pahole-native')
        if lockdown:
            frags += ['snitch-signing.cfg', 'snitch-lockdown.cfg']
            d.appendVar('DEPENDS', ' openssl-native')
        if verity:
            frags.append('snitch-verity.cfg')
        if frags and not bb.data.inherits_class('kernel-yocto', d):
            d.setVar('SNITCH_KERNEL_MERGE', '1')
    d.setVar('SNITCH_KERNEL_FRAGMENTS', ' '.join(frags))
    d.appendVar('SRC_URI', ''.join(' file://%s' % f for f in frags))
}

SNITCH_KERNEL_MERGE ?= "0"

# Recipes without kernel-yocto only fetch the fragments.
snitch_kernel_merge() {
	[ "${SNITCH_KERNEL_MERGE}" = "1" ] || return 0
	frags=""
	for f in ${SNITCH_KERNEL_FRAGMENTS}; do
		frags="$frags ${UNPACKDIR}/$f"
	done
	${S}/scripts/kconfig/merge_config.sh -m -O ${B} ${B}/.config $frags
}

python snitch_kernel_lsm() {
    import os
    import re

    # Nothing to add: the kernel's list stays as it is.
    if not d.getVar('SNITCH_LSMS').split():
        return
    path = os.path.join(d.getVar('B'), '.config')
    with open(path) as f:
        config = f.read()

    def enabled(opt):
        return re.search(r'^%s=y$' % re.escape(opt), config, re.M) is not None

    options = dict(e.split(':') for e in d.getVar('SNITCH_LSM_OPTIONS').split())
    m = re.search(r'^CONFIG_LSM="([^"]*)"$', config, re.M)
    current = [e for e in (m.group(1).split(',') if m else []) if e]
    lsms = [e for e in current if e not in options or enabled(options[e])]
    lsms += [e for e in d.getVar('SNITCH_LSMS').split() if e not in lsms]
    line = 'CONFIG_LSM="%s"' % ','.join(lsms)
    if m:
        config = config[:m.start()] + line + config[m.end():]
    else:
        config += line + '\n'
    with open(path, 'w') as f:
        f.write(config)
    bb.note("snitch: %s (was: %s)" % (line, ','.join(current)))
}

snitch_kernel_olddefconfig() {
	cd ${B}
	${KERNEL_CONFIG_COMMAND}
}

do_configure[postfuncs] += "snitch_kernel_merge snitch_kernel_lsm snitch_kernel_olddefconfig"

inherit snitch-kernel-check
