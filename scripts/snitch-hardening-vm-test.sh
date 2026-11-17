#!/bin/sh
# Phase 5 checks, run inside snitch-image-dev booted with the bundled
# initramfs (bzImage-initramfs-*, snapshot mode):
#   ssh -p 2222 root@localhost sh -s < scripts/snitch-hardening-vm-test.sh
# With a backend, the --config drop-in also shows up there ("Configuration
# changed"):
#   { echo SNITCH_URL=http://10.0.2.2:8081 SNITCH_TOKEN=<token>; \
#     cat scripts/snitch-hardening-vm-test.sh; } | ssh -p 2222 root@localhost sh -s
#
# Expects:
# - build-time baseline: snitch-init.service skipped, snitch-firstboot.service
#   accepted machine-id and ld.so.cache, the startup check finds nothing
# - a file changed while snitch is stopped is reported once at the start
# - exec lock: drop-ins that run another program, preload a library, or a
#   bind mount over the binary make snitch.service fail; writing the binary
#   is refused; snitch reports all of it when it runs again
# - snitch.service keeps its 4 map fds in the fd store throughout
C=/etc/snitch/config.yaml
DROPIN=/run/systemd/system/snitch.service.d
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
fds() { systemctl show -p NFileDescriptorStore --value snitch.service; }
result() { echo "snitch.service: $(systemctl is-active snitch.service), $(fds) stored fds"; }
# attack NAME: snitch.service with the drop-in from stdin must fail
attack() {
	mkdir -p $DROPIN
	cat > $DROPIN/attack.conf
	systemctl daemon-reload
	T=$(since)
	systemctl restart snitch.service 2>/dev/null
	sleep 4
	journalctl --since "$T" --no-pager -o cat | grep -E 'Operation not permitted|cannot be preloaded|Failed to execute|failed to map' | sort -u | head -n 3
	result
	rm -f $DROPIN/attack.conf
	systemctl daemon-reload
	systemctl reset-failed snitch.service
}
# restart_ok: snitch runs again and reports what it was kept from doing
restart_ok() {
	T=$(since)
	systemctl restart snitch.service
	wait_for 60 'watching .* files' --since "$T" || return
	sleep 3
	journal --since "$T" | grep -E 'Tamper attempt|fd store|Hash mismatch|File removed' | strip | sort -u
	result
}

step "boot: baseline from the build"
wait_for 300 'startup check'
grep -h 'snitch' /run/initramfs.log 2>/dev/null
dmesg | grep -o 'snitch: .*exec lock[^)]*)' | head -n 1
echo "snitch-init.service: $(systemctl show -p ConditionResult --value snitch-init.service) (no: skipped)"
journalctl -b -u snitch-firstboot.service --no-pager -o cat | grep -E 'accepted|removed|Failed' | strip
[ -e /var/lib/snitch/accept-at-first-boot ] && echo "FAIL: accept-at-first-boot still there"
journal | grep -E 'startup check|Hash mismatch|File removed' | strip
result

step "file changed while snitch is stopped"
systemctl stop snitch.service
echo "# changed while snitch was stopped" >> /etc/issue
restart_ok
echo "Hash mismatch reports for /etc/issue: $(journal | grep -c 'File was modified: /etc/issue')"
# Each start reports it again until it is accepted.
snitch --accept /etc/issue 2>&1 | strip

step "writing the snitch binary (stopped, so not busy)"
systemctl stop snitch.service
if sh -c 'echo x >> /usr/bin/snitch' 2>/dev/null; then echo "FAIL: appended"; else echo "ok (refused)"; fi
if sh -c ': > /usr/bin/snitch' 2>/dev/null; then echo "FAIL: truncated"; else echo "ok (refused)"; fi
restart_ok

step "drop-in: ExecStart=/bin/sh"
attack <<'EOF'
[Service]
ExecStart=
ExecStart=/bin/sh -c "sleep 600"
EOF
restart_ok

step "drop-in: ExecStartPre=/bin/true"
attack <<'EOF'
[Service]
ExecStartPre=/bin/true
EOF
restart_ok

step "drop-in: a copy of the snitch binary"
cp /usr/bin/snitch /tmp/snitch-copy
attack <<'EOF'
[Service]
ExecStart=
ExecStart=/tmp/snitch-copy --watch-ebpf
EOF
rm -f /tmp/snitch-copy
restart_ok

step "drop-in: LD_PRELOAD of a library from /tmp"
lib=$(ls /usr/lib/libz.so.* 2>/dev/null | head -n 1)
cp "$lib" /tmp/evil.so
T=$(since)
mkdir -p $DROPIN
printf '[Service]\nEnvironment=LD_PRELOAD=/tmp/evil.so\n' > $DROPIN/attack.conf
systemctl daemon-reload
systemctl restart snitch.service
wait_for 60 'watching .* files' --since "$T"
sleep 3
journalctl --since "$T" --no-pager -o cat | grep -E 'evil.so' | strip | sort -u | head -n 3
# ld.so leaves the read-only part it mapped first; nothing executable.
grep evil.so /proc/$(systemctl show -p MainPID --value snitch.service)/maps | awk '{print "evil.so in snitch: " $2}'
rm -f $DROPIN/attack.conf /tmp/evil.so
systemctl daemon-reload
restart_ok

step "bind mount over the snitch binary"
# Bind mounts from the root fs are allowed (only / itself is protected);
# the exec lock trusts inodes, not paths.
if mount --bind "$(readlink -f /bin/sh)" /usr/bin/snitch; then
	attack </dev/null
	umount /usr/bin/snitch || echo "FAIL: can't unmount it again"
	restart_ok
else
	echo "FAIL: bind mount refused"
fi

if [ -n "${SNITCH_URL:-}" ] && [ -n "${SNITCH_TOKEN:-}" ]; then
	step "drop-in: another configuration (backend: Configuration changed)"
	set_config() {
		if grep -q "^$1:" $C; then sed -i "s|^$1:.*|$1: $2|" $C; else echo "$1: $2" >> $C; fi
	}
	set_config token "\"$SNITCH_TOKEN\""
	set_config url "$SNITCH_URL"
	set_config heartbeat_interval 10
	snitch --accept $C 2>&1 | strip
	restart_ok
	sleep 15
	{ echo "# another configuration"; cat $C; } > /run/other.yaml
	mkdir -p $DROPIN
	printf '[Service]\nExecStart=\nExecStart=/usr/bin/snitch --watch-ebpf --config /run/other.yaml\n' > $DROPIN/attack.conf
	systemctl daemon-reload
	restart_ok
	sleep 15
	rm -f $DROPIN/attack.conf
	systemctl daemon-reload
	restart_ok
fi

step "self-test"
wait_for 90 'self-test passed|Self-test failed'
journal | grep -E 'self-test|Self-test' | strip | tail -n 2
echo done
