# meta-snitch

Yocto layer for [snitch](https://github.com/snitch-ids/snitch): file integrity
monitoring with eBPF (BPF LSM), loaded from an initramfs bundled into the
kernel image so it runs before any code from the root filesystem.

Status: **Phase 3**: the BPF programs are loaded and pinned from the bundled
initramfs, with self-protection; `snitch.service` owns their maps. The kernel
runs with lockdown (integrity) and yama. **Phase 4**: snitch tests itself every
minute and, with a backend token, sends signed heartbeats; the backend alerts
when they stop. **Phase 5**: the hash baseline comes from the image build, and
an exec lock keeps unit drop-ins from running anything but snitch in
`snitch.service`. **Phase 6** (in progress): one include for any machine
and kernel recipe, backend settings as variables, `snitch --check` on the
device.
Current state, decisions and gotchas: [AGENTS.md](AGENTS.md).

Target release: Yocto 6.0 "wrynose" (Linux 6.18, Rust 1.94.1).

## Use it in your build

1. Add `meta-snitch` and `meta-openembedded/meta-oe` to `bblayers.conf`.
2. In `local.conf` or your distro configuration:
   ```
   INIT_MANAGER = "systemd"
   require conf/distro/include/snitch.inc
   ```
   This configures every kernel recipe (not only `linux-yocto`), bundles
   the initramfs with snitch's loader into the kernel (x86-64, aarch64),
   and adds snitch with a hash database from the build to every core-image.
3. Optionally, the backend for messages and heartbeats:
   ```
   SNITCH_BACKEND_TOKEN = "<your token>"
   SNITCH_BACKEND_URL = "https://api.snitch.cool"
   ```
4. Build your image. On the device, `snitch --check` shows what works.

If your BSP has an initramfs of its own, add `initramfs-module-snitch` to it
instead. If the product needs `/dev/mem`, debugfs or unsigned modules, set
`SNITCH_KERNEL_LOCKDOWN = "0"`. snitch's protection is weaker then: root can
load a module that disarms it.

## Build (this layer's test images)

```sh
export KAS_WORK_DIR=/data/build/snitch-kas        # layer checkouts + build dir
export DL_DIR=/data/build/bitbake-downloads       # shared download cache
export SSTATE_DIR=/data/build/sstate              # shared sstate cache
kas build kas/qemux86-64.yml
```

Machines: `kas/qemux86-64.yml`, `kas/qemuarm64.yml`, `kas/qemuarm.yml`
(armv7: no BPF trampolines in the kernel, so no BPF LSM; monitor-only).

## What the layer adds

| Path | Purpose |
|---|---|
| `conf/distro/include/snitch.inc` | Everything at once: kernel config for every kernel, the bundled initramfs, snitch and its build-time baseline in every core-image |
| `classes/snitch-kernel.bbclass` | Kernel config for any kernel recipe: BPF, BTF, BPF LSM, lockdown forced to integrity, yama, module signing; adds `lockdown,yama,bpf` to the kernel's own `CONFIG_LSM` |
| `classes/snitch-kernel-check.bbclass` | Fails the build if the final kernel `.config` lacks a required option or a `CONFIG_LSM` entry isn't built |
| `classes/snitch-baseline.bbclass` | Hashes the image's watched files at build time (`snitch-native --init --root`) |
| `recipes-devtools/bpf-linker/` | `bpf-linker-native`, linked against the same LLVM as `rust-native` |
| `classes/cargo-bpf.bbclass` | Builds Rust BPF programs (`bpfel-unknown-none`, `-Z build-std=core`) inside cargo recipes |
| `recipes-devtools/rust/rust-library-crates.inc` | Crates the Rust standard library workspace needs for `-Z build-std`; tied to the Rust version |
| `scripts/cargo-lock-to-crates-inc` | Generates `*-crates.inc` from one or more `Cargo.lock` files |
| `recipes-security/snitch/` | snitch (`--watch`: BPF LSM on x86-64 and aarch64, inotify on others), first-boot hashing, systemd units |
| `recipes-core/initrdscripts/initramfs-module-snitch_1.0.bb` | initramfs-framework module `95-snitch`: runs `snitch-ebpf-load` after the root fs is mounted, before `switch_root` |
| `recipes-core/images/snitch-initramfs.bb` | The initramfs; bundled into the kernel by `kas/qemux86-64.yml` and `kas/qemuarm64.yml` |
| `recipes-core/images/snitch-image-dev.bb` | Dev image: ssh (dropbear), passwordless root, bpftool, snitch |

## snitch

`snitch_git.bb` builds snitch with the `ebpf` feature on x86-64 and aarch64
(BPF programs via `cargo-bpf.bbclass`) and installs:

- `/etc/snitch/config.yaml`: watches `SNITCH_DIRECTORIES` (default `/etc /usr`),
  database in `SNITCH_ROOT` (default `/var/lib/snitch`), no senders, empty
  backend token (messages are only logged, no heartbeats),
  `heartbeat_interval: 60`. Backend: `SNITCH_BACKEND_URL`,
  `SNITCH_BACKEND_TOKEN`, `SNITCH_HEARTBEAT_INTERVAL`. For anything else,
  replace it with a bbappend or provision it on the device.
- `snitch-init.service`: `snitch --init` on first boot (skipped once the
  database exists, e.g. with `snitch-baseline.bbclass`).
- `snitch-firstboot.service`: with a baseline from the build, accepts the
  files the first boot rewrites (`SNITCH_BASELINE_ACCEPT`, default
  `/etc/machine-id /etc/ld.so.cache`), once.
- `snitch.service`: `snitch --watch`: with BPF LSM programs where snitch is
  built with the `ebpf` PACKAGECONFIG and the kernel has the BPF LSM active,
  with inotify otherwise (e.g. on armv7). It starts early (before `sysinit.target`)
  and keeps the BPF map fds in systemd's fd store across restarts. At every
  start it compares the files with the baseline and reports what changed
  while it wasn't watching, until you `snitch --accept` the change.
- package `snitch-loader`: `/usr/sbin/snitch-ebpf-load`, for the initramfs.
- `snitch-native`, for `snitch-baseline.bbclass`.

## Boot and self-protection

With `INITRAMFS_IMAGE = "snitch-initramfs"` and `INITRAMFS_IMAGE_BUNDLE = "1"`
(the default in the kas machine files), the kernel image carries an initramfs
that mounts the root fs, then runs `snitch-ebpf-load`. That attaches the
monitoring programs plus self-protection, pins them in `/sys/fs/bpf/snitch`,
and only then switches to the root fs. `snitch.service` claims the pinned
maps. After that, even root can't:

- open snitch's maps, or detach or replace its BPF programs
- remove or rename the pins, or unmount bpffs, `/sys` or `/`, or move them
- write `kernel.ftrace_enabled` (which would disarm all BPF LSM programs)
- kill or ptrace snitch, or ptrace init (which holds the stored map fds)
- run anything but `/usr/bin/snitch` (and systemd's executor) in
  `snitch.service`, which systemd hands the map fds: a drop-in that changes
  `ExecStart=` or adds `ExecStartPre=` makes the unit fail
- load code from outside the hash database into `snitch.service`
  (`LD_PRELOAD` from `/tmp`), or write to `/usr/bin/snitch`

Each refused attempt is reported as "Tamper attempt blocked". Lockdown
(integrity) closes the other doors: unsigned modules, `/dev/mem`, kexec of
unsigned kernels.

If loading fails at boot, the system still boots, and `snitch --watch`
loads the monitoring programs itself, without protection (or, without an
active BPF LSM, watches with inotify). The heartbeat carries the mode, and
the backend alerts when it changes.

Images that inherit `snitch-baseline` (like `snitch-image-dev`) get the
hash database from the build. Without it, the first boot hashes the files as
found on the device, so the baseline is only as trustworthy as the device at
that moment.

What the layer can't do on its own (see AGENTS.md, "Hardening options"):
an attacker with root can still change files on disk (they're reported, not
prevented), write the block device directly, or, without signed boot, replace
the kernel or its command line. dm-verity for the root file system and a
signed kernel with a fixed command line close those.

The recipe fetches the `ebpf-lsm` branch. To build a local checkout instead:

```sh
SNITCH_SRC=$HOME/src/snitch/snitch \
  kas build kas/qemux86-64.yml:kas/snitch-src.yml
```

In-VM checks: `scripts/snitch-hardening-vm-test.sh` (build-time baseline and
exec lock), `scripts/snitch-heartbeat-vm-test.sh` (heartbeat and
self-test; needs a backend), `scripts/snitch-protect-vm-test.sh` (boot
loading and self-protection), `scripts/snitch-service-vm-test.sh` (the service) and
`scripts/snitch-ebpf-vm-test.sh` (`--watch-ebpf` with a test config).

## Rust updates

When oe-core bumps Rust, regenerate the standard library crate list:

```sh
curl -sSfLo /tmp/library-Cargo.lock \
  https://raw.githubusercontent.com/rust-lang/rust/<version>/library/Cargo.lock
scripts/cargo-lock-to-crates-inc --var RUST_LIBRARY_CRATES_VERSION=<version> \
  /tmp/library-Cargo.lock > recipes-devtools/rust/rust-library-crates.inc
```

`cargo-bpf.bbclass` refuses to build if the include doesn't match `RUSTVERSION`.

## Phase 0

Results: [docs/phase0.md](docs/phase0.md). Main finding: `kernel.ftrace_enabled=0`
silently disarms BPF LSM programs; a cgroup/sysctl guard closes that.

Spike overlay `kas/spike.yml` builds `~/src/snitch/ebpf-spike` (a Rust BPF LSM
program on `file_open`, a cgroup/sysctl guard for `kernel.ftrace_enabled`, and
the loader) and bundles an initramfs that pins both before `switch_root`:

```sh
SNITCH_SPIKE_SRC=$HOME/src/snitch/ebpf-spike \
  kas build kas/qemux86-64.yml:kas/spike.yml
```

In-VM checks: `scripts/spike-vm-test.sh`.
