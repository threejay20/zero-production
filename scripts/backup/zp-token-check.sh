#!/usr/bin/env bash
#
# Print the fingerprint of this cluster's server token, and nothing else.
#
# WHY THIS EXISTS.
#
# An etcd snapshot is not self contained. The cluster's certificate authority
# keys and its internal bootstrap data live inside the snapshot encrypted, and
# the key that unlocks them is the server token at
# /var/lib/rancher/k3s/server/token. The K3s documentation is blunt about it: if
# the token does not match, the snapshot is unusable.
#
# Found on 2026-12-30. Seven verified snapshots sat on the laptop and not one of
# them had a token beside it. Every one of them would have restored onto zp-cp-1,
# where the token already is. None of them would have restored onto a rebuilt
# machine, which is the only situation the backups exist for.
#
# WHY IT PRINTS A FINGERPRINT RATHER THAN THE TOKEN.
#
# The rules in /etc/sudoers.d/zp-backup already let this account copy a snapshot
# off the node. A snapshot on its own is encrypted and close to worthless, which
# is what made that permission acceptable. Adding a rule that also copied the
# token would hand anyone who reached this account both halves, and both halves
# together are the cluster's certificate authority. They would not need to be
# root on this machine to own the cluster.
#
# So the token is copied to the laptop once, by hand, with a password typed at a
# real terminal, and it is kept somewhere other than the snapshots. This script
# cannot copy it. The sudo rule permits exactly one command, sha256sum, on
# exactly one file. A fingerprint of a long random string is worth nothing to an
# attacker, and it is enough for the laptop to notice that its stored copy has
# gone stale.
#
# WHY sudo -n.
#
# Same reason as zp-etcd-backup.sh. There is no terminal in an ssh command, so a
# missing permission makes sudo wait forever for a password nobody will type.
# Failing fast and loudly beats hanging quietly.
#
# Deployed by Deploy-LabScripts in lab-mode.ps1. Edit it in the repository and
# redeploy. Editing it on the node makes that copy drift away from git.
#
# Usage:  bash ~/bin/zp-token-check.sh
# Prints: <sha256>     on success, one line, nothing else
#         ERROR: ...   on failure, to stderr

set -euo pipefail

trap 'echo "ERROR: zp-token-check.sh failed at line $LINENO" >&2' ERR

TOKEN=/var/lib/rancher/k3s/server/token

if ! OUT="$(sudo -n /usr/bin/sha256sum /var/lib/rancher/k3s/server/token 2>/dev/null)"; then
  echo "ERROR: could not fingerprint $TOKEN." >&2
  echo "       Either the file is missing, or sudo wanted a password." >&2
  echo "       Check /etc/sudoers.d/zp-backup exists on this node and contains" >&2
  echo "       the sha256sum line, and that this is the control plane node" >&2
  echo "       rather than the worker." >&2
  exit 1
fi

# sha256sum prints the fingerprint, two spaces, then the filename. Only the
# first field is wanted, and cut avoids the pipe-into-head trap described in
# zp-etcd-backup.sh.
echo "$OUT" | cut -c1-64
