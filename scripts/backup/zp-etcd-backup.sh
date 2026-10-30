#!/usr/bin/env bash
#
# Take an etcd snapshot and hand it to the calling user so it can be copied off
# this machine.
#
# REQUIRES /etc/sudoers.d/zp-backup on this node. Without it, every sudo below
# wants a password, there is no terminal over ssh to type one into, and the
# whole thing fails. That file is in the repository at
# scripts/backup/zp-backup.sudoers and installing it is a step in the rebuild.
#
# EVERY SUDO HERE USES -n, MEANING "DO NOT ASK".
#
# Without it, a missing permission makes sudo wait forever for a password that
# nobody will ever type, and the caller hangs instead of failing. Failing fast
# and loudly beats hanging quietly every single time.
#
# WHY THIS IS A FILE ON THE NODE RATHER THAN A COMMAND SENT OVER SSH.
#
# The first version was a long line of bash sent from PowerShell through ssh and
# it failed, because an argument containing double quotes does not reliably
# survive PowerShell handing it to a native program. Fourth quoting failure in
# this project, at which point the answer stops being "quote it better" and
# becomes "send one word instead of a paragraph".
#
# WHY THERE IS NO `head -1` IN HERE.
#
# `head` reads one line and quits while `grep` is still writing, which with
# `pipefail` and `set -e` can kill the script without printing anything. It did
# not actually happen here, but it is a real trap and `sed -n 1p` avoids it by
# reading the whole input.
#
# WHY IT PRINTS A FINGERPRINT.
#
# The caller compares it against the copy that arrives on the other side. A
# backup nobody checked is a zero byte file waiting to be found during a
# rebuild, which is exactly what sat in the snapshots folder from 2026-09-15 to
# 2026-10-30 without anyone noticing.
#
# Deployed by Deploy-LabScripts in lab-mode.ps1. Edit it in the repository and
# redeploy; editing it on the node makes that copy drift away from git.
#
# Usage:  bash ~/bin/zp-etcd-backup.sh [name-prefix]
# Prints: <snapshot-name> <sha256>     on success, one line, nothing else
#         ERROR: ...                   on failure, to stderr

set -euo pipefail

# Say which line died rather than disappearing. Without this, `set -e` exits in
# silence and the caller has nothing to work with.
trap 'echo "ERROR: zp-etcd-backup.sh failed at line $LINENO" >&2' ERR

SNAPDIR=/var/lib/rancher/k3s/server/db/snapshots
NAME="${1:-zp-shutdown}"

if ! sudo -n /usr/local/bin/k3s etcd-snapshot save --name "$NAME" >/dev/null 2>&1; then
  echo "ERROR: snapshot failed." >&2
  echo "       Either k3s errored, or sudo wanted a password." >&2
  echo "       Check /etc/sudoers.d/zp-backup exists on this node, and that" >&2
  echo "       this is the control plane node rather than the worker." >&2
  exit 1
fi

# Newest snapshot that is NOT a .part file. A .part never finished, and copying
# a failed backup is worse than copying nothing, because it looks like success.
SNAP="$(sudo -n /usr/bin/ls -t "$SNAPDIR/" | grep -v '\.part$' | sed -n 1p)"

if [ -z "$SNAP" ]; then
  echo "ERROR: no completed snapshot found in $SNAPDIR" >&2
  exit 1
fi

# The snapshots folder is root only, so hand a copy to whoever called this.
sudo -n /usr/bin/cp "$SNAPDIR/$SNAP" "/tmp/$SNAP"
sudo -n /usr/bin/chown "$(id -u):$(id -g)" "/tmp/$SNAP"

if [ ! -s "/tmp/$SNAP" ]; then
  echo "ERROR: /tmp/$SNAP is empty" >&2
  exit 1
fi

echo "$SNAP $(sha256sum "/tmp/$SNAP" | cut -c1-64)"
