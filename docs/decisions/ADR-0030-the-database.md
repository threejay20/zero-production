# ADR-0030: Running PostgreSQL in the pre-production cluster

Date: 2026-12-31

Status: accepted

## Context

ShiftPilot needs a database. Nothing else can proceed without one: the API has
nothing to serve, the migration job has nothing to run against, and the worker
has no rows to update.

In the production design this is RDS (ADR-0021): managed by AWS, in its own
walled-off subnets, pinned to PostgreSQL 18.3, with a second copy in another
availability zone and 35 days of recoverable history. None of that is available
on one laptop, so the pre-production cluster needs something that behaves enough
like it to be worth testing against.

The constraint is memory. Measured on the day: 1,713 MB available across two
nodes, with roughly 650 MB of other ShiftPilot components still to come.

## Decision

**CloudNativePG, version 1.31.0.** Not 1.30, which is what a search will offer:
1.31 lists Kubernetes 1.37, 1.36 and 1.35 as supported, and this cluster is K3s
v1.36.4. The 1.30 line does not include 1.36, so it would have been an
unsupported combination from the first day.

**The operator manifest is committed to the repository**, unchanged, at
`platform/cloudnative-pg/operator.yaml`, with its source URL and SHA-256
recorded beside it. A `kubectl apply` of a remote URL is neither recorded nor
stable; committing the file pins it by content.

**It has its own Argo CD Application with server-side apply.** Two of its custom
resource definitions are 750,881 and 524,329 bytes, and ordinary apply records
the whole object in an annotation capped at 262,144 bytes. Putting it under
`kubernetes/` would have failed on every sync, and the fix would have changed
how every other object in the repository is applied as a side effect of
installing a database.

**PostgreSQL 18.7, named by both tag and digest**, using the `minimal` flavour.
Major 18 to match production. Both, because the operator's validating webhook
refuses a digest on its own: it reads the tag to know which version it is
running and therefore whether a change is a minor upgrade it can roll out or a
major one a person must plan.

**One instance.** A second costs roughly another 256 MB and buys a failover that
can be demonstrated. It is deferred until every other component is deployed and
the numbers are measured rather than estimated.

**Placed on the worker, not the control plane.** The first deployment landed on
`zp-cp-1`, which runs the API server, scheduler, controller manager and etcd as
one process on one disk, and where etcd already lost its leases once through
disk contention and took the control plane with it. The Cluster now carries
`affinity.nodeSelector: workload=general`, the same label Prometheus and
Alertmanager already use.

**Its namespace enforces the restricted pod security standard**, raised from
baseline only after a server-side dry run confirmed every pod in it already
complied.

**kube-prometheus-stack now accepts every PodMonitor**, via
`podMonitorSelectorNilUsesHelmValues: false`, rather than only those labelled
`release=kps`.

## Alternatives rejected

**A plain StatefulSet written by hand.** Around 150 MB rather than 356, with
nothing between the engineer and the cause when something breaks. Rejected
because backups, restores and failover would all have to be built, and the
disaster recovery work later in this project would have no subject.

**PostgreSQL installed on a node, outside Kubernetes.** The lightest option, and
structurally the closest to RDS, which also sits outside the cluster. Rejected
because it is managed by hand rather than by manifests, which undoes the
standing rule that nothing is typed into a node without being captured in the
repository.

**The operator's Helm chart, managed by Terraform**, which is how every other
platform component here has been installed since ADR-0017. Rejected because the
documentation does not publish a Helm repository address, and an address guessed
from a naming convention is exactly the supply chain assumption this project
exists to avoid. Vendoring the release manifest pins it by content, which is
stronger than pinning a chart version anyway.

**Two instances from the start.** Rejected in favour of measuring first, which
turned out to matter: the real cost was roughly double the declared requests.

**The image by digest alone**, which the image project's own documentation
recommends. Rejected by the operator itself, at admission.

**Leaving the database on the control plane node and writing it down.** Rejected
because `local-path` binds a volume to the first node that uses it and cannot
move it afterwards, so the cheap moment to fix it was while the database was
still empty, and that moment lasts about ten minutes.

