# ADR-0028: Backing up the cluster token, and keeping it away from the snapshots

Date: 2026-12-30

Status: accepted

## Context

The lab has taken verified etcd snapshots at every shutdown since 2026-10-30.
Each one is fingerprinted on the node, copied to the laptop, and fingerprinted
again, so a corrupt or truncated copy is deleted rather than kept. Seven of them
are retained at any time, outside the repository, because a snapshot contains
the certificate authority's private key and git keeps everything forever.

None of them could have been restored onto a rebuilt machine.

This came out of the first restore test, run on 2026-12-30. Before starting it,
the K3s documentation was read rather than recalled, and it states that the
server token at `/var/lib/rancher/k3s/server/token` encrypts confidential data
inside the datastore, and that if the token does not match, "the snapshot will
be unusable". Restoring onto a new host requires passing that value with
`--token`.

The backup script copies one file. The token is not in it.

The restore itself confirmed the mechanism rather than just the warning. During
the reset, k3s logged `Updating bootstrap data on disk from datastore`. The
cluster's certificate authority keys and tokens are held inside etcd, encrypted,
and written back out to disk on startup. A snapshot is not only a database of
objects, it is the thing that recreates the cluster's identity, and the token is
what opens it.

So the position on 2026-12-30 was seven verified backups, every one of them
restorable onto the machine that made it, and none of them restorable onto a
replacement. The replacement is the case the backups leave the node for.

Two further facts shaped the decision.

The first is that the restore test could not have found this. It restores onto
the machine that took the snapshot, where the token already sits. The test that
was cheap to set up was cheap because it skipped the part that is hard, and that
is the third time this pattern has appeared in this project.

The second is in `scripts/backup/zp-backup.sudoers`. The backup account is
permitted to copy a snapshot out of the snapshots directory and nowhere else,
and the file says why that is acceptable: an intruder in that account can take a
snapshot, "which is bad enough, but they are not root". That sentence depends
entirely on the snapshot being encrypted. Granting the same account permission
to copy the token would hand an intruder both halves, which together are the
certificate authority's private keys. They would no longer need root on the node
to control the cluster.

## Decision

The token is copied to the laptop once, by hand, at a terminal where a password
is typed, and stored at `C:\Users\3Jay\dev\_local-secrets\zp-cluster-token`,
which is a different location from the snapshots in `_lab-backups\etcd`.

Automation is permitted to verify that copy but not to obtain it. A new node
script, `scripts/backup/zp-token-check.sh`, returns the SHA-256 fingerprint of
the token and nothing else, under one new sudo rule naming one command and one
file with no wildcard:

```
justin ALL=(root) NOPASSWD: /usr/bin/sha256sum /var/lib/rancher/k3s/server/token
```

`Test-LabToken` in `lab-mode.ps1` compares that fingerprint against the stored
copy and warns loudly when the file is missing, unreadable or stale.
`Backup-LabEtcd` calls it at the end of every backup, so a shutdown that
produces a verified snapshot and a stale token reports failure rather than
success. The shutdown still proceeds, because refusing to power down a laptop
over a backup warning helps nobody.

The restore runbook at `docs/runbooks/restore-etcd.md` opens with the token
rather than mentioning it at the end.

## Alternatives rejected

**Copy the token with the snapshot, into the same folder.** The simplest option
and the one that makes restores easiest, since everything needed sits in one
place and nothing can be separated. Rejected because one folder would then be
the entire cluster. Convenience in a restore is worth less than the blast radius
of a single compromised directory, particularly when that directory is on a
laptop that travels.

**Add a `cp` rule for the token and automate the copy.** Rejected because it
reverses the reasoning already written into the sudoers file. The existing
permission is defensible precisely because what it exposes is encrypted. Adding
the key alongside it would have looked like diligence while making the account
equivalent to cluster administrator, which is the worst kind of change: a
security regression delivered as a fix.

**Copy the token by hand and check nothing.** The token has not changed since
September and will not change unless the cluster is rebuilt, so a stored copy
would almost always be correct. Rejected because "almost always" is discovered
during a rebuild, which is the one moment with no margin. The failure mode is
silent, and the whole point of the shutdown backup design is that silence is not
evidence.

**Encrypt the snapshots with a separate passphrase instead.** Rejected as
solving a different problem. The snapshot is already encrypted with the token.
Adding a second secret would add a second thing to lose without removing the
first.

## Consequences

Backups are now restorable onto a replacement machine, which they were not
before.

The restore runbook has two prerequisites instead of one, and losing the token
file turns every snapshot into an unopenable file. This is the cost of the
separation and it is accepted deliberately. It is mitigated by the fingerprint
check, which surfaces a missing token at every shutdown rather than during a
rebuild, and by the runbook opening with the token step.

The backup account on `zp-cp-1` gained one permission. It can ask for the
fingerprint of a long random string, which is not reversible and is worth
nothing to an intruder.

`Backup-LabEtcd` now returns false when the snapshot is good but the token is
not. Any future automation reading that return value will treat a half backup as
a failure, which is the intended meaning.

The claim this project can make about recovery changed. Before 2026-12-30 it was
"backups are taken and verified". It is now "backups are taken, verified, and
one has been restored, with evidence that it restored to a point in time rather
than restarting". The untested part is named rather than hidden: restoring onto
a rebuilt machine has not been done.

## Revisit when

The cluster is rebuilt, or any node is reinstalled, because the token changes
and the stored copy must be replaced. The fingerprint check will say so.

A second control plane node is added, because the restore procedure changes:
the other servers have their datastore directory deleted and rejoin.

The rebuild case is actually tested, at which point this record should be
updated with what it found, since the prediction here is untested.

The lab moves to managed Kubernetes, at which point the token stops existing.

## How this maps to the production architecture

On EKS none of this exists. AWS runs the control plane and its datastore across
three availability zones, and there is no etcd to snapshot, no member address to
get wrong, and no token to store. The failure this record is about cannot happen
because the thing that fails is not yours.

What survives the move is the shape of the mistake, and it survives intact.

Backups of cluster objects would be taken by a tool such as Velero writing to
S3, and application data by RDS snapshots. Both encrypt with KMS keys. A Velero
archive without its KMS key is exactly the file this record is about: verified,
checksummed, backed up to three availability zones, and unopenable. The same
holds for an encrypted RDS snapshot copied to a second account, which is a
documented way to lose data while believing it is safe.

The equivalent of the decision made here is separating the key from the data by
account and by IAM policy rather than by folder: the backup role may write
objects and may not read the key, and a restore requires a different identity
that can. The equivalent of `Test-LabToken` is a scheduled check that asserts the
key still exists, is enabled, and is reachable from the account that would need
it, rather than discovering during an incident that someone disabled it.

And the test problem survives too. Restoring an EKS backup into the cluster it
came from proves less than restoring it into an empty cluster in another
account, which is the only version that exercises the keys, the identities and
the permissions all at once. The convenient test is convenient because it skips
the hard part, in AWS exactly as here.
