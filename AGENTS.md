# AGENTS.md

Handover notes for agents (and humans) working on snitch's BPF LSM
component. **Read this first and keep it current**: update it in the same
commit when a phase moves, a decision changes, or you hit a new gotcha.

Plan and background: [snitch-backend#13](https://github.com/snitch-ids/snitch-backend/issues/13)
(Phase 0 summary in the comments).

## Repositories (all under `~/src/snitch/`)

| Repo | Branch | Remote | What |
|---|---|---|---|
| `snitch` | `ebpf-lsm` | github.com/snitch-ids/snitch (pushed, PR #34 to `main`) | snitch itself; `--watch-ebpf`, BPF programs in `snitch-ebpf/`, boot loader `snitch-ebpf-load` in `snitch-ebpf-loader/` |
| `snitch-backend` | `heartbeat`, `frontend-key` | github.com/snitch-ids/snitch-backend (pushed; PR #17 `heartbeat` to `main`, PR #18 `frontend-key` on top of it) | backend (snitch.cool); `POST /heartbeat`; the frontend server's key |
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
| 6 | snitch standalone or on top of dm-verity, on Yocto and other distributions (see "Phase 6 plan") | done: steps 4, 1, 2 and 3 (committed); then message batching and the mdBook documentation (`snitch/docs/`), see "After Phase 6" |
| 7 | Merge, deploy, release (see "Phase 7") | in progress: snitch #34 and backend #17 merged; #18 landed on `heartbeat`, so backend #19 brings it to `main`; what's left (deploy, Pages, recipe SRCREV, release) is snitch-ids/snitch#35 |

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
- **Backend user endpoints:** see backend PR #18 (the backend repository is
  private). This file and the book are public: backend security details
  stay out of them.
- **Backend heartbeat:** the deadline check assumes one backend instance.
  Messages and heartbeat alerts go to Redis directly (Kafka was dropped in
  backend #14).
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
- **armv7 (inotify only):** built and tested in QEMU (Phase 7). inotify
  mode has the startup check and compares hashes like the BPF mode, but
  doesn't know the process and has no self-protection. No hard-link, mount
  or unknown-code reports; permissions and owners only for files that
  existed at the start.
- **Trusted programs after their update:** a systemd update replaces
  `systemd-executor` (new inode, not trusted): snitch.service can't start
  again until reboot, like after a snitch update.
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
- **Kernel** (`classes/snitch-kernel.bbclass`, applied to every kernel recipe
  by `snitch.inc` through `KERNEL_CLASSES`, a deferred inherit):
  - lockdown forced to integrity, yama, module signing (integrity lockdown
    refuses unsigned modules); `SNITCH_KERNEL_LOCKDOWN = "0"` turns that off.
  - Kernels with the yocto-kernel-cache in `SRC_URI` (linux-yocto) get
    `features/bpf/bpf.scc`, `features/module-signing/signing.scc`,
    `KERNEL_DEBUG = "True"` (BTF, pahole) and `snitch-lsm.cfg` (+
    `snitch-lockdown.cfg`). Other kernels get complete fragments
    (`snitch-bpf.cfg`, `snitch-signing.cfg`) and `pahole-native`; without
    kernel-yocto, the class merges them with the kernel's `merge_config.sh`
    after `do_configure`.
  - `CONFIG_LSM`: a `do_configure` postfunc keeps the kernel's own list
    (minus entries that aren't built) and adds `SNITCH_LSMS` (`lockdown yama
    bpf`), then runs olddefconfig. A fixed list would turn off a BSP's
    SELinux or AppArmor.
  - `snitch-kernel-check` fails the build if an option or `SNITCH_LSMS`
    entry is missing; unknown `CONFIG_LSM` entries only warn.
- **One include** (`conf/distro/include/snitch.inc`): `KERNEL_CLASSES`,
  `INITRAMFS_IMAGE` (only on `SNITCH_EBPF_ARCHES`, set in layer.conf),
  `CORE_IMAGE_EXTRA_INSTALL` snitch, `IMAGE_CLASSES` snitch-baseline (a
  no-op for images without snitch, e.g. the initramfs). kas/base.yml
  requires it. Backend: `SNITCH_BACKEND_URL`/`_TOKEN` in snitch_git.bb.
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

## Phase 6 plan (agreed 2026-11-17; posted in issue 13)

Concept: if the system has dm-verity, snitch builds on it; if not, snitch
runs standalone. dm-verity is never required. On every platform: Yocto
(meta-snitch) is one integration, other Linux distributions must work the
same way. Order: step 4 first.

4. **Standalone: easy to start, on any distribution.**
   - `snitch --check`: what works and what's missing, with the fix for each
     (BTF, BPF LSM active or the `lsm=` value to add, lockdown, protection
     loaded at boot, database, config, backend), and the mode snitch will
     run in.
   - Other distributions: current systemd units in the snitch repo
     (`extra/snitch.service` is from the login-watcher days); initramfs
     hooks for dracut and initramfs-tools (load before `switch_root`, like
     `95-snitch`); getting started for Debian/Ubuntu and Fedora. Their
     initramfs is usually built on the device and unsigned: a boot without
     protection shows as reboot plus mode change; a signed UKI covers it.
   - Yocto: kernel config for any kernel recipe (today a `linux-yocto`
     bbappend), one include, backend URL and token without a bbappend.

   As built (snitch fde8f97 on `ebpf-lsm`, backend c21b9f8 on `heartbeat`;
   summary posted in issue 13):
   - `snitch --check` (`src/check.rs`): sections Kernel, Protection,
     Configuration, Hash database, Backend, snitch, Mode; levels
     ok/info/warn/FAIL, exit 1 on any FAIL. BPF LSM "built but not active"
     comes from the loader's BTF (`bpf_lsm_file_open`); the fix prints the
     active LSMs plus `bpf` as `lsm=`. Backend: `GET /heartbeat` (new in the
     backend, 204 or 401, registers nothing) and placeholder tokens.
   - `snitch --watch`: BPF if the maps are pinned or the BPF LSM is active,
     else inotify with a warning. Sends `READY=1` in both modes, so units
     are `Type=notify` everywhere. meta-snitch's unit uses it too
     (`SNITCH_WATCH ?= "--watch"`): without BPF at a boot snitch still
     watches and the backend alerts on the mode change.
   - Loader defaults, so every initramfs just runs
     `snitch-ebpf-load --root DIR`: mounts bpffs if needed; cgroup2 from
     `--cgroup`, `/sys/fs/cgroup`, or a temporary mount at
     `/run/snitch-cgroup2`; trusted exes `usr/bin/snitch`,
     `usr/local/bin/snitch`, `{usr/,}lib/systemd/systemd-executor` under the
     root (missing ones skipped, deduped by inode).
     `DEFAULT_MAX_WATCHED` = 262144 (NO_PREALLOC map).
   - Older kernels: `file_release` (writer done) exists from 6.9 on. The
     loader picks it or, before 6.9, the `file_free` program on
     `file_free_security` (same `__fput`, after `release`; its argument is
     "untrusted", fine with `bpf_probe_read_kernel`). Pin name follows the
     program (`link_file_release` / `link_file_free`).
     The `bpf` hook got a `bool kernel` argument after 6.8; the verifier
     refuses reading an argument a hook doesn't have, so there's
     `bpf_3args` too, picked by the BTF prototype's parameter count
     (`Btf::func_params`). Only hook that differs between 6.8 and 6.18
     (compared with `pfunct -F btf --prototypes` from pahole-native).
     `missing_lsm_hooks()` (BTF `bpf_lsm_<hook>`): `--watch` falls back to
     inotify and `--check` names the hooks, instead of a restart loop.
   - snitch repo `extra/`: `systemd/snitch.service` (+ `snitch-init.service`),
     `dracut/95snitch/` (pre-pivot hook), `initramfs-tools/` (hook +
     init-bottom script); README "Linux distributions (systemd)" and
     "Protection at boot".
   - The config `snitch` prints without one lists only existing,
     non-symlink directories; the Linux defaults watch `/root/.ssh`, not
     all of `/root` (shell history and caches made noise).
   - Tested: Ubuntu 24.04 cloud image in QEMU (driver in the session
     scratchpad, `ubuntu/run.sh`; disk under
     `/data/build/snitch-scratch/ubuntu/`); the class's merge path on plain
     x86_64/arm64 defconfigs, with and without lockdown, and with a vendor
     `CONFIG_LSM` incl. SELinux/AppArmor (`scratchpad/kmerge/test.py` runs
     the bbclass's own python functions on a stub `d`).
1. **Detect dm-verity per mounted file system** (done, see "Step 1 as built") (`/`, or only `/usr` as on
   Flatcar or with systemd's `usrhash=`): device-mapper UUID `CRYPT-VERITY-...`
   from libcryptsetup (verify). Files on verity devices are left out of
   hashing and watching. Heartbeat: mode and root hash(es); backend:
   "Image changed".
2. **Report what verity can't see** (done, see "Step 2 as built") (BPF): mounts over watched or verified
   paths after boot; exec and executable mappings of files outside verity
   devices and the hash DB (report only; default on with verity, opt-in
   standalone); dm-verity corruption from the kernel log.
3. **meta-snitch: verity as an option** (done, see "Step 3 as built"; the
   database part differs from this plan). meta-security (wrynose):
   `IMAGE_CLASSES += "dm-verity-img"`, `security` in `DISTRO_FEATURES`,
   `initramfs-module-dmverity` (`80-dmverity`, mounts the root before
   `95-snitch`) and `cryptsetup` in snitch-initramfs, `dm-verity.env` (root
   hash) in the initramfs, read-only root, `overlayfs-etc`, writable `/var`.
   Bundled initramfs: signing the kernel covers the root hash. The
   build-time DB is inside the verified image; on-device accepts go to a
   small writable DB in `/var` (sled needs write access: the read-only
   baseline needs a plain format). QEMU: boot `.ext4.verity` as the drive.
   Signed boot: documented per boot method, not built.

Step 1 as built (snitch `src/verity.rs`, backend `image_change`):
- Detection: `/proc/self/mountinfo` → mounts overlapping the watched
  directories whose `major:minor` has `/sys/dev/block/M:m/dm` →
  `DM_TABLE_STATUS` ioctl on `/dev/mapper/control` (libc, root only; table
  and status), the way `dmsetup table`/`status` do. Not the
  `CRYPT-VERITY-` uuid: that misses `dm-mod.create=` and Android-style
  tables, and has no root hash. All targets must be `verity`;
  `ignore_corruption` (logs bad blocks, returns them) doesn't count. Signed
  = `root_hash_sig_key_desc` in the table; corrupted = status `C`.
- Files are matched by `st_dev`, so mounts over or below a verified path
  are hashed and watched as usual. `Verity::roots()` replaces a verified
  directory by the other mounts below it (Flatcar has a writable mount
  under `/usr`); walks prune verified directories.
- Not hashed: `--init` (on the device; `--init --root` at build time hashes
  everything), the startup check, `--scan`. inotify: no watches there.
- BPF mode: verified files stay in `WATCHED` (from the DB or the walk) as
  `WATCH_FILE`, because the exec lock's mmap check looks them up there
  (snitch's libraries on a verified `/usr`); no `WATCH_DIR` on verified
  file systems.
- Heartbeat: `verity: [{mount, root_hash, signed, corrupted}]`, passed to
  `heartbeat::start` so the session's first heartbeat has it. Backend:
  "Image changed" when a new session's (mount → root hash) map differs:
  changed, new ("now dm-verity"), gone ("no longer dm-verity").
- `--check`: section "dm-verity" (ok per mount, FAIL if corrupted, warn for
  ignore_corruption, info "standalone" without).
- Test (Ubuntu VM, `ubuntu/phase4.sh`): `veritysetup format/open` of an
  ext4 image at `/srv/image`, tmpfs at `/srv/image/data`, `/srv/image` in
  the config; corruption by writing the backing file + `drop_caches`.
- Found on the way:
  - Exec-lock trust was keyed by inode number only: with snitch stopped,
    `install` (unlink + create) got the freed number back, the empty new
    file was "trusted" and couldn't be written. `inode_free_security` now
    drops `TRUSTED_EXES` entries like `WATCHED` ones (nlink 0). Updating
    snitch = install + reboot (README).
  - `--watch` falls back to inotify if loading or running the BPF programs
    fails (it restarted forever before).

Step 2 as built (ABI 2; snitch `src/ebpf/mod.rs`, `src/verity.rs`):
- Monitor programs (all modes, never refuse), now (program, hook) pairs in
  `MONITOR_PROGRAMS`: `mount_watch` (sb_mount), `move_mount_watch`,
  `umount_watch` (sb_umount), `code_exec` (bprm_check_security),
  `code_mmap` (mmap_file), `code_mprotect` (file_mprotect). 31 programs at
  boot.
- Mounts: initial mount namespace only (systemd's per-service namespaces
  bind-mount /usr etc. all the time). `WATCHED` gets `WATCH_MOUNT` (4) for
  directories on dm-verity and the directories above the configured ones
  (`/`, `/root` for `/root/.ssh`); a mount over any `WATCHED` inode is
  `EV_MOUNT`. Remounts and propagation changes are skipped; MS_MOVE and
  moves of protected mounts are left to the self-protection's tamper
  report. The daemon looks 1 s later: mountinfo says what is mounted there,
  or "isn't any more (or the mount failed)". `EV_UMOUNT` = root of the
  unmounted mount is watched; the daemon reports only if the path now
  resolves to another inode (a bind mount elsewhere is ignored) and then
  watches that inode with `WATCH_MOUNT`. Needs `INIT_MNT_NS` in fallback
  mode too: `load()` takes `/proc/1/ns/mnt`.
- Unknown code: `CTL_CODE_REPORT` (set by the daemon after filling
  `WATCHED`, 0 while filling). Known = `WATCH_FILE` or `TRUSTED_EXES`.
  `CODE_SEEN` (LRU 4096, protected map, cleared on inode free) reports each
  file once. Skipped where the exec lock refuses (in snitch.service). The
  daemon reads `/proc/<tgid>/maps` 300 ms later for the full path (memfd:
  `/memfd:name (deleted)`), else the exec filename / dentry name; at most 10
  messages per 10 minutes, the rest logged and summed up. Config
  `report_unknown_code` (unset: on when `/usr` is on dm-verity).
- dm-verity errors: a thread reads `/dev/kmsg` from its end, matches
  `device-mapper: verity: <data dev>: ...` against the verified mounts'
  data devices (table word 1), one message a minute per mount; at start,
  "since boot" from the status. Both watch modes (inotify mode now uses
  tokio channels).
- Test (Ubuntu VM, `ubuntu/phase5.sh` via `run5.sh`): all reported as
  expected; 0 unknown-code messages in the first minute on stock Ubuntu
  24.04. Ubuntu's mount(8) (util-linux 2.39) still uses mount(2);
  `move_mount` tested with raw syscalls (fsopen/fsmount/move_mount).
- Found on the way:
  - **snitch locked out for 8 days:** unattended-upgrades replaced libc6
    (rename over), the daemon was minutes behind (1453 per-file messages,
    sent one by one, slow in the TCG VM), needrestart restarted
    snitch.service, and ld.so's mapping of the new libc inode wasn't in
    `WATCHED` yet: exec lock, exit 127, every restart until reboot. Now
    `path_rename` puts the inode that replaces a `WATCH_FILE` into
    `WATCHED` itself (same trust as the daemon's resync a second later). Not
    for `TRUSTED_EXES` (`mv evil /usr/bin/snitch` would be trusted). The
    backend did alert "Heartbeat missing" 73 s after the last heartbeat.
  - **Half-loaded protection:** `pin_all` failed after attaching
    (`map_data` didn't know `LruHashMap`), leaving the exec lock attached
    with an empty `TRUSTED_EXES`: nothing could run in snitch.service until
    reboot. `pin_all` now fills the protection maps first and removes the
    pins (detaching everything) if attaching or pinning fails.

Step 3 as built (meta-snitch; snitch `Keys` in `src/ebpf/mod.rs`):
- `conf/distro/include/snitch-verity.inc` (after `snitch.inc`, plus
  `DM_VERITY_IMAGE`): `IMAGE_CLASSES += "dm-verity-img snitch-verity"`,
  `DM_VERITY_IMAGE_TYPE ?= "ext4"`, `read-only-rootfs` for that image,
  `SKIP_META_SECURITY_SANITY_CHECK = "1"`. No `security` distro feature:
  meta-security only uses it for `linux-yocto` kernel features, and
  `snitch-kernel.bbclass` covers any kernel. `kas/verity.yml` adds
  meta-security (wrynose, pinned commit) and sets it up for
  `snitch-image-dev`.
- Kernel: `SNITCH_VERITY` (from `IMAGE_CLASSES`) adds `dm-verity.scc` and
  `overlayfs.scc` (kernel cache) or `snitch-verity.cfg`; the check class
  requires `BLK_DEV_DM`, `DM_VERITY`, `OVERLAY_FS`. linux-yocto's
  qemux86-64 config has no overlayfs: `volatile-binds` silently fell back
  to copying `/var/lib` into a tmpfs, and `overlayfs-etc` can't work.
- `snitch-initramfs`: `initramfs-module-dmverity` (`80-dmverity`, before
  `90-rootfs` and `95-snitch`) and `cryptsetup` (12 MB cpio.gz). The root
  hash: `snitch-verity.bbclass` copies meta-security's env file
  (`STAGING_VERITY_DIR`) next to the image in `do_image_complete`
  (`IMAGE_POSTPROCESS_COMMAND`, so the deploy dir and sstate keep image and
  hash together); the initramfs's `do_rootfs` depends on the image's
  `do_image_complete`, takes it from `DEPLOY_DIR_IMAGE`, and is `nostamp`.
  Why: meta-security's way (`do_image` nostamp, env from
  `STAGING_VERITY_DIR`) broke twice here: with `rm_work`, the rerun
  `do_image` found the rootfs gone (a 404-byte initramfs); and bitbake
  reran the image's `do_image_ext4` (new random salt, new hash in
  `STAGING_VERITY_DIR`) without `do_image_complete`, so the deployed image
  didn't match ("metadata block ... is corrupted", panic).
- Hash database: no new format (the plan said a plain read-only baseline
  plus a writable DB). `read-only-rootfs` makes `/var/lib` an overlay over
  the image's `/var/lib` (`volatile-binds`): the database from the build
  stays in the verified image, sled writes go to the upper layer (tmpfs by
  default, every boot starts from the image). With verity the database
  only matters for files that aren't on it anyway (`/etc` on an overlay,
  bind mounts). `snitch-firstboot` runs at every boot then (its `rm` is
  undone too), which fits: the database is the build's again.
- Persistent `/etc` (`kas/verity-data.yml`, QEMU `/dev/vdb`):
  `overlayfs-etc` on `/data` (`OVERLAYFS_ETC_CREATE_MOUNT_DIRS = "0"`,
  `/data` made by `snitch-image-dev.bb`) and `VOLATILE_BINDS` with
  `/data/var/lib` for `/var/lib`, so accepts persist. After an image update
  the old database copy stays in the upper layer; fine with verity, because
  the files on the image aren't compared and the `/etc` upper files are the
  device's own.
- **overlayfs and inode keys:** BPF keys an inode by `i_sb->s_dev` (what
  mountinfo shows) and `i_ino`. With `xino=off` (OE's `overlayfs-etc`
  preinit sets it), `stat` gives files a pseudo device per layer (lower
  0:26, upper 0:25, the overlay 0:24), so the daemon's keys didn't match:
  copy-up writes weren't reported live, and inode numbers from different
  layers collided (a mount over `/etc/issue` was reported for an upper
  directory with the same number). snitch: `Keys` uses the mount's device
  when `st_dev` isn't in the mount table (also covers btrfs subvolumes),
  and warns (log, `--check`) about overlays without unique numbers.
  meta-snitch: `snitch-baseline.bbclass` sets `xino=on` in the preinit
  (lower files get `fsid << 32 | ino`, uniform device, unchanged by
  copy-up).
- Tests: `scripts/snitch-verity-vm-test.sh`, driven by
  `scratchpad/boot-test-verity.sh OUT [DATA_DISK]` (copies `.ext4.verity`
  to `.ext4` for runqemu, computes `/etc/issue`'s block for the corruption
  step, reboots once with a data disk). Read-only: root opened from the
  bundled hash (same as the build's), 31 programs, 3297 files on
  dm-verity, startup check clean, `--check` ok, unknown code and mounts
  reported, a changed block under dm-verity: EIO, "dm-verity error ...
  data block 9088", `--check` FAIL. With `/data`: changes in `/etc`
  reported live and at the next start, accepted ones stay accepted across a
  reboot, firstboot once; an extra `xino=off` overlay is warned about and
  still reported with the right path. Regression: Ubuntu 24.04 VM
  (`ubuntu/run6.sh`, `phase6.sh`: same, on ext4 with a tmpfs upper) and
  the default qemux86-64 image (Phase 3 and 5 checks, all passed).

Not in Phase 6: IPE, signed boot on real hardware.

## After Phase 6

snitch 47e68b2 (code) and 742aee3 (book) on `ebpf-lsm`, pushed; meta-snitch
`SRCREV` points to 742aee3.

**Message batching** (snitch `src/dispatcher.rs`): package upgrades sent
one message per file event (1453 for one unattended-upgrades run, five per
file with dpkg), and the monitor awaited each send.
- `SnitchDispatcher::dispatch` logs every message (`info!("{title}:
  {body}")`, module `snitch::dispatcher` now; the log lines are unchanged
  otherwise). Titles in `FILE_CHANGES` (BPF, inotify and `--scan` file
  messages) go to a batcher task over an unbounded channel, so the monitor
  never waits for the network. Everything else goes out at once.
- Batches are per process, from the body: `by NAME (pid N` → "NAME (pid
  N)"; "while snitch wasn't watching"; empty for inotify. A batch goes out
  2 s after its process's last change or 30 s after its first
  (`BATCH_QUIET`, `BATCH_MAX`). Up to 5 messages go out as they are;
  more become one "Many files changed" summary (counts per title, top 5
  directories, first 5 changes, the hint to `snitch --accept`).
- The startup check holds its batch (`hold`/`release`, `Later::CheckDone`):
  it finds changes over 40+ s with gaps, which made several summaries.
- `SnitchDispatcher::close()` at exit sends what is held and waits up to
  10 s for the backend queue (replaces a fixed 1 s sleep). The backend
  actor reuses one `reqwest::Client`. The watch modes stop on SIGTERM or
  SIGINT (`run()` in `bin.rs` races `terminated()`), close the dispatcher
  and `process::exit(0)`: the runtime's shutdown would wait for the
  startup check's blocking task. Without that, `systemctl stop` (or
  needrestart right after an upgrade) dropped the held batch, and a write
  followed by a quick stop never reached the backend. Tested: summary sent
  between SIGTERM and "Stopped"; a write 0.5 s before `systemctl stop`
  reached the backend; stop took 0.4 s.
- `config.yaml` holds the token: meta-snitch installs it 0600, and
  `--check` warns when a file with a token or sender passwords is
  readable by others (`--demo-config >` makes it 0644).
- `snitch --accept DIR` accepts every file below a directory (new ones
  too, dm-verity and the database left out) and forgets the gone ones; a
  missing path also forgets everything below it.
- Tested on the Ubuntu VM (`ubuntu/run7.sh`, `phase7.sh`): a local
  `.deb` with 300 files, upgraded with dpkg: 1500 events → one summary
  after ~2 s; a shell's write to `/etc/issue` during the upgrade went out
  on its own; 300 files removed while snitch was stopped → one summary
  from the startup check; 3 messages at the backend in all. Default
  qemux86-64 image: Phase 5 and Phase 3 checks all passed, 23 tamper
  reports.

**Documentation** (snitch `docs/`, mdBook 0.5): getting started for Yocto
and for distributions, concepts (watching, messages, protection,
dm-verity, heartbeats), reference (config.yaml, CLI and loader, meta-snitch
variables, systemd units, message titles, backend settings and API),
developer guide (architecture, building, testing, troubleshooting). Keep
it current with code changes, like this file. Build: `mdbook build docs`
(a release binary is in `/data/build/tools/mdbook-dl/` on this host).
The book, like this file, is public: backend security details stay in the
private backend repository.

## Phase 7: merge, deploy, release (started 2026-11-29)

Order: backend first (snitch with a token sends heartbeats to
`api.snitch.cool`), then snitch, then meta-snitch's home (the user sets up
the repository), then a release.

1. **Backend user endpoints** (PR #18, branch `frontend-key`, on top of
   `heartbeat`): the backend and the frontend server share a key
   (`SNITCH_FRONTEND_KEY`, `BACKEND_API_KEY`); details in the PR.
   Frontend check: copy to
   `/data/build/snitch-scratch/frontend-check`, `npm ci` with
   `npm_config_cache=/data/build/npm-cache`, `npm run check` (5 errors that
   were there before: `deleteToken`, `enhance`, the table component).
2. **Backend PR #17** (`heartbeat` to `main`, includes #14 and #16).
   Deploying it is the user's step.
3. **snitch PR #34** (`ebpf-lsm` to `main`). CI (`rust.yml`) now also builds
   and tests on Windows and macOS and has an `ebpf` job;
   `docs.yml` builds the book and deploys it to GitHub Pages from `main`
   (needs Settings > Pages > Source: GitHub Actions).
   - bpf-linker 0.13 (Nov 2026) needs a system LLVM (`llvm-config`);
     `cargo install bpf-linker` fails without one. CI and the docs pin the
     pair from this host: `nightly-2026-03-13` (LLVM 22) and bpf-linker
     0.10.2 (loads the LLVM of the rustc running it).
     `SNITCH_BPF_TOOLCHAIN` (build.rs) picks the toolchain, default
     `nightly`.
   - inotify mode reported every open and read ("accessed": notify 8
     watches `IN_OPEN`), so every program start sent a message per library.
     Access events are dropped now (`hashing::is_change`).
   - The book points at `main` now (edit links, clone command, recipe
     branch), so meta-snitch's recipe must follow (step 4).
4. **meta-snitch's home**: github.com/snitch-ids/meta-snitch (public, the
   user pushed `main` on 2026-11-29). Still to do once snitch #34 is merged:
   `branch=main` and the merge commit as `SRCREV`, and the URL in the
   book's kas example. History before 2026-11-29 has an AGENTS.md that
   described the backend endpoints (since removed; deploy backend #18).
5. **Release**: `cargo publish` fails (path dependencies without a
   version); `cargo deb` packages only the binary; release builds lack
   `ebpf`.

armv7 (`kas/qemuarm.yml`): `snitch-image-dev` required `bpftool`, which
doesn't build for 32-bit ARM; it's only added on `SNITCH_EBPF_ARCHES` now.
Built (about 1 h with sstate from the 64-bit builds) and tested in QEMU TCG
(`scripts/snitch-inotify-vm-test.sh`; boot see "VM testing"). With snitch 742aee3:
first boot, build-time database (3327 files), `config.yaml` 0600,
`--check` (exit 0, mode inotify), `--scan`, `--accept` with a directory,
heartbeats in mode `files` ("Heartbeats started", "snitch restarted"), and
the flush on SIGTERM all work. The "accessed" flood showed: 449 of 457
events in the first test were opens. The armv7 kernel still gets BPF LSM
and BTF from `snitch-kernel.bbclass` (`--check` says "BPF LSM active"),
though 32-bit ARM has no BPF trampolines to attach LSM programs.
With the fix (9bcc8ea, binary from the externalsrc ipk copied in): reads
send nothing (215 messages before), 50 new files make one summary of 101
changes (270 before), the change held at `systemctl stop` reached the
backend.

inotify mode with the startup check and hash comparison (snitch c3eebf3,
c513fc1; `src/inotify.rs`, the startup check shared in `src/baseline.rs`).
It uses the BPF mode's titles: "Hash mismatch" for written database files
(on close-write, or 5 s after a write without close), "File
created/removed/renamed/replaced" (renames paired by inotify cookie, 1 s),
"Permissions/Owner changed" (compared with what was seen at the start, so
`touch` is quiet), "File events lost" on queue overflow. Writes to files
outside the database aren't reported, like in BPF mode. `--check` in a
build without `ebpf` no longer checks BTF or the BPF LSM.
`snitch-kernel.bbclass` now adds BPF, BTF and the BPF LSM only with
`SNITCH_KERNEL_BPF` (default from `SNITCH_EBPF_ARCHES`), and lockdown
defaults to `SNITCH_KERNEL_BPF`: the armv7 kernel is linux-yocto's own
(no BPF LSM, BTF, lockdown or securityfs). `bitbake -e` showed the
x86-64 kernel variables unchanged. Rebuilt qemuarm (pinned to one core
halfway, without a determinism error) and ran the extended
`scripts/snitch-inotify-vm-test.sh` with c3eebf3: startup check 3327 files
in 9.4 s, every message as expected, a stop then start reports the changed
and the removed file "while snitch wasn't watching". `sed -i`'s temporary
file got a "Permissions changed" (0600 then 0644): fixed in c513fc1 (tested
on the host, not in the VM).

Merged on 2026-11-30: snitch #34 (d6b0d43), backend #17. Backend #18 was
merged into `heartbeat` after #17, so it isn't on backend `main`: #19 is
the same commit on `main`. The remaining steps are in snitch-ids/snitch#35.

All three repositories run gitleaks (`.github/workflows/gitleaks.yml`,
"Secrets") on PRs and `main`, over the whole history. It uses the gitleaks
binary (pinned version and SHA-256): gitleaks-action needs a license key
for organizations. Findings in old commits are listed in `.gitleaksignore`
(fingerprints). Locally: `/data/build/tools/gitleaks-8.30.1/gitleaks git
--redact .`

## Hardening options (not in the layer)

These are distro and board decisions; the layer doesn't force them.
- **Signed boot with a fixed command line** (UEFI secure boot with a UKI, or
  a signed FIT image with U-Boot). Without it, root can replace the kernel
  (and with it the bundled initramfs) or its command line: `lsm=` without
  `bpf`, `systemd.setenv=LD_PRELOAD=...`. The heartbeat then reports a
  reboot, and maybe a mode change, but nothing stops it.
- **dm-verity for the root file system:** `snitch-verity.inc` (Phase 6
  step 3). `/usr` can't change at all, so library and binary
  modifications, the exec lock's remaining gap, are gone. Only worth it
  with signed boot: the root hash is in the kernel image.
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
  runs Redis (password in `backend-test.env`) and the backend on :8081.
  Messages and heartbeat alerts land in Redis. The VM reaches it at
  `http://10.0.2.2:8081`. How to make a test token:
  `/data/build/snitch-scratch/local-backend.md` (on this host only).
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

armv7 (`kas/qemuarm.yml`) has no initramfs: boot `zImage-qemuarm.bin`. runqemu
only takes a rootfs whose file name contains `.rootfs.` or `-image-`:
```sh
D=/data/build/snitch-kas/build/tmp/deploy/images/qemuarm
zstd -d $D/snitch-image-dev-qemuarm.rootfs.ext4.zst -o /data/build/snitch-scratch/vm-arm/snitch-image-dev-qemuarm.rootfs.ext4
kas shell kas/qemuarm.yml -c "runqemu $D/snitch-image-dev-qemuarm.rootfs.qemuboot.conf $D/zImage-qemuarm.bin \
  /data/build/snitch-scratch/vm-arm/snitch-image-dev-qemuarm.rootfs.ext4 nographic slirp snapshot qemuparams='-m 512'"
```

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
- `scripts/snitch-ebpf-vm-test.sh`: Phase 1 (`--watch-ebpf` with a test config).
  Its "messages by title" counts log lines from `snitch::ebpf` and
  `snitch::dispatcher`.
- `scripts/snitch-inotify-vm-test.sh`: machines without BPF (armv7,
  `kas/qemuarm.yml`): inotify changes, reads not reported, one summary for
  many files, `--scan`/`--accept`; with `SNITCH_URL`/`SNITCH_TOKEN` also
  heartbeats (mode `files`) and the flush on stop.
- `scripts/spike-vm-test.sh`: Phase 0 (needs `kas/spike.yml`)

`-snapshot` keeps guest changes across a guest `reboot` (same QEMU process),
which is handy for testing a new binary: scp it in, reboot. A reboot with all
protection active works: systemd-shutdown reports "All filesystems unmounted".

## Gotchas

- **The verifier refuses `pointer |= pointer`.** LLVM merges two map
  lookups' null checks (`a.is_none() && b.is_none()`) into an OR of the
  pointers. Check one map at a time, with a side effect in between.
- **`pkill -f PATTERN` matches the shell running it** if the command line
  contains the pattern's text (also via `[x]` tricks, if other parts of the
  same command match). Kill by PID, or keep pkill in its own command.
