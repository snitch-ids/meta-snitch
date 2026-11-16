# meta-snitch

Yocto layer for [snitch](https://github.com/snitch-ids/snitch): file integrity
monitoring with eBPF (BPF LSM), loaded from an initramfs bundled into the
kernel image so it runs before any code from the root filesystem.

Status: **Phase 2**: snitch is built and started as a service from the root
filesystem (monitor mode). Loading it from the initramfs is Phase 3.
Current state, decisions and gotchas: [AGENTS.md](AGENTS.md).

Target release: Yocto 6.0 "wrynose" (Linux 6.18, Rust 1.94.1).

## Build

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
| `recipes-kernel/linux/linux-yocto_%.bbappend` | BPF, BTF (`KERNEL_DEBUG = "True"`), BPF LSM, `CONFIG_LSM` incl. `bpf` |
| `classes/snitch-kernel-check.bbclass` | Fails the build if the final kernel `.config` lacks a required option |
| `recipes-devtools/bpf-linker/` | `bpf-linker-native`, linked against the same LLVM as `rust-native` |
| `classes/cargo-bpf.bbclass` | Builds Rust BPF programs (`bpfel-unknown-none`, `-Z build-std=core`) inside cargo recipes |
| `recipes-devtools/rust/rust-library-crates.inc` | Crates the Rust standard library workspace needs for `-Z build-std`; tied to the Rust version |
| `scripts/cargo-lock-to-crates-inc` | Generates `*-crates.inc` from one or more `Cargo.lock` files |
| `recipes-security/snitch/` | snitch with `--watch-ebpf` (x86-64, aarch64) or `--watch-files` (other), first-boot hashing, systemd units |
| `recipes-core/images/snitch-image-dev.bb` | Dev image: ssh (dropbear), passwordless root, bpftool, snitch |

## snitch

`snitch_git.bb` builds snitch with the `ebpf` feature on x86-64 and aarch64
(BPF programs via `cargo-bpf.bbclass`) and installs:

- `/etc/snitch/config.yaml`: watches `SNITCH_DIRECTORIES` (default `/etc /usr`),
  database in `SNITCH_ROOT` (default `/var/lib/snitch`), no senders, empty
  backend token (messages are only logged). Replace it with a bbappend or
  provision it on the device.
- `snitch-init.service`: `snitch --init` on first boot (skipped once the
  database exists).
- `snitch.service`: `snitch --watch-ebpf` (`--watch-files` without the `ebpf`
  PACKAGECONFIG, e.g. on armv7).

The first boot hashes the files as found on the device, so the baseline is
only as trustworthy as the device at that moment.

The recipe fetches the `ebpf-lsm` branch. To build a local checkout instead:

```sh
SNITCH_SRC=$HOME/src/snitch/snitch \
  kas build kas/qemux86-64.yml:kas/snitch-src.yml
```

In-VM checks: `scripts/snitch-service-vm-test.sh` (the service) and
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
