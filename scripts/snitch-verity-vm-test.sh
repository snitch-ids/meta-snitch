#!/bin/sh
# dm-verity checks (kas/verity.yml), run inside snitch-image-dev booted from
# its .ext4.verity image with the bundled initramfs (snapshot mode):
#   ssh -p 2222 root@localhost sh -s < scripts/snitch-verity-vm-test.sh
# With CORRUPT=<byte offset> (on the root device) first, the last step
# changes that block underneath dm-verity and reads it back.
#
# Expects:
# - / is the dm-verity device, read-only; the initramfs opened it before
#   loading snitch's BPF programs
# - snitch: / found as dm-verity, its files not hashed; the hash database
#   from the build is writable (/var/lib overlay); startup check clean
# - --check: dm-verity ok, protection loaded, no FAIL
# - unknown code (on by default with /usr verified) and mounts over watched
#   files are reported
# - with /etc on an overlay (overlayfs-etc): a changed /etc file is reported
#   live and at the next start, accepted changes stay accepted
# - a changed block on the root device: reads fail, snitch reports it
step() { echo; echo "=== $(date +%T) $*"; }
journal() { journalctl -u snitch.service --no-pager -o cat "$@"; }
strip() { sed 's/^\[[^]]*\] *//'; }
since() { date '+%Y-%m-%d %H:%M:%S'; }
# wait_for SECONDS PATTERN [journalctl args]
wait_for() {
	secs=$1; pattern=$2; shift 2
	for i in $(seq 1 "$secs"); do
		journal "$@" | grep -qE "$pattern" && return 0
		sleep 1
	done
	echo "TIMEOUT waiting for: $pattern"
	return 1
}
restart() {
	T=$(since)
	systemctl restart snitch.service
	wait_for 120 'startup check' --since "$T"
}

step "boot"
wait_for 300 'startup check'
cat /proc/cmdline
# mounts: mount point, file system, source, options
mnt() { awk -v m="$1" '$2 == m {print $2, $3, $1, substr($4, 1, 2)}' /proc/mounts | tail -n 1; }
mnt /
echo "dm-0: $(cat /sys/block/dm-0/dm/name) on $(ls /sys/block/dm-0/slaves)"
dmesg | grep -E 'snitch:|device-mapper: verity' | head -n 4
if touch /usr/x 2>/dev/null; then echo "FAIL: /usr is writable"; else echo "/usr: read-only"; fi
for m in /var/lib /etc /data /etc/machine-id; do mnt $m; done
echo "snitch-init.service: $(systemctl show -p ConditionResult --value snitch-init.service) (no: skipped)"
journalctl -b -u snitch-firstboot.service --no-pager -o cat | grep -E 'accepted|Failed' | strip
journal | grep -E 'dm-verity|startup check|watching|reporting|Hash mismatch|File removed|New file' | strip | head -n 12
echo "snitch.service: $(systemctl is-active snitch.service)"

step "snitch --check"
snitch --check 2>&1 | grep -vE '^\s*$'
echo "exit $?"

step "unknown code: a copy of busybox in /tmp"
cp "$(readlink -f /bin/sh)" /tmp/busybox
T=$(since); /tmp/busybox true; sleep 3
journal --since "$T" | grep -A1 'Unknown' | strip

step "mount over a watched file"
echo fake > /tmp/issue
T=$(since); mount --bind /tmp/issue /etc/issue; sleep 3
journal --since "$T" | grep -A1 'Mount over' | strip
umount /etc/issue

if [ -n "$(mnt /etc)" ]; then
	step "/etc overlay: change a file from the image, add one"
	grep ' /etc ' /proc/self/mountinfo | grep -o 'xino=[a-z]*' || echo "xino: off (default)"
	T=$(since)
	echo "# changed on the device" >> /etc/issue.net
	echo new > /etc/snitch-test-new
	sleep 3
	journal --since "$T" | grep -E 'issue.net|snitch-test-new' | strip | sort -u
	stat -c '%n dev %d' /etc/issue.net /etc/hostname

	step "restart: the changes are reported again until accepted"
	restart
	journal --since "$T" | grep -E 'startup check' | strip | tail -n 1
	snitch --accept /etc/issue.net /etc/snitch-test-new 2>&1 | strip | tail -n 2
	restart
	journal --since "$T" | grep -E 'startup check' | strip | tail -n 1

	step "an overlay without xino over a watched directory (/etc/default)"
	f=$(find /etc/default -type f | head -n 1)
	mkdir -p /data/t/u /data/t/w
	mount -t overlay t -o lowerdir=/etc/default,upperdir=/data/t/u,workdir=/data/t/w,xino=off /etc/default
	echo new > /etc/default/snitch-upper
	restart
	journal --since "$T" | grep -E 'xino' | strip
	snitch --check 2>&1 | grep -A1 'xino'
	stat -c '%n dev %d ino %i' /etc/default /etc/default/snitch-upper "$f"
	T=$(since)
	echo "# changed" >> "$f"
	sleep 3
	journal --since "$T" | grep -A1 -E 'modified|opened|created' | strip | sort -u
	umount /etc/default
	rm -rf /data/t
	restart
fi

if [ -n "${CORRUPT:-}" ]; then
	step "changed block on the root device (underneath dm-verity)"
	dev=$(ls /sys/block/dm-0/slaves)
	printf 'XXXXXXXX' | dd of=/dev/$dev bs=1 seek="$CORRUPT" 2>&1 | grep -v records
	sync
	echo 3 > /proc/sys/vm/drop_caches
	T=$(since)
	cat "${CORRUPT_FILE:-/etc/issue}" >/dev/null 2>&1 && echo "FAIL: read worked" || echo "read failed (expected)"
	sleep 3
	journal --since "$T" | grep -E 'dm-verity error' | strip
	snitch --check 2>&1 | grep -A1 'FAIL'
fi
echo done