- **The Ubuntu test VM runs unattended-upgrades** (and needrestart): after a
  pause it boots a newer kernel (`update-initramfs -u` only rebuilds the
  newest one's initramfs) and the hash database is outdated; run
  `snitch --init` with snitch stopped.
- **The test backend's Redis has no persistence**: after restarting it,
  create a token again (see "Local backend"), store it in `test-token`
  without printing it, and
  set it in the VM's config.

- **Ubuntu cloud images boot without an initramfs first**
  (`/etc/default/grub.d/40-force-partuuid.cfg`, `GRUB_FORCE_PARTUUID`), so an
  initramfs-tools hook never runs. Remove the file and `update-grub`.
- **Root disk full → gcc can't write `/tmp`** ("error writing to
  /tmp/cc*.s"). `kas/base.yml` adds `-pipe` to `KERNEL_CC`.
- **QEMU from `sysroots-components/x86_64/qemu-system-native`** doesn't find
  `libfdt` on its own; for VMs outside runqemu use
  `tmp/work/x86_64-linux/qemu-helper-native/1.0/recipe-sysroot-native/usr`.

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
  unpack the ipk from `tmp/deploy/ipk/`. It also breaks `nostamp` image
  tasks after `do_rootfs` (they find the rootfs gone), and removes the
  stamps of non-sstate tasks: a task that depends on one makes it run again.
- **Don't edit a recipe while bitbake builds it:** the task's basehash
  changes when the worker reparses ("metadata is not deterministic"). Build
  again afterwards.
- **Shared build dir:** all machines share `/data/build/snitch-kas/build`. Switching
  machines rewrites `local.conf` and triggers a re-parse.
- **`kas/spike.yml`** sets `INITRAMFS_IMAGE = "snitch-spike-initramfs"` (hard
  assignment), which overrides the machine files' `?=`.

**Test VM and shell**
- **A QEMU left running keeps port 2222.** runqemu then forwards ssh of the
  new VM to another port without failing, and `ssh -p 2222` reaches the old
  VM. Stop every VM at the end of a script, and refuse to boot while
  `pgrep -f 'qemu-system-x86_6[4]'` finds one.
- **busybox in the image** has no `truncate`, `paste`, `findmnt` or `dmsetup`,
  its `dd` has no `conv=`, and it wants `head -n 5`, not `head -5`. A copy
  of busybox only runs applets under the name `busybox`. Writes to a block
  device stay in its page cache until `sync` (dm-verity reads underneath).
- **busybox `umount`** prints "must be superuser to unmount" for any `EPERM`, including ours.
- **Host-built binaries in the VM** need `ln -s lib /lib64`, because the image has
  no `/lib64`. Copy them with `scp -O -P 2222`, and install to `/usr/bin`, because
  non-interactive ssh has no `/usr/local/bin` on its PATH.
- **`pgrep` / `pkill -f`:** use a bracket pattern (`'qemu-system-x86_6[4]'`)
  so the pattern doesn't match your own shell. Anywhere else in the same
  command line, the plain name still matches: a later command or a heredoc
  that mentions the binary path makes `pkill` kill your shell (exit 144).
  Keep `pkill` in its own call or script.
