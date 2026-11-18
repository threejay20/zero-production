# ADR-0015. Metrics with Prometheus and Grafana

**Status:** Accepted
**Decided:** 2026-09-15
**Related:** ADR-0006 (K3s differences), ADR-0009 (resource requests), ADR-0013 (GitOps), ADR-0014 (sealed secrets)
**See also:** `docs/postmortems/2026-09-15-control-plane-restart.md`

## Context

Three questions about the cluster. Only the first had an answer.

1. Is it healthy right now? Yes, by looking.
2. Was it healthy at 03:00? Nothing recorded.
3. What changed before it broke? Nothing recorded.

Monitoring is what gives the second and third an answer. Dashboards are only how the
recording is read.

**Metrics and logs are different and were deliberately separated.** Metrics are numbers
sampled repeatedly: cheap to store, good for trends and alerts, useless for explaining one
specific request. Logs are lines of text: expensive, and the only thing that explains a
single failure. This decision covers metrics only.

## Decision

**kube-prometheus-stack**, chart 91.4.0, Prometheus Operator v0.94.0, in a `monitoring`
namespace. Values in `helm/kube-prometheus-stack/values.yaml`. Seven pods: Prometheus,
Grafana, Alertmanager, the Operator, kube-state-metrics, and node-exporter on each node.

### Four monitors disabled because of K3s

`kubeControllerManager`, `kubeScheduler`, `kubeProxy` and `kubeEtcd` are off.

The chart assumes a standard cluster where those run as separate processes with their own
metrics endpoints. **K3s runs them inside a single binary**, so the endpoints do not exist.
Left enabled they produce four permanently failing scrape targets and a wall of false
alerts from the first minute, **which is the fastest way to train a team to ignore
alerts.**

Second time a K3s difference has required specific handling, after the NetworkPolicy
reject-versus-drop behaviour. ADR-0006 predicted they would keep appearing.

### Retention and sampling

**2 days at 60 second sampling**, against defaults of 10 days at 30 seconds.

Retention is the main lever on what a metrics system costs and the effect is roughly
linear. Measured 2026-09-15: about 31 MB in the first 40 minutes, extrapolating to roughly
1.1 GB per day, so two days lands near 2.2 GB.

### Storage

A `PersistentVolumeClaim` of 4Gi on the `local-path` storage class. Without it, metrics
live inside the pod and every restart loses all history, which defeats the purpose of
collecting them. Proven during this work: the claim survived a full `helm uninstall` and
reinstall and Prometheus returned to the same data.

Three properties of this storage class were read off `kubectl get storageclass` and
accepted deliberately:

| Property | Value | What it means |
| --- | --- | --- |
| Binding mode | `WaitForFirstConsumer` | The disk is created where the pod is scheduled and **tied to that node forever**. If zp-w-1 is lost, the data is lost |
| Reclaim policy | `Delete` | Deleting the claim deletes the data. No recycle bin |
| Volume expansion | `false` | **The size cannot be increased later.** 4Gi against a measured 2.2 GB need precisely because there is no second chance |

The volume is a directory on one machine, not replicated and not backed up.

### Placement

Prometheus, Grafana and Alertmanager are pinned to zp-w-1 with `nodeSelector:
{workload: general}`, using the label applied when K3s was installed three weeks earlier
and unused until now.

zp-cp-1 had 652 MB free when this was planned and Prometheus alone wants 425 MB with
overhead. Letting the scheduler choose risked putting the heaviest workload on the node
that also runs etcd and the API server.

node-exporter is a DaemonSet with no selector, because machine metrics are only useful if
every machine reports.

### Credentials

Grafana's admin password comes from a **sealed secret** delivered by Argo CD. Generated at
random, never displayed, never written to disk in plaintext. First use of ADR-0014's
mechanism for something actually needed.

## Alternatives rejected

| Option | Why not |
| --- | --- |
| Prometheus and Grafana installed separately | Fewer moving parts and no Operator. Rejected because the Operator's `ServiceMonitor` objects are how real clusters configure scraping, and hand-editing Prometheus configuration is the approach being retired |
| VictoriaMetrics | Materially lighter and Prometheus-compatible, which matters on a memory-constrained cluster. Rejected because Prometheus is what the ecosystem and the documentation assume. Worth revisiting if memory becomes binding again |
| Grafana Cloud or any hosted service | Removes the memory problem entirely and would work. Rejected because this platform is run here rather than rented, and it would move cluster data off the machine |
| Metrics only, no Grafana | Would save 381 MB, the single largest component. Rejected because being unable to see the data makes it very unlikely anyone looks at it |
| Longer retention | Better for slow-moving problems. Rejected on memory and disk, and revisitable by changing one line |

