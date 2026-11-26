#!/bin/sh
# Phase 1 checks for `snitch --watch-ebpf`, run inside snitch-image-dev as
# root with the snitch binary at /usr/bin/snitch:
#   scp -O -P 2222 snitch root@localhost:/usr/bin/
#   ssh -p 2222 root@localhost sh -s < scripts/snitch-ebpf-vm-test.sh
#
# Every operation below should show up in the log with the process that did
# it. Expected messages are listed next to each step.

D=/srv/watched
LOG=/tmp/snitch-watch.log
step() { echo; echo "=== $*"; }

rm -rf /etc/snitch $D /tmp/a-moved
mkdir -p /etc/snitch $D/sub
for f in a b c d; do echo "content $f" > $D/$f; done
echo "content e" > $D/sub/e
cat > /etc/snitch/config.yaml <<EOF
directories:
  - $D
sender: {}
snitch_root: /etc/snitch
url: http://127.0.0.1:9
token: test
EOF

step "init"
snitch --init --config /etc/snitch/config.yaml 2>&1 | tail -1

step "start --watch-ebpf"
snitch --watch-ebpf --verbose --config /etc/snitch/config.yaml > $LOG 2>&1 &
PID=$!
for i in 1 2 3 4 5 6 7 8 9 10; do grep -q 'watching .* files' $LOG && break; sleep 1; done
grep -E 'watching|Error|error' $LOG
echo "lsm programs loaded: $(bpftool prog show 2>/dev/null | grep -c 'lsm ')"

step "operations"
echo changed >> $D/a                       # Hash mismatch a
: >> $D/b                                  # opened for writing b, no mismatch
: > $D/c                                   # Hash mismatch c (O_TRUNC open)
echo new > $D/d.new; mv $D/d.new $D/d      # File created d.new, File replaced d, Hash mismatch d
sleep 2
echo again >> $D/d                         # Hash mismatch d (new inode is watched)
rm $D/sub/e                                # File removed sub/e
touch $D/sub/new                           # File created sub/new
mkdir $D/newdir                            # File created newdir
ln $D/b $D/sub/b-link                      # Hard link created b
ln -s /etc/passwd $D/evil                  # File created evil
chmod 4755 $D/b                            # Permissions changed b
chown 1:1 $D/b                             # Owner changed b
mv $D/a $D/sub/a2                          # File renamed a
sleep 7                                    # open-for-write recheck is after 5 s

step "messages"
kill $PID
grep -vE 'DEBUG|reqwest|hyper|connect|backend' $LOG | sed 's/^\[[^]]*\] *//'
echo
echo "messages by title:"
grep -oE 'INFO +snitch::(ebpf|dispatcher)\] [A-Za-z ]+:' $LOG | sed 's/.*\] //' | sort | uniq -c