## Consequences

**Memory costs roughly double the declared requests, and the difference is in
the control plane.** Measured across the session: 1,713 MB available before,
1,067 MB after, for an operator requesting 100 MB and a database requesting 256.
On K3s the API server, scheduler, controller manager and etcd are one process,
and the custom resource definitions, the extra objects and the watch traffic all
land there. That process is not a pod and does not appear in `kubectl top`, so
the cost is invisible to the obvious tool. Any future estimate built from pod
requests alone will be wrong in the same direction.

**An install burst is not a running cost.** Immediately after installing the
operator, available memory had dropped by 563 MB. Restarting K3s returned 489 MB
of it. A capacity decision made during an install is made on the worst number
that will ever be seen, and in this case it would have led to cutting Grafana to
pay for a cost that mostly evaporated.

**The operator failed its own startup probe on first install.** Exit code 143,
which is SIGTERM, after six failures of a probe allowing thirty seconds. The
webhook server was not listening yet, because the API server was busy ingesting
the eleven custom resource definitions the same manifest had just installed. The
operator's own installation created the load that killed its first start. It
recovered on the second attempt. Not patched, because patching the upstream
manifest costs the property that makes vendoring worthwhile.

**The database cannot be drained off its node.** CloudNativePG creates a
PodDisruptionBudget with `minAvailable: 1`, and at one instance that leaves zero
allowed disruptions. This is the same failure measured in ADR-0026, arriving by
default from somebody else's software. Node maintenance currently requires
deleting the budget, adding the second instance, or draining with eviction
disabled, which for a database means killing it rather than asking it to leave.

**A certificate authority, a server certificate and client certificates for
replication all appeared without being asked for.** Connections to the database
are encrypted and replication is mutually authenticated. The equivalent for the
web side took most of a session to build with cert-manager.

**The database publishes metrics that were being silently discarded.** The
operator creates a PodMonitor without the `release=kps` label, and Prometheus
only selected labelled ones. Everything was green and the data did not exist,
which is the quietest way monitoring fails. Widening the selector fixes the
class rather than the instance, at the cost of Prometheus now collecting from
anything that publishes a PodMonitor.

**Credentials exist that no person has ever handled.** The operator generates the
application password into a secret. There is nothing to seal, nothing to commit
and nothing to rotate by hand. Note the name collision: a sealed secret called
`shiftpilot-db` already exists in the `default` namespace from the secrets work
in November and is unrelated.

## Revisit when

Every other component is deployed and measured, at which point the second
instance is added if the real numbers leave room, which also resolves the
disruption budget problem and makes failover demonstrable.

Backups are needed, because scheduled backups to object storage require the
Barman Cloud plugin as a separate component with its own cost, and MinIO has to
exist first.

A second worker node is added, because the node selector will then place the
database on either and the choice becomes a real one.

The production RDS version is reviewed. It is pinned to 18.3 while the
pre-production cluster runs 18.7, and minor PostgreSQL releases are bug and
security fixes. Production being four releases behind its own test environment
is the wrong way round.

## How this maps to the production architecture

Almost none of this exists on AWS, and that is the point of the comparison.

RDS has no operator to install, no custom resource definitions for the API
server to hold, no pod disruption budget, no node to choose and no volume pinned
to a machine. Backups, point-in-time recovery, minor version upgrades and
failover across availability zones are the service rather than things running
inside the cluster at the cluster's expense. The 646 MB measured here buys, in
production, nothing that RDS does not already provide.

What survives the move is the thinking rather than the machinery. The connection
ceiling still has to be reasoned about, because RDS sizes `max_connections` from
the instance class and a pool per replica still multiplies. The version still
has to match between environments. Where the database sits relative to
everything else still matters, and the lab version of "not on the same disk as
etcd" is the production version of "in its own subnets with its own security
group".

The honest summary is that running a database on Kubernetes is defensible when
you need declarative management of many databases, and that for one database
behind one application, a managed service is cheaper in every sense including
the ones that do not appear on an invoice.
