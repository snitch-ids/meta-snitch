#!/bin/sh
# Phase 4 checks (heartbeat and self-test), run inside snitch-image-dev
# (snapshot mode) with a snitch-backend reachable from the VM:
#   { echo SNITCH_URL=http://10.0.2.2:8081 SNITCH_TOKEN=<token>; \
#     cat scripts/snitch-heartbeat-vm-test.sh; } | ssh -p 2222 root@localhost sh -s
#
# Booted with the bundled initramfs (protected): the self-test covers file
# monitoring and self-protection, and passes; stopping snitch for 75 s
# makes the backend alert "Heartbeat missing", starting it "snitch
# restarted". Booted without it (snitch loads the programs itself):
# kernel.ftrace_enabled=0 fails the self-test, and freezing snitch with
# SIGSTOP makes the backend alert "Heartbeat missing", then "Heartbeats back".
# The backend side is checked on the backend (its log or messages).

: "${SNITCH_URL:?}" "${SNITCH_TOKEN:?}"
C=/etc/snitch/config.yaml
step() { echo; echo "=== $(date +%T) $*"; }
journal() { journalctl -u snitch.service --no-pager -o cat "$@"; }
# wait_for SECONDS PATTERN [journalctl args]: wait for PATTERN in snitch's journal
wait_for() {
	secs=$1; pattern=$2; shift 2
	for i in $(seq 1 "$secs"); do
		journal "$@" | grep -qE "$pattern" && return 0
		sleep 1
	done
	echo "TIMEOUT waiting for: $pattern"
	return 1
}
since() { date '+%Y-%m-%d %H:%M:%S'; }

step "boot"
wait_for 300 'watching .* files'
if [ -e /sys/fs/bpf/snitch/map_CONTROL ]; then MODE=protected; else MODE=unprotected; fi
echo "mode: $MODE"
wait_for 30 'self-test passed|Self-test failed'
journal | grep -E 'self-test|Self-test' | sed 's/^\[[^]]*\] *//'

step "heartbeat on, every 10 s"
# set KEY VALUE: replace or append a top-level setting
set_config() {
	if grep -q "^$1:" $C; then sed -i "s|^$1:.*|$1: $2|" $C; else echo "$1: $2" >> $C; fi
}
set_config token "\"$SNITCH_TOKEN\""
set_config url "$SNITCH_URL"
set_config heartbeat_interval 10
grep -E '^(url|heartbeat_interval):' $C
T=$(since)
systemctl restart snitch.service
wait_for 30 'heartbeat every' --since "$T"
sleep 20
journal --since "$T" | grep -E 'heartbeat|self-test|fd store' | sed 's/^\[[^]]*\] *//'

if [ $MODE = protected ]; then
	step "stop snitch for 75 s (backend: Heartbeat missing)"
	systemctl stop snitch.service
	sleep 75
	T=$(since)
	systemctl start snitch.service
	wait_for 30 'watching' --since "$T"
	sleep 15
	journal --since "$T" | grep -E 'heartbeat|fd store|not delivered' | sed 's/^\[[^]]*\] *//'
else
	step "kernel.ftrace_enabled=0 (no guard without the initramfs)"
	T=$(since)
	sysctl -w kernel.ftrace_enabled=0
	wait_for 150 'Self-test failed' --since "$T" && journal --since "$T" | grep -A2 'Self-test failed' | head -n 3
	T=$(since)
	sysctl -w kernel.ftrace_enabled=1
	wait_for 150 'Self-test passed again' --since "$T" && echo "self-test passes again"

	# BPF_LINK_DETACH doesn't work on LSM (tracing) links; what silences
	# snitch here is stopping it, which only the heartbeat catches.
	step "kill -STOP snitch for 75 s (backend: Heartbeat missing, Heartbeats back)"
	D=$(systemctl show -p MainPID --value snitch.service)
	kill -STOP "$D" && echo "stopped $D"
	sleep 75
	kill -CONT "$D" && echo "continued"
	sleep 15
fi

step "heartbeat delivery problems"
journal | grep -E 'not delivered|delivered again' | sed 's/^\[[^]]*\] *//' || true
echo done
