#!/bin/sh
# Phase 0 spike checks, run inside snitch-image-dev (as root):
#   ssh -p 2222 root@localhost sh -s < scripts/spike-vm-test.sh
#
# S2  Rust BPF LSM program with BTF offsets loads, attaches, reports, denies
# S3  program pinned from the initramfs survives switch_root and keeps enforcing
# S4  global tracing switches don't disarm it
#     (kernel.ftrace_enabled=0 does disarm BPF LSM: trampolines are ftrace
#     direct calls; S5 guards that sysctl)
# S5  cgroup/sysctl program on the cgroup2 root refuses writes to
#     kernel.ftrace_enabled
# T1  baseline tamper: deleting the pins detaches the programs (why
#     self-protection is needed)

P=/etc/snitch-spike-protected
W=/root/spike-watched

step() { echo; echo "=== $*"; }
try_write() {
	if echo "x" >> "$1" 2>/dev/null; then echo "RESULT write $1: allowed"; else echo "RESULT write $1: DENIED"; fi
}
try_sysctl() {
	if echo "$2" > "/proc/sys/$1" 2>/dev/null; then echo "RESULT sysctl $1=$2: allowed"; else echo "RESULT sysctl $1=$2: DENIED"; fi
	echo "  $1 is now $(cat /proc/sys/$1)"
}

step "kernel"
uname -r
echo "lsm: $(cat /sys/kernel/security/lsm)"
spike offsets

step "S3: state after boot (pinned from initramfs?)"
ls -la /sys/fs/bpf/snitch-spike/ 2>&1
bpftool link show 2>&1 | grep -A2 -E 'lsm|cgroup'
bpftool cgroup show /sys/fs/cgroup 2>&1
spike stats

step "S3: write to protected file (expect DENIED)"
try_write $P
spike stats
spike read-pinned --for 1

step "S5: kernel.ftrace_enabled is locked (expect DENIED, value stays 1)"
try_sysctl kernel/ftrace_enabled 0
sysctl -w kernel.ftrace_enabled=0 2>&1 | sed 's/^/  sysctl(8): /'
try_write $P
step "S5: other sysctls still writable (expect allowed)"
try_sysctl vm/swappiness "$(cat /proc/sys/vm/swappiness)"
spike stats | grep sysctl

step "S2: runtime watch (monitor mode) on $W"
echo hello > $W
spike watch --for 8 $W > /tmp/watch.log 2>&1 &
WATCH_PID=$!
sleep 3
try_write $W
step "S4: kprobes/enabled=0"
mountpoint -q /sys/kernel/debug || mount -t debugfs none /sys/kernel/debug
echo 0 > /sys/kernel/debug/kprobes/enabled; echo "kprobes/enabled=$(cat /sys/kernel/debug/kprobes/enabled)"
try_write $W
try_write $P
echo 1 > /sys/kernel/debug/kprobes/enabled
step "S4: tracefs tracing_on=0, current_tracer=nop"
T=/sys/kernel/tracing
mountpoint -q $T || mount -t tracefs none $T
echo 0 > $T/tracing_on; echo nop > $T/current_tracer
try_write $W
try_write $P
echo 1 > $T/tracing_on
wait $WATCH_PID
echo "--- watch output (expect 3 events for $W):"
cat /tmp/watch.log

step "T1a: root deletes the sysctl guard pin, then ftrace_enabled=0"
rm /sys/fs/bpf/snitch-spike/link_sysctl_guard
sleep 1
echo "cgroup links left: $(bpftool link show 2>&1 | grep -c cgroup)"
try_sysctl kernel/ftrace_enabled 0
echo "(expect allowed: LSM program disarmed by ftrace_enabled=0)"
try_write $P
try_sysctl kernel/ftrace_enabled 1
echo "(expect DENIED again)"
try_write $P

step "T1b: root deletes the LSM link pin"
rm /sys/fs/bpf/snitch-spike/link_file_open
sleep 1
echo "lsm links left: $(bpftool link show 2>&1 | grep -c lsm)"
try_write $P
