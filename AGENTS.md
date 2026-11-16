# AGENTS.md

Handover notes for agents (and humans) working on snitch's BPF LSM
component. **Read this first and keep it current**: update it in the same
commit when a phase moves, a decision changes, or you hit a new gotcha.

Plan and background: [snitch-backend#13](https://github.com/snitch-ids/snitch-backend/issues/13)
(Phase 0 summary in the comments).

## Repositories (all under `~/src/snitch/`)

| Repo | Branch | Remote | What |
|---|---|---|---|
| `snitch` | `ebpf-lsm` | github.com/snitch-ids/snitch (pushed) | snitch itself; `--watch-ebpf`, BPF programs in `snitch-ebpf/` |
| `meta-snitch` | `main` | none | this Yocto layer |
| `ebpf-spike` | `main` | none | Phase 0 throwaway: `file_open` LSM + `ftrace_enabled` sysctl guard + raw `bpf()` cgroup link pinning |

## Status

| Phase | What | State |
|---|---|---|
| 0 | Feasibility spike | done, see `docs/phase0.md` |
| 1 | `snitch --watch-ebpf` (monitor mode, 12 LSM programs) | done, `snitch` `ebpf-lsm` |
| 2 | `snitch_git.bb`, first-boot `snitch --init`, `snitch.service` | done, VM-tested on qemux86-64 |
| 3 | Early load from the bundled initramfs; self-protection (deny detach/unpin/umount of our pins, sysctl guard for `kernel.ftrace_enabled`); build lockdown + yama; check every `CONFIG_LSM` entry is built; build-time hash baseline | next |
| 4 | Heartbeat + canary self-test (write a watched canary, expect the event) | |
| 5 | Hardening | |

Known gaps:
- **Truncate hook untested:** `path_truncate` hasn't been tested, because busybox has no `truncate`.
- **ARM not built:** armv7 and aarch64 were only checked by recipe settings (`bitbake-getvar`), never built.
- **Baseline from first boot:** the hashes come from the device at first boot, not from the image.

## Decisions

- **All Rust, no C** in our code. C inside dependencies (ring, openssl-sys) is fine.
- **Yocto 6.0 wrynose** (Rust 1.94.1, LLVM 22, linux-yocto 6.18). Rust 1.94 pins
  **aya =0.14.0 / aya-ebpf =0.2.1**; newer versions need 1.98. Don't bump them.
- **No CO-RE in Rust.** Kernel struct offsets are `#[no_mangle] static OFF_*`
  globals that the loader sets from `/sys/kernel/btf/vmlinux` (`src/ebpf/btf.rs`,
  `struct_offsets()` in `src/ebpf/mod.rs`). A new field takes three steps:
  1. add the global in `snitch-ebpf/src/main.rs`
  2. add an entry to `struct_offsets()` with the expected size
  3. read the field with `off(&OFF_…)`
- **Watched inodes** are keyed by (kernel `dev_t` = MAJOR<<20|MINOR, ino). Userspace
  converts glibc `st_dev` with `kernel_dev()`.
- **64-bit only for eBPF.** armv7 has no BPF trampolines, so the recipe drops the
  `ebpf` PACKAGECONFIG and runs `--watch-files`.
- **Monitor mode only.** Every LSM program returns 0 and passes through a
  non-zero verdict from an earlier program. Enforcement starts in Phase 3.
- **Backend off by default.** An empty `token` in config.yaml turns off the
  snitch.cool backend, and the layer's default config uses that.

## Host and build

- **Disk:** the root disk is ~100% full, and `/tmp` is on it. Everything heavy goes under `/data/build`:
  ```sh
  export KAS_WORK_DIR=/data/build/snitch-kas DL_DIR=/data/build/bitbake-downloads \
         SSTATE_DIR=/data/build/sstate
  kas build kas/qemux86-64.yml                       # snitch from SRCREV (GitHub)
  SNITCH_SRC=$HOME/src/snitch/snitch \
    kas build kas/qemux86-64.yml:kas/snitch-src.yml  # local checkout (externalsrc)
  ```
  Scratch output, host cargo target dirs and VM copies go in `/data/build/snitch-scratch`.
- **Memory:** the host has 19 GB RAM, so `kas/base.yml` sets `BB_NUMBER_THREADS=4` and `-j 8`.
- **Quiet builds:** when the user says the fan is too loud, start builds under
  `nice -n 19 taskset -c 0`, and run QEMU with `-smp 1`. Pin the build from the
  start, never mid-build. `ZSTD_THREADS` is fixed in `base.yml` for that reason.
- **Host cargo:** `CARGO_TARGET_DIR=/data/build/snitch-scratch/target-snitch`. The `ebpf`
  feature needs nightly with `rust-src` plus `bpf-linker`, and `build.rs` runs
  `cargo +nightly`. Yocto passes a prebuilt object via `SNITCH_BPF_OBJ` instead.
- **Commits:** single-line messages with no attribution trailers. Commit and push
  only when the user asks.

## VM testing (no KVM: QEMU TCG, slow but works)

```sh
D=/data/build/snitch-kas/build/tmp/deploy/images/qemux86-64
zstd -d $D/snitch-image-dev-qemux86-64.rootfs.ext4.zst -o /data/build/snitch-scratch/vm/img.ext4
kas shell kas/qemux86-64.yml -c "runqemu $D/snitch-image-dev-qemux86-64.rootfs.qemuboot.conf \
  $D/bzImage-qemux86-64.bin /data/build/snitch-scratch/vm/img.ext4 nographic slirp snapshot qemuparams='-m 1024'"
ssh -p 2222 root@127.0.0.1 sh -s < scripts/snitch-service-vm-test.sh
```
Test scripts:
- `scripts/snitch-service-vm-test.sh`: Phase 2 (the service)
- `scripts/snitch-ebpf-vm-test.sh`: Phase 1 (`--watch-ebpf` with a test config)
- `scripts/spike-vm-test.sh`: Phase 0 (needs `kas/spike.yml`)

## Gotchas

**Kernel and BPF**
- **`kernel.ftrace_enabled=0` silently disarms all BPF LSM programs.** Trampolines
  are ftrace direct calls. The fix is a cgroup/sysctl guard on the cgroup2 root
  (see `docs/phase0.md`), and it must ship in Phase 3.
- **aya 0.14 cgroup links:** they can't be pinned, and `AllowMultiple` gives `EINVAL`
  because links reject `BPF_F_ALLOW_MULTI`. Use raw `BPF_LINK_CREATE`/`BPF_OBJ_PIN`
  with flags 0 (`ebpf-spike/spike/src/rawbpf.rs`).
- **LSM `int` hooks** get the previous verdict as an extra last argument
  (e.g. `file_open(file)` → `arg(1)`). Void hooks (`file_release`,
  `inode_free_security`) have none.
- **Inode numbers get reused right after a delete.** `inode_free_security` with
  `i_nlink == 0` drops the key from `WATCHED`. Without that, a new file gets
  reported under the deleted file's name.
- **`open(O_CREAT)` of a new file** goes through `path_mknod`, not `file_open`
  alone.

**Yocto**
- **Crate lists:** after any `Cargo.lock` change in snitch, regenerate
  `recipes-security/snitch/snitch-crates.inc` (command in `snitch_git.bb`).
- **SRCREV:** after pushing snitch commits, update `SRCREV` in `snitch_git.bb`.
- **Rust bumps:** when oe-core bumps Rust, regenerate `rust-library-crates.inc`;
  `cargo-bpf.bbclass` refuses to build on a mismatch.
- **rm_work** deletes work dirs and keeps only `temp/` logs. To inspect output,
  unpack the ipk from `tmp/deploy/ipk/`.
- **Shared build dir:** all machines share `/data/build/snitch-kas/build`. Switching
  machines rewrites `local.conf` and triggers a re-parse.

**Test VM and shell**
- **busybox in the image** has no `truncate` or `paste`, and wants `head -n 5`, not `head -5`.
- **Host-built binaries in the VM** need `ln -s lib /lib64`, because the image has
  no `/lib64`. Copy them with `scp -O -P 2222`, and install to `/usr/bin`, because
  non-interactive ssh has no `/usr/local/bin` on its PATH.
- **`pgrep` / `pkill -f`:** use a bracket pattern (`'qemu-system-x86_6[4]'`)
  so the pattern doesn't match your own shell.
