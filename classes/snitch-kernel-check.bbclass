# Fail the kernel build if the final .config lacks what snitch needs.
#
# Kernel fragments are applied best effort: an option whose dependencies
# aren't met is dropped with at most a warning. This class makes that a
# build error instead of a runtime surprise.

# Set by snitch-kernel.bbclass (from SNITCH_EBPF_ARCHES).
SNITCH_KERNEL_BPF ??= "1"

SNITCH_KERNEL_REQUIRED ?= "\
    ${@'CONFIG_BPF_SYSCALL CONFIG_BPF_JIT CONFIG_BPF_EVENTS CONFIG_CGROUP_BPF CONFIG_DEBUG_INFO_BTF CONFIG_SECURITY CONFIG_SECURITY_PATH CONFIG_BPF_LSM CONFIG_KPROBES' if d.getVar('SNITCH_KERNEL_BPF') == '1' else ''} \
    ${@'CONFIG_SECURITY_LOCKDOWN_LSM CONFIG_LOCK_DOWN_KERNEL_FORCE_INTEGRITY CONFIG_SECURITY_YAMA' if d.getVar('SNITCH_KERNEL_LOCKDOWN') == '1' else ''} \
    ${@'CONFIG_BLK_DEV_DM CONFIG_DM_VERITY CONFIG_OVERLAY_FS' if d.getVar('SNITCH_VERITY') == '1' else ''} \
"
# CONFIG_LSM entries that must be there (and built)
SNITCH_LSMS ?= "bpf"

# CONFIG_LSM entry -> option that builds it. The kernel ignores unknown or
# unbuilt entries silently; snitch-kernel.bbclass drops unbuilt ones.
SNITCH_LSM_OPTIONS = "\
    integrity:CONFIG_INTEGRITY \
    ima:CONFIG_IMA \
    evm:CONFIG_EVM \
    landlock:CONFIG_SECURITY_LANDLOCK \
    lockdown:CONFIG_SECURITY_LOCKDOWN_LSM \
    yama:CONFIG_SECURITY_YAMA \
    loadpin:CONFIG_SECURITY_LOADPIN \
    safesetid:CONFIG_SECURITY_SAFESETID \
    selinux:CONFIG_SECURITY_SELINUX \
    smack:CONFIG_SECURITY_SMACK \
    tomoyo:CONFIG_SECURITY_TOMOYO \
    apparmor:CONFIG_SECURITY_APPARMOR \
    ipe:CONFIG_SECURITY_IPE \
    bpf:CONFIG_BPF_LSM \
"

python do_snitch_kernel_check() {
    import os
    import re

    config_path = os.path.join(d.getVar('B'), '.config')
    with open(config_path) as f:
        config = f.read()

    missing = [opt for opt in d.getVar('SNITCH_KERNEL_REQUIRED').split()
               if not re.search(r'^%s=y$' % re.escape(opt), config, re.M)]

    def enabled(opt):
        return re.search(r'^%s=y$' % re.escape(opt), config, re.M) is not None

    lsm = re.search(r'^CONFIG_LSM="([^"]*)"', config, re.M)
    lsms = lsm.group(1).split(',') if lsm else []
    required = d.getVar('SNITCH_LSMS').split()
    for name in required:
        if name not in lsms:
            missing.append('CONFIG_LSM (must contain "%s")' % name)
    options = dict(e.split(':') for e in d.getVar('SNITCH_LSM_OPTIONS').split())
    # The kernel's own list is only checked where snitch changed it.
    for name in (lsms if required else []):
        if name == 'capability':
            continue
        if name not in options:
            bb.warn('snitch: CONFIG_LSM entry "%s" is not an LSM this check knows' % name)
        elif not enabled(options[name]):
            missing.append('%s (CONFIG_LSM lists "%s")' % (options[name], name))

    # Lockdown refuses unsigned modules.
    if d.getVar('SNITCH_KERNEL_LOCKDOWN') == '1' and enabled('CONFIG_MODULES') \
            and not enabled('CONFIG_MODULE_SIG'):
        missing.append('CONFIG_MODULE_SIG (lockdown refuses unsigned modules)')

    if missing:
        bb.fatal("snitch: kernel config %s is missing: %s"
                 % (config_path, ", ".join(missing)))
}
addtask snitch_kernel_check after do_configure before do_compile
