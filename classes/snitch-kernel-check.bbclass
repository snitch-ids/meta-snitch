# Fail the kernel build if the final .config lacks what snitch needs.
#
# Kernel fragments are applied best effort: an option whose dependencies
# aren't met is dropped with at most a warning. This class makes that a
# build error instead of a runtime surprise.

SNITCH_KERNEL_REQUIRED ?= "\
    CONFIG_BPF_SYSCALL \
    CONFIG_BPF_JIT \
    CONFIG_BPF_EVENTS \
    CONFIG_DEBUG_INFO_BTF \
    CONFIG_SECURITY \
    CONFIG_SECURITY_PATH \
    CONFIG_BPF_LSM \
    CONFIG_KPROBES \
"

python do_snitch_kernel_check() {
    import os
    import re

    config_path = os.path.join(d.getVar('B'), '.config')
    with open(config_path) as f:
        config = f.read()

    missing = [opt for opt in d.getVar('SNITCH_KERNEL_REQUIRED').split()
               if not re.search(r'^%s=y$' % re.escape(opt), config, re.M)]

    lsm = re.search(r'^CONFIG_LSM="([^"]*)"', config, re.M)
    if not lsm or 'bpf' not in lsm.group(1).split(','):
        missing.append('CONFIG_LSM (must contain "bpf")')

    if missing:
        bb.fatal("snitch: kernel config %s is missing: %s"
                 % (config_path, ", ".join(missing)))
}
addtask snitch_kernel_check after do_configure before do_compile
