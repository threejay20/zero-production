# Runbook: restore the cluster from an etcd snapshot

Status: tested 2026-12-30 on zp-cp-1, restoring onto the machine that took the
snapshot. The rebuild case, restoring onto a freshly built machine, has not been
tested. See "What this runbook does not cover".

Estimated recovery time with this runbook in hand: about five minutes, not yet timed.
Measured recovery time without it, on the same cluster, the same day, by the
person who built it: thirty-one and a half minutes, of which roughly ninety
seconds was the restore and the rest was finding out that the published
procedure is incomplete for this cluster.

---

## When to use this

Use it when the cluster's state is wrong and no smaller action will fix it.
Examples: etcd will not start, the datastore is corrupt, or a destructive change
was applied and cannot be undone object by object.

Do not use it to recover something that lives in git. Argo CD recreates anything
under `kubernetes/` on its own within seconds. Restoring a snapshot to get a
deleted Deployment back is using a sledgehammer where `git revert` would do.

What a snapshot actually protects, in a cluster running GitOps, is everything
git does not contain: the certificate authority, the node tokens, secrets
generated inside the cluster, objects written by controllers rather than by a
person, and anything holding data.

---

## Before you start

**1. Confirm you have a token.** The snapshot is encrypted and the server token
is the key. A snapshot without its matching token will not restore onto any
machine other than the one that made it. On this laptop the token lives at:

```
C:\Users\3Jay\dev\_local-secrets\zp-cluster-token
```

It is kept deliberately apart from the snapshots in `_lab-backups\etcd`, so that
reaching one folder is not enough to own the cluster. With the lab running,
confirm the copy still matches the node:

```
. .\lab-mode.ps1
Test-LabToken
```

**2. Choose the snapshot.** On the laptop:

```
Get-LabBackups
```

On the node, the originals live in `/var/lib/rancher/k3s/server/db/snapshots/`.
A restore reads the copy on the node, so if you are restoring a snapshot that
exists only on the laptop, copy it back to that directory first.

**3. Take a machine level snapshot if you have the option.** In this lab that
means VirtualBox, with both machines powered off so the operation writes almost
nothing:

```
Stop-LabMode
& 'C:\Program Files\Oracle\VirtualBox\VBoxManage.exe' snapshot zp-cp-1 take before-restore --description 'Safety net'
& 'C:\Program Files\Oracle\VirtualBox\VBoxManage.exe' snapshot zp-w-1 take before-restore --description 'Safety net'
Start-LabMode
```

Taking these while the machines are running forces several gigabytes of memory
to disk at once, and heavy disk contention has already taken this control plane
down once, on 2026-09-15. Power off first.

This step is a convenience of running on one laptop. It is not part of the
procedure and would not exist in a real environment. Delete both snapshots when
the work is finished, or every disk write afterwards goes through an extra
layer.

**4. Note the time.** Recovery time is measured from when you start, not from
when the command succeeds.

---

## The procedure

### Step 1. Read the service's own flags

**Do not skip this.** It is the step whose absence cost half an hour.

```
ssh -t zp-cp-1 'sudo systemctl cat k3s --no-pager'
```

The published K3s restore command is written for a generic cluster. This one is
not generic. Any command that starts the server by hand must carry the same
flags the service carries, or it starts a different cluster that happens to
share a disk.

As of 2026-12-30 the flags are:

```
--cluster-init
--node-ip=192.168.56.11
--advertise-address=192.168.56.11
--tls-san=192.168.56.11
--flannel-iface=enp0s8
--disable=traefik
--disable=servicelb
```

The two that matter most are `--node-ip` and `--advertise-address`. Without
them, k3s looks at the machine, finds the interface holding the default route,
which here is the VirtualBox NAT adapter, and writes `10.0.2.15` into the
restored database as the identity of the etcd member. Every machine in VirtualBox
has that same address, so it is useless for cluster traffic. The service then
starts with the correct flags, reads a member address that is not its own, and
refuses:

```
Failed to test etcd connection: this server is not a member of the etcd cluster.
Found [zp-cp-1-...=https://10.0.2.15:2380], expect: zp-cp-1-...=https://192.168.56.11:2380
```

It retries that every five seconds, forever, and `TimeoutStartSec=0` means
systemd never gives up either. A broken start and a slow start look identical
from the outside, indefinitely.

### Step 2. Stop k3s and every container, on both machines

```
ssh -t zp-w-1 'sudo /usr/local/bin/k3s-killall.sh'
ssh -t zp-cp-1 'sudo /usr/local/bin/k3s-killall.sh'
```

`k3s-killall.sh` rather than `systemctl stop`, because the unit file sets
`KillMode=process`. Stopping the service stops k3s and leaves every container
running. Verified on 2026-12-30: pods on `zp-cp-1` survived a service stop and
were still running twenty-five minutes later. Skip this step and you will have
the old workloads running against a restored database.

From here the cluster is down and `kubectl` will fail. That is expected.

### Step 3. Clear the reset marker if one is present

A completed reset writes a marker that blocks a second reset. It is removed by a
successful normal start, so it will still be there if a previous attempt failed.

```
ssh -t zp-cp-1 'sudo ls -l /var/lib/rancher/k3s/server/db/reset-flag'
ssh -t zp-cp-1 'sudo rm -f /var/lib/rancher/k3s/server/db/reset-flag'
```

### Step 4. Run the reset and restore

One line, with the snapshot name and the flags from step 1.

