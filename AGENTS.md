# AGENTS.md

Handover notes for agents (and humans) working on snitch's BPF LSM
component. **Read this first and keep it current**: update it in the same
commit when a phase moves, a decision changes, or you hit a new gotcha.

Plan and background: [snitch-backend#13](https://github.com/snitch-ids/snitch-backend/issues/13)
(Phase 0 summary in the comments).

## Repositories (all under `~/src/snitch/`)

| Repo | Branch | Remote | What |
|---|---|---|---|
| `snitch` | `ebpf-lsm` | github.com/snitch-ids/snitch (pushed) | snitch itself; `--watch-ebpf`, BPF programs in `snitch-ebpf/`, boot loader `snitch-ebpf-load` in `snitch-ebpf-loader/` |
| `snitch-backend` | `heartbeat` | github.com/snitch-ids/snitch-backend (pushed, no PR yet) | backend (snitch.cool); `POST /heartbeat` |
| `meta-snitch` | `main` | none | this Yocto layer |
| `ebpf-spike` | `main` | none | Phase 0 throwaway: `file_open` LSM + `ftrace_enabled` sysctl guard + raw `bpf()` cgroup link pinning |

## Status

| Phase | What | State |
|---|---|---|
| 0 | Feasibility spike | done, see `docs/phase0.md` |
| 1 | `snitch --watch-ebpf` (monitor mode, 12 LSM programs) | done, `snitch` `ebpf-lsm` |
| 2 | `snitch_git.bb`, first-boot `snitch --init`, `snitch.service` | done, VM-tested on qemux86-64 |
| 3 | Load from the bundled initramfs, pin, self-protection (9 LSM programs + sysctl guard), daemon owns the maps via systemd's fd store, lockdown (integrity) + yama + module signing, `CONFIG_LSM` check | done, VM-tested on qemux86-64 and qemuarm64 (`scripts/snitch-protect-vm-test.sh`) |
| 4 | Heartbeat (dead-man switch, signed sessions) to the backend; self-test (canary + protected pin) | done, VM-tested on qemux86-64 against a local backend (`scripts/snitch-heartbeat-vm-test.sh`) |
| 5 | Build-time hash baseline (`snitch-baseline.bbclass`) + startup check; exec lock for `snitch.service`; config digest in heartbeats; `OOMScoreAdjust=-1000`; mount rules protect only `/` of the root fs | done, VM-tested on qemux86-64 (`scripts/snitch-hardening-vm-test.sh`, protected and unprotected boot); not yet on qemuarm64 |
| 6 | dm-verity root fs, `/etc` overlay, signed boot with a fixed command line (see "Hardening options") | proposed |

Known gaps:
- **Boot window:** from `switch_root` until `snitch.service` claims the maps,
  any root process can open the pinned maps and keep the fd. The service starts
  before `sysinit.target` to keep this short. If something else got there
  first, snitch fails with "another process claimed snitch's maps first".
- **Stopping the daemon:** signals from pid 1 are allowed, so root can still
  `systemctl stop`/`kill` snitch. Kernel-sent signals (`cgroup.kill`, the OOM
  killer) don't go through `task_kill` at all. The programs stay attached and
  protected, but nobody reads the events. The heartbeat catches this: the
  backend alerts "Heartbeat missing", and "snitch restarted" for a new
  sender.
- **The heartbeat needs a backend token;** without one, a stopped snitch goes
  unnoticed. The token is in `/etc/snitch/config.yaml`, so root on the device
  can register new sessions. That's reported ("snitch restarted"), but it
  can't be prevented.
- **Backend endpoints without authentication (pre-existing):** `/tokens`
  (create, list, delete), `/hostnames` and `GET /messages/{user_id}/{host}`
  take the user id from the URL and check neither a session nor a token.
  Whether that's exploitable depends on how production exposes the
  backend. Reported to the user, not changed.
- **Backend heartbeat:** the deadline check assumes one backend instance.
  Heartbeat alerts go to Redis directly; other messages go through Kafka.
- **Code snitch.service runs is only as safe as the root fs.** The exec lock
  stops drop-ins from running other programs or preloading libraries from
  outside the hash database. But a library that snitch or systemd-executor
  loads can still be changed in place (same inode, so it's still allowed).
  That's reported ("Hash mismatch"), not prevented. dm-verity closes it.
- **Restart with another `--config`:** allowed by the exec lock (it's the
  snitch binary). The heartbeat carries the config's path and digest, and
  the backend alerts "Configuration changed". Without a backend, it goes
  unnoticed.
- **Hash database in `/var/lib/snitch` is writable by root.** Removing
  entries and restarting snitch watches less; the heartbeat's `watched`
  count shows it in the restart alert.
- **Raw block device writes** bypass all hooks. `CONFIG_BLK_DEV_WRITE_MOUNTED=n`
  would only block the mounted partition (not the whole disk) and breaks
  fsck of a read-only root, so it's not set.
- **No signed boot:** `lsm=` or `systemd.setenv=LD_PRELOAD=` on the kernel
  command line, or a replaced kernel image, defeat everything at the next
  boot. The exec-mapping rule only applies after the first claim, so a
  preload from the command line reaches the first snitch of a boot.
- **Mount rules only cover the initial mount namespace.** Other namespaces hold
  copies; unmounting there releases nothing.
- **Truncate hook untested:** `path_truncate` hasn't been tested, because busybox has no `truncate`.
- **armv7 not built:** it was only checked by recipe settings
  (`bitbake-getvar`). aarch64 is built and passes the Phase 3 VM test.
- **Startup check doesn't look for new files** (only changed and missing
  ones). New files are reported live by the BPF programs while snitch runs.
- **`cargo publish`** of snitch would fail: the path dependencies
  (`snitch-ebpf-common`, `snitch-ebpf-loader`) have no version.

## Decisions

- **All Rust, no C** in our code. C inside dependencies (ring, openssl-sys) is fine.
- **Yocto 6.0 wrynose** (Rust 1.94.1, LLVM 22, linux-yocto 6.18). Rust 1.94 pins
  **aya =0.14.0 / aya-ebpf =0.2.1**; newer versions need 1.98. Don't bump them.
- **No CO-RE in Rust.** Kernel struct offsets are `#[no_mangle] static OFF_*`
  globals that the loader sets from `/sys/kernel/btf/vmlinux`
  (`snitch-ebpf-loader/src/btf.rs`, `struct_offsets()` in
  `snitch-ebpf-loader/src/lib.rs`). A new field takes three steps:
  1. add the global in `snitch-ebpf/src/main.rs`
  2. add an entry to `struct_offsets()` with the expected size
  3. read the field with `off(&OFF_…)`
  A global without a `struct_offsets()` entry makes loading fail (`override_global` must exist).
- **Watched inodes** are keyed by (kernel `dev_t` = MAJOR<<20|MINOR, ino). Userspace
  converts glibc `st_dev` with `kernel_dev()` (in `snitch-ebpf-loader`).
- **64-bit only for eBPF.** armv7 has no BPF trampolines, so the recipe drops the
  `ebpf` PACKAGECONFIG and runs `--watch-files`.
- **Monitoring programs never deny.** They return 0 and pass through a
  non-zero verdict from an earlier program. **Protection programs** deny
  (`-EPERM`) only operations against snitch itself, and emit `EV_TAMPER`.
  A failed kernel read in a protection program allows the operation.
- **Boot loading:** `snitch-ebpf-load` (package `snitch-loader`, 1.8 MB, libc
  only, no openssl) runs from the initramfs-framework module `95-snitch`.
  That runs after the root fs is mounted and before `switch_root`. It mounts
  bpffs (mode 0700) and attaches all 22 programs. It pins them as `link_<prog>`
  and the daemon's maps as `map_<NAME>` in `/sys/fs/bpf/snitch`. If loading
  fails, boot continues, and `snitch --watch-ebpf` loads the monitoring
  programs itself, without protection (fallback mode, as in Phase 1).
- **The daemon owns the maps.** On first start it opens the pins, checks
  `CONTROL[CTL_ABI]`, sets `CTL_LOCKED` and `CTL_DAEMON_TGID`, and hands the fds
  to systemd's fd store (`FDNAME=snitch-map-<NAME>`). From then on `bpf_map`
  refuses fds for snitch's maps to everyone, so restarts get them back from the
  fd store. Bump `ABI_VERSION` (`snitch-ebpf-common`) when maps or `CONTROL`
  change: kernel image (initramfs) and rootfs must match.
- **Protection rules** (in `snitch-ebpf/src/main.rs`):
  - `bpf()`: `BPF_LINK_DETACH` and `BPF_LINK_UPDATE` are refused for everyone.
  - Pins: unlink and rename of the pins and of the pin dir are refused.
  - Unmounting: our bpffs, sysfs and the root fs can't be unmounted in the initial mount namespace.
  - After `switch_root` ("armed": pid 1 execs from the root fs):
    `mount --move`, `move_mount()` of those and `pivot_root` are refused.
  - Signals: only pid 1, the daemon itself, and signal 0 may signal the daemon.
  - ptrace: `PTRACE_MODE_ATTACH` access to the daemon and to pid 1 is refused.
    That also blocks `/proc/PID/mem` and `pidfd_getfd`, which would steal the
    fds from systemd's fd store.
  - sysctl guard: writes to `kernel.ftrace_enabled` are refused.
- **Kernel:** `CONFIG_LSM="landlock,lockdown,yama,bpf"`, lockdown forced to
  integrity, yama, module signing (`features/module-signing/signing.scc`),
  because integrity lockdown refuses unsigned modules. `snitch-kernel-check`
  fails the build if a `CONFIG_LSM` entry isn't built.
- **Heartbeat** (`src/heartbeat.rs`, backend `service/heartbeat.rs`):
  - Every `heartbeat_interval` s (default 60) with a token.
  - Each snitch process is a session with a random 32-byte key. It registers
    the key in its first heartbeat, then signs every body with HMAC-SHA256
    (`X-Snitch-Signature`) and increases `seq`.
  - The backend never replaces a registered key. It alerts on: heartbeats
    started; missing (deadline 2×interval+30 s, checked every 15 s); back;
    new session (restart, or reboot by `boot_id`); forged or replayed (at
    most once an hour); monitoring mode changed.
  - On HTTP 409 (unknown session), the client registers again right away.
  - Alerts are stored with the host's messages and pushed to the user's
    notification settings.
- **Self-test** (`src/ebpf/selftest.rs`):
  - Every 60 s, snitch writes `/run/snitch/canary` (in `WATCHED` but in no
    watched directory) and expects `OPEN_WRITE` and `CLOSE_WRITE` from its
    own pid.
  - In protected mode it also unlinks `/sys/fs/bpf/snitch/selftest` (`CONTROL`
    pinned a second time) and expects `EPERM` plus `EV_TAMPER`.
  - Whatever is missing at the next round fails the test, unless events were
    dropped. "Self-test failed" is reported once per distinct problem, and
    the result travels in every heartbeat.
- **Build-time baseline** (`classes/snitch-baseline.bbclass`): `snitch-native
  --init --root ${IMAGE_ROOTFS}` in `IMAGE_PREPROCESS_COMMAND` (after all
  rootfs postprocessing; `reproducible_final_image_task` only sets mtimes).
  The DB keys leave the prefix out. `snitch-init.service` is then skipped
  (`ConditionPathExists=!db`). The first boot rewrites `/etc/machine-id` and
  `/etc/ld.so.cache` (`ldconfig.service`): `snitch-firstboot.service` runs
  `snitch --accept` on them once (marker `${SNITCH_ROOT}/accept-at-first-boot`,
  an `EnvironmentFile`), ordered after `ldconfig.service`.
- **Startup check:** `--watch-ebpf` hashes every DB file in a blocking task at
  each start and reports changed and missing files ("while snitch wasn't
  watching"). The DB is never updated by the daemon: a difference is
  reported at every start until `snitch --accept PATH`.
- **Exec lock** (loader `--trusted-exe`, map `TRUSTED_EXES`, global `EXEC_LOCK`):
  - `bprm_check_security`: in a cgroup named `snitch.service` (or below it,
    8 levels), only trusted inodes may be executed. Trusted = `/usr/bin/snitch`
    and `/usr/lib/systemd/systemd-executor` as found at boot (systemd ≥ 255
    starts every service through the executor).
  - `protect_mmap_file`: once `CTL_LOCKED`, `PROT_EXEC` file mappings in that
    cgroup must be `WATCH_FILE` in `WATCHED` (or trusted). ld.so ignores a
    preload it can't map, so snitch starts anyway, and reports it.
  - `protect_file_open` / `protect_path_truncate`: nobody writes or truncates
    a trusted inode (the lock trusts the inode, not its content). Unlink and
    rename stay allowed: a new inode just can't run, so updating snitch
    needs a reboot.
  - The cgroup is found by name (kernfs node names walked upwards), because
    systemd creates a new cgroup with a new id at every start.
- **Config digest:** `load_config_from_file` keeps path and SHA-256
  (`Config::origin`); heartbeats send `config`, `config_path` and `watched`.
- **Backend off by default.** An empty `token` in config.yaml turns off the
  snitch.cool backend, and the layer's default config uses that.

## Hardening options (not in the layer)

These are distro and board decisions; the layer doesn't force them.
- **Signed boot with a fixed command line** (UEFI secure boot with a UKI, or
  a signed FIT image with U-Boot). Without it, root can replace the kernel
  (and with it the bundled initramfs) or its command line: `lsm=` without
  `bpf`, `systemd.setenv=LD_PRELOAD=...`. The heartbeat then reports a
  reboot, and maybe a mode change, but nothing stops it.
- **dm-verity for the root file system** (meta-security `dm-verity-img.bbclass`
  plus an initramfs module that opens the verity device before
  `95-snitch`). `/usr` can't change at all, so library and binary
  modifications, the exec lock's remaining gap, are gone. `/etc` then needs
  an overlay (`overlayfs-etc`), and the hash database a writable `/var`.
  snitch's hashing then matters for `/etc` and `/var`.
- **Static snitch binary** (musl): no ld.so, so no preload or library
  replacement at all. Needs a pure-Rust DNS resolver and static OpenSSL (or
  rustls) in snitch's dependencies.
- **Later:** the `bpf_get_fsverity_digest` kfunc to check binaries when they
  are executed.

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
- **Host cargo:**
  `CARGO_TARGET_DIR=/data/build/snitch-scratch/target-snitch cargo build --release --features ebpf -p snitch -p snitch-ebpf-loader`.
  The `ebpf` feature needs nightly with `rust-src` plus `bpf-linker`, and
  `snitch-ebpf-loader/build.rs` runs `cargo +nightly`. Yocto passes a prebuilt
  object via `SNITCH_BPF_OBJ` instead.
- **snitch-backend build:** its crates aren't in `~/.cargo` (root disk!), so use
  `CARGO_HOME=/data/build/cargo-home-backend CARGO_TARGET_DIR=/data/build/snitch-scratch/target-backend`.
  It needs `protoc` with the well-known types. Ubuntu's debs are unpacked
  without root in `/data/build/snitch-scratch/hostroot`: set `PROTOC`,
  `PROTOC_INCLUDE` and `LD_LIBRARY_PATH`. The same tree has redis-server.
  Tests: `cargo test -p snitch-backend service::heartbeat`; the other
  backend tests need a live Redis.
- **Local backend for VM tests:** `/data/build/snitch-scratch/start-backend.sh`
  runs Redis (password in `backend-test.env`) and the backend on :8081,
  without Kafka. Messages sent with `/messages` are lost, but heartbeat
  alerts land in Redis. The VM reaches it at `http://10.0.2.2:8081`. Test
  token: `POST /tokens?user_id=<uuid>`.
- **Commits:** single-line messages with no attribution trailers. Commit and push
  only when the user asks.

## VM testing (no KVM: QEMU TCG, slow but works)

The kas machine files bundle `snitch-initramfs` into the kernel, so boot
`bzImage-initramfs-*.bin`:
```sh
D=/data/build/snitch-kas/build/tmp/deploy/images/qemux86-64
zstd -d $D/snitch-image-dev-qemux86-64.rootfs.ext4.zst -o /data/build/snitch-scratch/vm/img.ext4
kas shell kas/qemux86-64.yml -c "runqemu $D/snitch-image-dev-qemux86-64.rootfs.qemuboot.conf \
  $D/bzImage-initramfs-qemux86-64.bin /data/build/snitch-scratch/vm/img.ext4 nographic slirp snapshot qemuparams='-m 1024'"
ssh -p 2222 root@127.0.0.1 sh -s < scripts/snitch-protect-vm-test.sh
```
For aarch64, use `kas/qemuarm64.yml`, `images/qemuarm64` and
`Image-initramfs-qemuarm64.bin`. Under TCG, boot plus first-boot hashing takes
a few minutes.

Test scripts:
- `scripts/snitch-hardening-vm-test.sh`: Phase 5 (baseline from the build,
  startup check, exec lock attacks via drop-ins in `/run`, `--accept`). With
  `SNITCH_URL`/`SNITCH_TOKEN` it also restarts snitch with another config
  (backend: "Configuration changed"). Boot `bzImage-initramfs-*`.
- `scripts/snitch-heartbeat-vm-test.sh`: Phase 4, needs a backend
  (`{ echo SNITCH_URL=... SNITCH_TOKEN=...; cat scripts/snitch-heartbeat-vm-test.sh; } | ssh ... sh -s`).
  Boot `bzImage-initramfs-*` for protected mode, plain `bzImage-*` for
  unprotected (no pins; it disarms with `ftrace_enabled=0` and `SIGSTOP`).
- `scripts/snitch-protect-vm-test.sh`: Phase 3. Every attack must print
  `ok (refused)`. It also checks monitoring, restart via the fd store, and
  lockdown/yama.
- `scripts/snitch-service-vm-test.sh`: Phase 2 (the service)
- `scripts/snitch-ebpf-vm-test.sh`: Phase 1 (`--watch-ebpf` with a test config)
- `scripts/spike-vm-test.sh`: Phase 0 (needs `kas/spike.yml`)

`-snapshot` keeps guest changes across a guest `reboot` (same QEMU process),
which is handy for testing a new binary: scp it in, reboot. A reboot with all
protection active works: systemd-shutdown reports "All filesystems unmounted".

## Gotchas

**Kernel and BPF**
- **`kernel.ftrace_enabled=0` silently disarms all BPF LSM programs.** Trampolines
  are ftrace direct calls. `sysctl_guard` (cgroup/sysctl on the cgroup2 root) refuses it.
- **The BPF object must stay without BTF** (`.BTF`/`.BTF.ext`). freplace
  (`BPF_PROG_TYPE_EXT`) and fentry/fexit on BPF programs need the target's BTF
  func_info. With BTF, root could replace an LSM program with one returning 0.
  If BTF is ever needed, first add a `bpf_prog` hook that refuses fds for
  snitch's programs. The VM test checks this.
- **A running binary can't be opened for writing** (`ETXTBSY`, still in
  6.18): `protect_file_open` matters while snitch is stopped or restarting.
- **`kernfs_node.parent` is `__parent` since 6.15.** `struct_offsets()`
  accepts `"new|old"` member names.
- **Several programs on one hook** need distinct program names: the loader's
  `PROTECT_PROGRAMS` is (program, hook), e.g. `protect_file_open` on
  `file_open` next to the monitoring `file_open`.
- **`BPF_LINK_DETACH` fails with `EOPNOTSUPP` on LSM (tracing) links** in
  6.18: they have no `.detach`. Refusing it still matters for the cgroup
  sysctl link, and for future kernels.
- **Never `lockdown=confidentiality`:** it blocks `bpf_probe_read_kernel`, which every program uses.
- **`.rodata` is a map too.** It's frozen, but it appears in the programs'
  `map_ids` and could be opened by id, so it's in `PROTECTED_MAPS`.
- **aya 0.14 cgroup links:** they can't be pinned, and `AllowMultiple` gives `EINVAL`
  because links reject `BPF_F_ALLOW_MULTI`. Use raw `BPF_LINK_CREATE`/`BPF_OBJ_PIN`
  with flags 0 (`snitch-ebpf-loader/src/rawbpf.rs`). `FdLink` lives in
  `aya::programs::links`.
- **LSM `int` hooks** get the previous verdict as an extra last argument
  (e.g. `file_open(file)` → `arg(1)`). Void hooks (`file_release`,
  `inode_free_security`) have none.
- **Mount hooks:** old-API `mount --move` only reaches `sb_mount` (`MS_MOVE`,
  source as a string). Only the `move_mount()` syscall reaches the `move_mount` hook.
- **Only the root mount at `/` is protected, not every mount of the root fs**
  (`is_root_mount`: initial mount namespace, mounted on a root dentry).
  util-linux `mount --bind` uses `open_tree()` + `move_mount()`. With a
  check on the superblock alone, every bind mount from the root fs was
  refused ("moving a mount"), and an old-API bind mount couldn't be
  unmounted again.
- **`bpf_map` hook** runs in `bpf_map_new_fd`, so it covers both `BPF_OBJ_GET`
  of a pin and `BPF_MAP_GET_FD_BY_ID`.
- **`integrity` is no longer an LSM name in 6.18.** Valid names: `landlock`, `lockdown`,
  `yama`, `loadpin`, `safesetid`, `selinux`, `smack`, `tomoyo`, `apparmor`, `ipe`,
  `bpf`, `capability`.
- **Inode numbers get reused right after a delete.** `inode_free_security` with
  `i_nlink == 0` drops the key from `WATCHED`. Without that, a new file gets
  reported under the deleted file's name.
- **`open(O_CREAT)` of a new file** goes through `path_mknod`, not `file_open`
  alone.

**systemd**
- **The fd store drops fds that poll `EPOLLERR`**, and every BPF map except the
  ring buffer does that. So send `FDPOLL=0` with `FDSTORE=1`. Symptom without
  it: `NFileDescriptorStore=1` instead of 4, and the restart fails with
  `BPF_OBJ_GET` EPERM.
- **sd-notify 0.5** needs the `fdstore` feature for `notify_with_fds`/`FdStore`.

**Rust and the backend**
- **tokio intervals burst after a pause** (SIGSTOP, suspend). Self-test rounds
  use `MissedTickBehavior::Delay`. Otherwise two rounds start back to back,
  and the first is judged before its events arrive.
- **snitch-backend on Rust 1.93:** redis calls whose result isn't used need a
  named type (`let _: () = …`, `.del::<_, ()>`). The never-type fallback is
  an error now.

**Yocto**
- **Crate lists:** after any `Cargo.lock` change in snitch, regenerate
  `recipes-security/snitch/snitch-crates.inc` (command in `snitch_git.bb`).
- **SRCREV:** after pushing snitch commits, update `SRCREV` in `snitch_git.bb`.
- **Don't edit an externalsrc checkout while bitbake compiles it.** Run
  bitbake once more afterwards; it notices the change and recompiles.
- **Image tasks and native tools:** `do_image[depends] += "x-native:do_populate_sysroot"`
  makes staging add `extend_recipe_sysroot`, so the tool is on PATH there.
- **Rust bumps:** when oe-core bumps Rust, regenerate `rust-library-crates.inc`;
  `cargo-bpf.bbclass` refuses to build on a mismatch.
- **rm_work** deletes work dirs and keeps only `temp/` logs. To inspect output,
  unpack the ipk from `tmp/deploy/ipk/`.
- **Shared build dir:** all machines share `/data/build/snitch-kas/build`. Switching
  machines rewrites `local.conf` and triggers a re-parse.
- **`kas/spike.yml`** sets `INITRAMFS_IMAGE = "snitch-spike-initramfs"` (hard
  assignment), which overrides the machine files' `?=`.

**Test VM and shell**
- **A QEMU left running keeps port 2222.** runqemu then forwards ssh of the
  new VM to another port without failing, and `ssh -p 2222` reaches the old
  VM. Stop every VM at the end of a script, and refuse to boot while
  `pgrep -f 'qemu-system-x86_6[4]'` finds one.
- **busybox in the image** has no `truncate` or `paste`, and wants `head -n 5`, not `head -5`.
- **busybox `umount`** prints "must be superuser to unmount" for any `EPERM`, including ours.
- **Host-built binaries in the VM** need `ln -s lib /lib64`, because the image has
  no `/lib64`. Copy them with `scp -O -P 2222`, and install to `/usr/bin`, because
  non-interactive ssh has no `/usr/local/bin` on its PATH.
- **`pgrep` / `pkill -f`:** use a bracket pattern (`'qemu-system-x86_6[4]'`)
  so the pattern doesn't match your own shell. Anywhere else in the same
  command line, the plain name still matches: a later command or a heredoc
  that mentions the binary path makes `pkill` kill your shell (exit 144).
  Keep `pkill` in its own call or script.
