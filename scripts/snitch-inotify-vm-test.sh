#!/bin/sh
# Checks for machines without BPF (armv7: kas/qemuarm.yml), where
# `snitch --watch` uses inotify. Run inside snitch-image-dev (snapshot mode:
# the changes are discarded with the VM):
#   ssh -p 2222 root@127.0.0.1 sh -s < scripts/snitch-inotify-vm-test.sh
# With a backend (heartbeats in mode "files", messages sent on stop):
#   { echo SNITCH_URL=http://10.0.2.2:8081 SNITCH_TOKEN=<token>; \
#     cat scripts/snitch-inotify-vm-test.sh; } | ssh -p 2222 root@127.0.0.1 sh -s

step() { echo; echo "=== $*"; }
journal() { journalctl -u snitch.service --no-pager -o cat "$@"; }
C=/etc/snitch/config.yaml

step "boot"
for i in $(seq 1 900); do
	systemctl is-active -q snitch.service && break
	sleep 1
done
echo "$(uname -m), Linux $(uname -r)"
for u in snitch-firstboot snitch-init snitch; do
	echo "$u: $(systemctl show -p ActiveState -p Result $u.service | tr '\n' ' ')"
done
ls -l $C | awk '{print "config.yaml:", $1}'
ls -d /var/lib/snitch/db
echo "pinned BPF objects: $(ls /sys/fs/bpf/snitch 2>/dev/null | wc -l)"
journal | grep -vE 'DEBUG' | head -n 8
for i in $(seq 1 600); do
	journal | grep -q 'startup check:' && break
	sleep 1
done
journal | grep 'startup check:'

step "snitch --check"
snitch --check
echo "exit code $?"

step "single changes: Hash mismatch, File removed, File created, Permissions changed, File renamed"
MARK=$(date '+%Y-%m-%d %H:%M:%S')
sleep 1
echo "changed" >> /etc/issue
rm /etc/issue.net
cp /usr/bin/env /usr/bin/dropped
chmod 0600 /etc/hostname
mv /etc/motd /etc/motd.old
sleep 5
journal --since "$MARK" | grep -vE 'DEBUG'

step "same content written again, touch: no messages expected"
MARK=$(date '+%Y-%m-%d %H:%M:%S')
sleep 1
cp /etc/passwd /tmp/passwd && cat /tmp/passwd > /etc/passwd
touch /etc/group
sleep 4
echo "messages: $(journal --since "$MARK" | grep -cvE 'DEBUG')"
journal --since "$MARK" | grep -vE 'DEBUG' | head -n 5

step "sed -i: File created (its temporary file), File replaced, Hash mismatch"
MARK=$(date '+%Y-%m-%d %H:%M:%S')
sleep 1
sed -i 's/^root:/root:/; $a # edited' /etc/profile
sleep 4
journal --since "$MARK" | grep -vE 'DEBUG'

step "reads only: no messages expected"
MARK=$(date '+%Y-%m-%d %H:%M:%S')
sleep 1
cat /etc/passwd /etc/group > /dev/null
ls -R /usr/lib > /dev/null
sleep 4
echo "messages: $(journal --since "$MARK" | grep -cvE 'DEBUG')"
journal --since "$MARK" | grep -vE 'DEBUG' | head -n 5

step "50 new files: one summary expected"
MARK=$(date '+%Y-%m-%d %H:%M:%S')
sleep 1
mkdir /etc/many
for i in $(seq 1 50); do echo "$i" > /etc/many/f$i; done
sleep 6
echo "log lines: $(journal --since "$MARK" | grep -cvE 'DEBUG|Many files changed')"
journal --since "$MARK" | grep -A 12 'Many files changed'

step "snitch --scan against the build-time database"
snitch --scan 2>&1 | grep -vE 'DEBUG' | tail -n 12

step "snitch --accept, then --scan finds nothing"
snitch --accept /etc/issue /etc/issue.net /usr/bin/dropped /etc/hostname /etc/motd /etc/motd.old /etc/many /etc/profile
snitch --scan 2>&1 | grep -vE 'DEBUG' | tail -n 4

step "changes while snitch is stopped: the startup check reports them"
systemctl stop snitch.service
echo "# while stopped" >> /etc/fstab
rm /etc/shells
MARK=$(date '+%Y-%m-%d %H:%M:%S')
systemctl start snitch.service
for i in $(seq 1 600); do
	journal --since "$MARK" | grep -q 'startup check:' && break
	sleep 1
done
sleep 3
journal --since "$MARK" | grep -E 'startup check|Hash mismatch|File removed|wasn.t watching'
snitch --accept /etc/fstab /etc/shells

if [ -n "${SNITCH_URL:-}" ] && [ -n "${SNITCH_TOKEN:-}" ]; then
	step "backend: heartbeats in mode files"
	set_config() {
		if grep -q "^$1:" $C; then sed -i "s|^$1:.*|$1: $2|" $C; else echo "$1: $2" >> $C; fi
	}
	set_config token "\"$SNITCH_TOKEN\""
	set_config url "$SNITCH_URL"
	MARK=$(date '+%Y-%m-%d %H:%M:%S')
	systemctl restart snitch.service
	sleep 15
	journal --since "$MARK" | grep -iE 'heartbeat|backend|mode' | head -n 5
	snitch --check 2>&1 | grep -iE 'backend|token|heartbeat'

	step "stop right after a change: the message still goes out"
	MARK=$(date '+%Y-%m-%d %H:%M:%S')
	echo "before stop" >> /etc/issue
	sleep 0.5
	systemctl stop snitch.service
	journal --since "$MARK" | grep -vE 'DEBUG'
	echo "stop result: $(systemctl show -p Result -p ExecMainStatus snitch.service | tr '\n' ' ')"
	echo "Check the backend for '/etc/issue' after $MARK."
	systemctl start snitch.service
fi
