# Phase 0 results (feasibility spike)

Setup: Yocto 6.0 wrynose, qemux86-64 (QEMU TCG), linux-yocto 6.18.59,
Rust 1.94.1, aya 0.14.0 / aya-ebpf 0.2.1. Spike code: `ebpf-spike`
(`kas/spike.yml`), in-VM checks: `scripts/spike-vm-test.sh`.

| # | Question | Result |
|---|---|---|
| S1 | Rust BPF builds inside Yocto | **Yes.** `cargo-bpf.bbclass` + `bpf-linker-native` (LLVM 22 from oe-core), `-Z build-std=core`, offline via `rust-library-crates.inc` |
| S2 | LSM program loads on 6.18, reports, denies | **Yes.** Verifier accepts it; events with dev/ino/pid/comm; `-EPERM` in enforce mode |
| — | Struct offsets without CO-RE | **Works.** Offsets read from `/sys/kernel/btf/vmlinux` at load time, set as `.rodata` globals |
| S3 | Pinned from the initramfs, survives `switch_root` | **Yes.** Attached ~2 s before systemd starts, still enforcing after boot |
| S4 | Global tracing switches disarm it | `kprobes/enabled=0`, `tracing_on=0`, `current_tracer=nop`: **no effect**. `kernel.ftrace_enabled=0`: **disarms it silently** (see below) |
| S5 | Guard `kernel.ftrace_enabled` | **Works.** cgroup/sysctl program on the cgroup2 root refuses writes; other sysctls unaffected |
| T1 | Root deletes the pins | Programs detach (expected; self-protection must forbid it) |

## `kernel.ftrace_enabled=0` disarms BPF LSM

BPF LSM (and fentry/fexit) programs run from a BPF trampoline. With
`CONFIG_DYNAMIC_FTRACE` the kernel attaches the trampoline to
`bpf_lsm_<hook>` as an ftrace direct call (`register_ftrace_direct`).
`sysctl kernel.ftrace_enabled=0` stops all ftrace callsites, direct calls
included: the hook runs without the program, nothing is reported and
nothing is denied. Turning it back on re-arms the program. Without
`DYNAMIC_FTRACE` there is no patchable nop at function entry and BPF LSM
can't attach at all, so the config can't avoid this. Livepatch avoids it
with `FTRACE_OPS_FL_PERMANENT`, which needs a kernel module (C).

Mitigation (S5): a `cgroup/sysctl` program attached to the cgroup2 root
refuses writes to `kernel/ftrace_enabled`. cgroup/sysctl programs are
called directly from `proc_sys_call_handler`, not through ftrace, so they
keep working; root-cgroup links are inherited by every cgroup. The two
programs protect each other: the LSM must refuse removing the sysctl guard
(`bpf()` detach, unlink of its pin, unmount of bpffs), and the guard keeps
the LSM armed.

Consequences for later phases:
- Phase 3 self-protection set: add the sysctl guard, and cover its link in
  the `bpf`/`path_unlink`/`sb_umount` rules.
- Phase 4 heartbeat: report a canary self-test (the agent opens a watched
  canary file for write and expects the event). Catches disarm paths we
  don't know about, not just this one.

## aya 0.14 gaps (pinned by Rust 1.94; aya 0.15+ needs 1.98)

- No CO-RE from Rust: BTF offsets at load time instead (works, see above).
- cgroup links can't be pinned: aya keeps the link fd private and has no
  `FdLink` conversion for cgroup programs.
- `CgroupAttachMode::AllowMultiple` fails with `EINVAL` on >= 5.7: aya puts
  `BPF_F_ALLOW_MULTI` into `link_create.flags`, which the kernel rejects for
  links (cgroup links are always multi-attach).
- Workaround: `BPF_LINK_CREATE` + `BPF_OBJ_PIN` through `libc::syscall`
  (`ebpf-spike/spike/src/rawbpf.rs`, ~70 lines). Candidate for upstreaming.

## Other findings

- Only `capability,landlock,bpf` are active: lockdown, yama and integrity
  are in `CONFIG_LSM` but not built. Phase 3 enables
  `SECURITY_LOCKDOWN_LSM` (integrity mode) and `SECURITY_YAMA`, and
  `snitch-kernel-check` should verify every `CONFIG_LSM` entry is built.
- armv7: no BPF trampolines in the 6.18 arm32 JIT, so no BPF LSM
  (from source; not run). Monitor-only via kprobes, as planned.
- `clang-native` in the build comes from `qemu-system-native`'s graphics
  stack (libepoxy/virglrenderer/SDL -> mesa-native -> libclc), not from
  this layer.
- Image signatures embedded `zstd --threads=<CPU affinity count>`; building
  under `taskset` broke "metadata is not deterministic". `kas/base.yml`
  sets `ZSTD_THREADS = "4"`.
- Initramfs: cgroup2 is mounted on a temporary directory only to get an fd
  for the root cgroup, then unmounted, so systemd mounts `/sys/fs/cgroup`
  with its own options.
