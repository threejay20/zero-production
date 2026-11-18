# ADR-0009. Readiness probes and resource requests are mandatory, CPU limits are not set

**Status:** Accepted
**Decided:** 2026-09-07
**Related:** ADR-0006 (Kubernetes distribution), `docs/01-architecture/architecture-and-budget.md`

## Context

The cluster has a measured workload capacity of 2242 MB, split 1168 MB and 1074 MB across
two nodes. Nothing about that is generous, and every deployment decision has to respect it.

Two mechanisms decide whether that constraint is respected or merely hoped for.

**Resource requests are what the scheduler reserves.** A pod with no request is invisible
to the scheduler's arithmetic: it is placed as though it costs nothing, and the node is
oversubscribed with nothing reporting a problem. The failure arrives later as an
out-of-memory kill on a pod that did nothing wrong, **so the visible symptom and the actual
cause are in different places.**

**Readiness probes are what stop a broken version replacing a working one.** Demonstrated
rather than assumed. On 2026-09-07 a fault replaced the container command with one exiting
non-zero. One new pod entered CrashLoopBackOff, the rollout stalled at one of two replicas,
the original pods kept serving, and the service never went down. Default rolling update
settings on two replicas allow one extra pod and one unavailable, so the controller created
the new pod, never saw it become ready, and refused to remove a working one. **Stuck was
the safe state, and the readiness probe is what made stuck possible.**

## Decision

Every workload deployed to this cluster declares, without exception:

1. A **readiness probe**. HTTP where it serves HTTP, a command or TCP check otherwise.
2. A **memory request** and a **memory limit**.
3. A **CPU request**.

Every workload deliberately **omits a CPU limit**.

Figures go into `docs/01-architecture/architecture-and-budget.md` as estimates before
deployment and are replaced with measured values from `kubectl top pod` once the workload
has run under realistic load. Reference implementation: `kubernetes/web-deployment.yaml`.

### Why no CPU limit

CPU is **compressible**: a container that wants more than is available is slowed down.
Memory is **incompressible**: a container that wants more than is available is killed.
Different failure modes deserve different treatment.

A CPU limit is enforced by the Linux CFS quota, which allocates a slice of CPU time per
100 ms period. A container that exhausts its slice is **throttled**, frozen until the next
period. Under bursty load that produces latency spikes correlating with nothing visible in
application metrics, and it is one of the more commonly misdiagnosed performance problems
in Kubernetes. On a cluster where CPU has never been the binding constraint, a CPU limit
buys nothing and introduces a class of confusing failure.

A memory limit is mandatory for the opposite reason. Without it one leaking container can
consume a node's memory and take down every pod on it. **The limit converts a node-wide
outage into a single-pod restart**, which is strictly better.

**The counter-argument, recorded honestly.** Omitting CPU limits means a runaway container
can starve its neighbours. In a multi-tenant cluster, or one where CPU is genuinely
contended, limits are the right call and this decision would be wrong. It is right here
because this cluster has one tenant and CPU headroom, measured 2026-09-07 at 7 percent on
zp-cp-1 and 1 percent on zp-w-1.

## Alternatives rejected

| Option | Why not |
| --- | --- |
| Requests only, no limits | Better scheduling, no protection against a memory leak taking out a node. Rejected for memory, adopted for CPU |
| Limits only, no requests | The scheduler ignores limits when placing pods, so this gives the illusion of control while leaving placement unmanaged. The worst of the options |
| Limits equal to requests everywhere | Strongest eviction protection and the simplest model. Rejected because every pod would reserve its peak at all times, wasting capacity this cluster does not have |
| Liveness probes as well | Deferred rather than rejected. A liveness probe restarts a container that is running but wedged, which is a real and different failure, and it is also the probe most likely to cause an outage when misconfigured, because a slow dependency can trigger a restart loop. It needs its own decision |
| A LimitRange to enforce defaults per namespace | The correct long-term mechanism and it will be adopted. Rejected as the starting point because a default that applies silently hides the reason the number was chosen |

## Consequences

**The scheduler's arithmetic matches reality**, so the budget document describes what is
actually reserved rather than what somebody intended. Capacity exhaustion presents as a pod
stuck in `Pending` with a clear scheduling message, which is diagnosable, rather than as a
random out-of-memory kill, which is not.

**Broken deployments stall instead of rolling out.** Demonstrated, not assumed.

**Declaring resources is also a statement about what gets sacrificed first.** A memory
request and limit place a workload in the **Burstable** quality class, or **Guaranteed**
where they are equal. Under node memory pressure the kubelet evicts BestEffort first, then
Burstable pods exceeding their requests, then Guaranteed. That ordering should be
deliberate.

**More work per manifest, and the first numbers are always guesses.** Too high wastes
capacity the cluster does not have; too low invites eviction. Both are corrected by
measurement, so every workload carries a follow-up obligation.

**Readiness probes have their own failure mode.** A probe that is too aggressive, or that
checks a dependency rather than the workload, can mark a healthy pod unready and cause an
outage by itself. Probe configuration is a design decision, not boilerplate.

**A readiness probe answers "is this component working", not "can a user complete a
request".** On 2026-09-07 a NetworkPolicy denied all ingress to the `web` pods. Both stayed
`1/1 Running` and `Ready` throughout and the service was unreachable. **Every health signal
was green while the service was down.** Probes are necessary and not sufficient, and
closing that gap needs black-box checks over the real request path.

## How this maps to the production architecture

Identically. Requests, limits, quality classes, probes and eviction ordering are the same
on EKS.

What changes is the consequence of getting it wrong. Here, requests set too low mean a node
quietly over-committed. On EKS the Cluster Autoscaler responds to unschedulable pods by
launching an instance, so requests set too **high** arrive as a bill rather than an outage,
and they are one of the most common sources of unnecessary EKS spend. **This is the rare
case where the homelab constraint is stricter than production.**

## Revisit when

The cluster gains a second tenant or workload class, at which point CPU limits stop being
optional.

CPU becomes a contended resource, which it currently is not.

A LimitRange is introduced, which changes enforcement from convention to policy.

Liveness probes are introduced, which needs its own record.