## Consequences

**The cluster has a memory.** Questions two and three now have answers for the last two
days.

**It found a real defect within five minutes of starting.** `up == 0` reported the
node-exporter on zp-cp-1 as unreachable. Cause: node-exporter listens on the host on port
9100, the nodes run a default-deny firewall, and 9100 was never opened. This had been true
since node-exporter started and nothing else would ever have reported it. Fixed on both
nodes, not just the failing one, because zp-w-1 worked only by the accident of Prometheus
being scheduled there.

Same class of problem as the MetalLB memberlist port: **a default-deny firewall means
every new component that listens on the host needs a rule, and the symptom is one quiet
number being zero.**

**Prometheus pulls rather than being pushed to**, so a target that disappears is
immediately visible as a failed scrape. A push-based system cannot easily distinguish
"healthy and quiet" from "dead".

**This would not have caught the outage of 7 September.** Both web pods reported `1/1
Running` and `Ready` while the service was completely unreachable behind a NetworkPolicy.
Everything this stack collects is gathered from inside the cluster and would have been
equally green. **Monitoring components tells you about components, not about whether a user
can do anything.**

**No alerting is configured.** Alertmanager is running with nothing to send and nowhere to
send it. Collected metrics nobody is watching are only marginally better than no metrics,
because they still require somebody to think to look.

**Two days of retention is short.** A problem noticed on Monday that began the previous
Thursday cannot be investigated. Traded against memory, and a real loss.

**Grafana was the worst estimate in the project so far.** Budgeted at 128 MB, measured at
**381 MB**, three times over. It runs three containers rather than one: Grafana plus two
sidecars that load dashboards and datasources. The estimate counted only the first.

**Grafana has no storage.** Chart dashboards are recreated on each start; anything drawn by
hand in the interface is lost on restart. Accepted, and the reason dashboards belong in git
as code rather than as clicks.

**The install caused an outage.** See the postmortem. The burst of writes made etcd slow
enough that the controller manager missed a lease renewal and K3s exited by design. On a
single-server control plane that is an outage rather than a failover.

**The host is now below its own safety margin.** After growing both nodes to 2560 MB the
laptop reported 1.38 GB available against a stated rule of 1.5 GB. Recorded in the budget
rather than quietly adjusted.

| Component | Estimated | Measured 2026-09-15 |
| --- | --- | --- |
| Grafana | 128 MB | **381 MB** |
| Prometheus | 350 MB | **356 MB** |
| kube-state-metrics | not separately budgeted | 59 MB |
| Alertmanager | 60 MB | 37 MB |
| Operator | not separately budgeted | 20 MB |
| node-exporter, per node | not separately budgeted | 15 to 17 MB |
| **Total** | 740 MB | **~885 MB** |

Reasonable in aggregate, badly wrong in distribution.

## How this maps to the production architecture

The stack is identical on EKS and this is the common way to run it.

What changes is underneath. Storage becomes an EBS volume through the CSI driver, which is
replicated within an Availability Zone, can be snapshotted, and **can be expanded**,
removing all three constraints accepted here. Amazon Managed Service for Prometheus removes
the memory problem and the retention trade entirely, at a price per sample. CloudWatch
Container Insights is the fully managed alternative that costs more and integrates better.

The `up == 0` failure appears on EKS as a security group rule nobody added, with the same
symptom.

## Revisit when

**Black-box probing is added**, which closes the gap this decision explicitly does not. The
acceptance test for it is that `fault-01` triggers an alert.

**Alerting is configured.** Alertmanager is installed and idle, so this is a system that
records and does not tell anyone.

Memory becomes binding again. Grafana at 381 MB and Prometheus at 356 MB are the two
largest components in the cluster, and VictoriaMetrics is the lever.

Retention needs to be longer, which is one line and more disk.

The 4Gi volume approaches full, which cannot be expanded and would require recreating it.
At 1.1 GB per day with 2 day retention there is margin, but a change in scrape interval or
target count moves that quickly.
