# Kernel configuration for snitch, for any kernel recipe.
#
# conf/distro/include/snitch.inc applies it to every kernel through
# KERNEL_CLASSES. To use it on one kernel only, inherit it there
# (a bbappend with "inherit snitch-kernel").
#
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

# Lockdown (integrity, forced at build time), yama and module signing. Turn
# off if the product needs /dev/mem, debugfs or unsigned modules; snitch's
# protection is then weaker (root can load a module that disarms it).
SNITCH_KERNEL_LOCKDOWN ?= "1"
SNITCH_LSMS ?= "${@'lockdown yama bpf' if d.getVar('SNITCH_KERNEL_LOCKDOWN') == '1' else 'bpf'}"

FILESEXTRAPATHS:prepend = "${SNITCH_LAYERDIR}/recipes-kernel/linux/files:"

# linux-yocto: BTF needs pahole (and debug-btf.scc).
KERNEL_DEBUG = "True"

# The root file system is dm-verity (snitch-verity.inc).
SNITCH_VERITY ?= "${@bb.utils.contains('IMAGE_CLASSES', 'dm-verity-img', '1', '0', d)}"

python __anonymous() {
    lockdown = d.getVar('SNITCH_KERNEL_LOCKDOWN') == '1'
    verity = d.getVar('SNITCH_VERITY') == '1'
    if 'yocto-kernel-cache' in (d.getVar('SRC_URI') or ''):
        d.appendVar('KERNEL_FEATURES', ' features/bpf/bpf.scc')
        frags = ['snitch-lsm.cfg']
        if lockdown:
            d.appendVar('KERNEL_FEATURES', ' features/module-signing/signing.scc')
            frags.append('snitch-lockdown.cfg')
        if verity:
            d.appendVar('KERNEL_FEATURES', ' features/device-mapper/dm-verity.scc features/overlayfs/overlayfs.scc')
    else:
        frags = ['snitch-bpf.cfg', 'snitch-lsm.cfg']
        if lockdown:
            frags += ['snitch-signing.cfg', 'snitch-lockdown.cfg']
        if verity:
            frags.append('snitch-verity.cfg')
        d.appendVar('DEPENDS', ' pahole-native openssl-native')
        if not bb.data.inherits_class('kernel-yocto', d):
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
