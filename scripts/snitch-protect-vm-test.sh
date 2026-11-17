#!/bin/sh
# Phase 3 checks, run inside snitch-image-dev booted from the kernel with the
# bundled snitch-initramfs (snapshot mode: everything here is discarded):
#   ssh -p 2222 root@localhost sh -s < scripts/snitch-protect-vm-test.sh
#
# Expects: programs loaded and pinned before switch_root, snitch.service
# owning the pinned maps, every tamper attempt below refused and reported,
# monitoring still working, restarts getting the maps from the fd store.

P=/sys/fs/bpf/snitch
step() { echo; echo "=== $*"; }
journal() { journalctl -u snitch.service --no-pager -o cat "$@"; }
# refused DESCRIPTION COMMAND...: the command must fail
refused() {
	desc=$1; shift
	if out=$("$@" 2>&1); then
		echo "FAIL (allowed): $desc"
	else
		echo "ok (refused): $desc: $(echo "$out" | tail -n 1)"
	fi
}
daemon() { systemctl show -p MainPID --value snitch.service; }

step "boot"
for i in $(seq 1 300); do
	journal | grep -q 'watching .* files' && break
	sleep 1
done
echo "lsm: $(cat /sys/kernel/security/lsm)"
echo "lockdown: $(cat /sys/kernel/security/lockdown)"
ls $P | tr '\n' ' '; echo
echo "programs: $(bpftool prog show | grep -cE ' lsm | cgroup_sysctl ') (lsm + cgroup_sysctl)"
journal | grep -E 'watching|fd store|Error|error|without' | head -n 5
systemctl show -p Type -p ActiveState snitch.service | tr '\n' ' '; echo
D=$(daemon); echo "daemon pid $D"

step "pins and mounts"
refused "rm pin" rm $P/link_file_open
refused "rename pin" mv $P/map_WATCHED $P/moved
refused "rename onto pin" sh -c "touch /tmp/x && mv /tmp/x $P/link_bpf"
refused "umount bpffs" umount /sys/fs/bpf
refused "lazy umount bpffs" umount -l /sys/fs/bpf
refused "lazy umount /sys" umount -l /sys
mkdir -p /tmp/mnt
refused "move bpffs" mount --move /sys/fs/bpf /tmp/mnt
# Bind mounts from the root fs don't hold the pins: util-linux (new mount
# API, move_mount) can mount them, and they can be unmounted.
mkdir -p /tmp/bind
if mount --bind /etc /tmp/bind && umount /tmp/bind; then
	echo "ok (allowed): bind mount from the root fs, and umount"
else
	echo "FAIL (refused): bind mount from the root fs, or its umount"
fi

step "bpf()"
refused "link detach (pin)" bpftool link detach pinned $P/link_file_open
LID=$(bpftool link show pinned $P/link_path_unlink | head -n 1 | cut -d: -f1)
refused "link detach (id $LID)" bpftool link detach id "$LID"
refused "open map pin" bpftool map dump pinned $P/map_WATCHED
# Every map of the monitoring and protection programs, .rodata included
for MID in $(for prog in file_open bpf sb_umount; do
	bpftool prog show name $prog | grep -o 'map_ids [0-9,]*' | cut -d' ' -f2 | tr , '\n'
done | sort -un); do
	refused "open map by id $MID" bpftool map show id "$MID"
done

# freplace (BPF_PROG_TYPE_EXT) and fentry/fexit need BTF func_info of the
# target program; without it nobody can replace or wrap snitch's programs.
if bpftool prog show name file_open | grep -q btf_id; then
	echo "FAIL: snitch's programs have BTF (freplace could replace them)"
else
	echo "ok: snitch's programs have no BTF (no freplace/fentry target)"
fi

step "sysctl"
refused "kernel.ftrace_enabled=0" sh -c 'echo 0 > /proc/sys/kernel/ftrace_enabled'
echo "kernel.ftrace_enabled = $(cat /proc/sys/kernel/ftrace_enabled)"

step "daemon"
refused "kill -9 snitch" kill -9 "$D"
refused "kill -STOP snitch" kill -STOP "$D"
kill -0 "$D" && echo "ok (allowed): kill -0 snitch"
refused "/proc/snitch/mem" dd if=/proc/$D/mem of=/dev/null bs=1 count=1
refused "/proc/1/mem" dd if=/proc/1/mem of=/dev/null bs=1 count=1
cat /proc/$D/status > /dev/null && echo "ok (allowed): /proc/snitch/status"

step "lockdown and modules"
modprobe nls_utf8 && echo "ok: signed module loaded ($(lsmod | grep -c nls_utf8))"

step "monitoring still works"
echo changed >> /etc/issue
sleep 3
journal | grep -A1 'Hash mismatch' | tail -n 2

step "tamper reports"
journal | grep -c 'Tamper attempt blocked' | sed 's/^/reports: /'
journal | grep -A1 'Tamper attempt blocked' | grep -v '^--' | sed 's/^\[[^]]*\] *//'

step "restart"
systemctl restart snitch.service
sleep 6
D2=$(daemon); echo "daemon pid $D -> $D2"
journal -n 4 | grep -E 'fd store|watching|Error'
refused "kill -9 new snitch" kill -9 "$D2"
echo changed >> /etc/motd
sleep 3
journal -n 3 | grep -A1 'Hash mismatch'

step "stop and start"
systemctl stop snitch.service
systemctl start snitch.service
sleep 6
systemctl show -p ActiveState snitch.service
journal -n 4 | grep -E 'fd store|watching|Error'

step "last: lazy umount /"
refused "lazy umount /" umount -l /
echo "still here: $(ls $P | wc -l) pins"
