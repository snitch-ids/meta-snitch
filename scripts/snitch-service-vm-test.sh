#!/bin/sh
# Phase 2 checks for the snitch recipe, run inside snitch-image-dev (snapshot
# mode: the changes below are discarded with the VM):
#   ssh -p 2222 root@localhost sh -s < scripts/snitch-service-vm-test.sh
#
# Expects: snitch-init.service hashed /etc and /usr on first boot,
# snitch.service runs `snitch --watch-ebpf`, and each change below shows up
# in its journal with the process that made it.

step() { echo; echo "=== $*"; }
journal() { journalctl -u snitch.service --no-pager -o cat "$@"; }

step "first boot"
for i in $(seq 1 600); do
	journal | grep -q 'watching .* files' && break
	sleep 1
done
for u in snitch-init snitch; do echo "$u: $(systemctl show -p ActiveState -p Result $u.service | tr '\n' ' ')"; done
journalctl -u snitch-init.service --no-pager -o cat | grep -vE 'DEBUG' | tail -3
journal | grep -E 'watching|backend|Error|error' | head -n 5
ls -d /var/lib/snitch/db
echo "lsm programs loaded: $(bpftool prog show 2>/dev/null | grep -c 'lsm ')"
grep -E 'directories|^  -|snitch_root|token' /etc/snitch/config.yaml

step "operations"
MARK=$(date '+%Y-%m-%d %H:%M:%S')
sleep 1
echo "changed" >> /etc/issue                 # Hash mismatch /etc/issue
OLD_INO=$(ls -i /etc/issue.net | awk '{print $1}')
rm /etc/issue.net                            # File removed
cp /usr/bin/env /usr/bin/dropped             # File created
# The new file may get the removed file's inode number; that must not be
# reported as a change to /etc/issue.net.
chmod 4755 /usr/bin/dropped
echo "inode of removed issue.net: $OLD_INO, of new dropped: $(ls -i /usr/bin/dropped | awk '{print $1}')"
chmod 0600 /etc/hostname                     # Permissions changed
mv /etc/motd /etc/motd.old                   # File renamed (only)
sleep 3
journal --since "$MARK" | grep -vE 'DEBUG|opened for writing|watching'

step "restart (no second init)"
systemctl restart snitch.service
sleep 5
# snitch-init is pulled in again but skipped: the database exists.
systemctl show -p ActiveState snitch.service
systemctl show -p ConditionResult snitch-init.service
journal -n 3 | grep -E 'watching'