```
ssh -t zp-cp-1 'sudo /usr/local/bin/k3s server --cluster-reset --cluster-reset-restore-path=/var/lib/rancher/k3s/server/db/snapshots/SNAPSHOT-NAME --cluster-init --node-ip=192.168.56.11 --advertise-address=192.168.56.11 --tls-san=192.168.56.11 --flannel-iface=enp0s8 --disable=traefik --disable=servicelb'
```

Restoring onto a machine that is not the one that took the snapshot needs
`--token` as well, carrying the value from `_local-secrets\zp-cluster-token`.

Nothing is deleted by this command. Check for these three lines in the output:

```
Pre-restore etcd database moved to /var/lib/rancher/k3s/server/db/etcd-old-<timestamp>
Cluster reset: backing up certificates directory to /var/lib/rancher/k3s/server/tls-<timestamp>
"added-peer-peer-urls":["https://192.168.56.11:2380"]
```

The third is the one that proves step 1 worked. If it reads `10.0.2.15`, stop,
because the service will not start and repeating this with the right flags is
cheaper than diagnosing it afterwards.

It ends by shutting itself down with this, at error level:

```
ERRO Shutdown request received: "Managed etcd cluster membership has been reset,
restart without --cluster-reset flag now."
```

That is the success message. K3s delivers it through its shutdown path, which
logs at error level whatever the reason.

### Step 5. Start the control plane

```
ssh -t zp-cp-1 'sudo systemctl start k3s'
```

This blocks until k3s reports itself ready, which took a little over a minute.
Because of `TimeoutStartSec=0` it will block forever on failure too, so if
nothing has happened after about five minutes, check the journal from a second
window:

```
ssh -t zp-cp-1 'sudo journalctl -u k3s -n 20 --no-pager'
```

New lines appearing means progress. The same message repeating on a cycle means
it is stuck, and the message itself will say why.

### Step 6. Start the worker

```
ssh -t zp-w-1 'sudo systemctl start k3s-agent'
```

The agent needs starting because killall stopped it, but it needs nothing else.
It is not an etcd member, it holds no copy of the database and casts no vote, so
the membership reset has nothing to say about it. It authenticates with a token
and trusts a certificate authority, both of which came back out of the snapshot
unchanged.

### Step 7. Verify

```
Get-Date -Format HH:mm:ss
kubectl get nodes
kubectl get pods -A
```

Both nodes Ready and every pod Running or Completed.

---

## Proving the restore actually restored

A cluster that came back is not evidence. A cluster that ignored the snapshot
and simply restarted looks identical.

Place two markers around the snapshot. Create the first, take the snapshot,
create the second, then restore.

```
kubectl create configmap restore-marker-before --from-literal=note=existed-before-the-snapshot
ssh zp-cp-1 'bash ~/bin/zp-etcd-backup.sh restore-test'
kubectl create configmap restore-marker-after --from-literal=note=created-after-the-snapshot
```

Afterwards, `restore-marker-before` present and `restore-marker-after` gone is
the only outcome that proves a point in time restore. Both present means nothing
was restored. Neither present means the cluster was started empty, which is not
a restore.

The marker created after the snapshot is the one carrying the evidence. Its
absence is the proof. A single marker placed beforehand would be present either
way and would prove nothing.

Use plain `kubectl create` for these, never files under `kubernetes/`. Argo CD
would recreate a missing marker within seconds, hiding a successful restore, and
would equally create a marker that a failed restore never brought back. A
reconciliation controller can fake either answer.

A second piece of evidence comes free. Restored objects carry their original
creation timestamps, so `kubectl get configmap` shows the surviving marker with
the age it had before the restore rather than a few seconds.

---

## Afterwards

Remove the markers:

```
kubectl delete configmap restore-marker-before restore-marker-after --ignore-not-found
```

Delete the VirtualBox snapshots from the preparation step.

The node keeps `etcd-old-<timestamp>` and `tls-<timestamp>` directories from
every reset. They are the only copy of the state the restore replaced, so keep
them until the cluster has been confirmed healthy, then remove them, because
each etcd copy is roughly the size of the database.

---

## What this runbook does not cover

**Restoring onto a rebuilt machine.** This has never been done. It is the
situation the off machine backups exist for, and it is the one the easy test
cannot reach, because the easy test restores onto the machine that already holds
the token. It additionally requires `--token`, and the K3s documentation warns
that node objects inside the snapshot will describe machines that no longer
exist and have to be deleted by hand afterwards.

**Multiple control plane nodes.** With one server there is nothing to rejoin.
With several, the other servers have their `server/db` directory deleted and
then rejoin the restored one.

**Recovery point.** Backups are taken at shutdown, so the recovery point is the
last time the lab was switched off. Anything done during a session that ends in
a disaster rather than a shutdown is gone. That is a deliberate trade, made
because the twelve hourly timer it replaced produced four usable backups in
seven weeks and killed the control plane once.

---

## How this maps to the production architecture

On EKS the control plane and its datastore are run by AWS across three
availability zones, and none of the steps above exist. There is no etcd to
snapshot, no member address to get wrong, and no token to keep.

What replaces this runbook is a restore procedure for the things EKS does not
hold: the cluster's own objects, through a backup tool such as Velero writing to
S3, and application data, through RDS snapshots and point in time recovery.
The shape of the problem survives the move. Something has to be backed up,
something has to prove the backup is usable, and the proof has to involve a
marker that distinguishes a restore from a restart.

The part that disappears entirely is the single point of failure. One laptop
running one control plane node is one machine away from total loss, and no
amount of snapshotting changes that. Three managed control plane nodes in three
availability zones is a different kind of guarantee, and the difference is
physical rather than procedural.
