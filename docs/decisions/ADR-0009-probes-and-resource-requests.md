# ADR-0009. Readiness probes and resource requests are mandatory; CPU limits are not set

**Status:** Accepted
**Decided:** 2026-09-07
**Related:** ADR-0006 (Kubernetes distribution), `docs/01-architecture/architecture-and-budget.md`

## In plain language

This sets two rules that every piece of software deployed here must follow.

**Say how much memory you need.** Kubernetes decides which machine to put something on
by adding up what everything has asked for. Anything that asks for nothing is counted
as free, the machine quietly ends up overloaded, and something gets killed later on a
machine that looked fine.

**Provide a way to say whether you are ready.** Kubernetes checks this before sending
any traffic, and before replacing a working copy with a new one. It is what stops a
broken update from taking a service down, which was demonstrated rather than assumed.

One choice in here is argued rather than stated. Memory gets an upper limit, because a
program that leaks memory would otherwise take the whole machine down. Processor time
deliberately gets no upper limit, because that limit is enforced by freezing the
program in short bursts, which produces slowness nobody can trace.

## Context

The cluster has a measured workload capacity of 2242 MB, split across two nodes as
1168 MB and 1074 MB. Nothing about that is generous, and it is the constraint that
every deployment decision has to respect.

Two Kubernetes mechanisms decide whether that constraint is respected or merely hoped
for.

**Resource requests** are what the scheduler reserves. A pod with no request is
invisible to the scheduler's arithmetic: it is placed as though it costs nothing, and
the node is oversubscribed without anything reporting a problem. The failure arrives
later, as an OOMKill on a pod that did nothing wrong, at which point the visible
symptom and the actual cause are in different places.

**Readiness probes** are what stop a broken version from replacing a working one. This
was demonstrated rather than assumed. On 2026-09-07 a fault was injected that replaced
the container command with one exiting non-zero. The result: one new pod entered
CrashLoopBackOff, the rollout stalled at one of two replicas, the original pods kept
serving, and the service never went down. The Deployment's default rolling update
settings on two replicas allow one extra pod and one unavailable pod, so the
controller created the new pod, never saw it become ready, and refused to remove a
working one. **Stuck was the safe state, and the readiness probe is what made stuck
possible.**

## Decision

Every workload deployed to this cluster declares, without exception:

1. A **readiness probe**. HTTP where the workload serves HTTP, a command or TCP check
   otherwise. No workload ships without one.
2. A **memory request** and a **memory limit**.
3. A **CPU request**.

Every workload deliberately **omits a CPU limit**.

Figures go into `docs/01-architecture/architecture-and-budget.md` before deployment, as
estimates, and are replaced with measured values from `kubectl top pod` once the
workload has run under realistic load.

The reference implementation is `kubernetes/web-deployment.yaml`.

## Rationale for the CPU limit omission

This is the part of the decision that is arguable, so the reasoning is recorded rather
than assumed.

CPU is **compressible**: a container that wants more CPU than is available is slowed
down, not killed. Memory is **incompressible**: a container that wants more memory than
is available is killed. Those are different failure modes and they deserve different
treatment.

A CPU limit is enforced by the Linux CFS quota mechanism, which allocates a slice of
CPU time per 100 ms period. When a container exhausts its slice it is **throttled**:
frozen until the next period begins. Under bursty load this produces latency spikes
that do not correlate with anything visible in application metrics, and it is one of
the more commonly misdiagnosed performance problems in Kubernetes. On a two-node
cluster whose CPU has never been the binding constraint, a CPU limit buys nothing and
introduces a class of confusing failure.

A memory limit is different, and is mandatory. Without it, one leaking container can
consume a node's memory and take down every pod on it. The limit converts a node-wide
outage into a single-pod restart, which is a strictly better failure.

**The counter-argument, recorded honestly.** Omitting CPU limits means a runaway
container can starve its neighbours of CPU. In a multi-tenant cluster, or one where
CPU is genuinely contended, limits are the right call and this decision would be
wrong. It is right here because this cluster has one tenant and CPU headroom, and it
should be revisited the moment either of those stops being true.

## Consequences

**Positive.** The scheduler's arithmetic matches reality, so the budget document
describes what is actually reserved rather than what somebody intended. Capacity
exhaustion presents as a pod stuck in `Pending` with a clear scheduling message, which
is diagnosable, instead of as a random OOMKill, which is not.

**Positive.** Broken deployments stall instead of rolling out. Demonstrated, not
assumed.

**Positive.** Setting both a memory request and a memory limit places workloads in the
**Burstable** QoS class, or **Guaranteed** where request equals limit. Under node
memory pressure the kubelet evicts BestEffort pods first, then Burstable pods
exceeding their requests, then Guaranteed. Declaring resources is therefore also a
statement about what gets sacrificed first, and that ordering should be deliberate.

**Negative.** It is more work per manifest, and the first numbers are always guesses.
A request set too high wastes capacity the cluster does not have; set too low it
invites eviction. Both are corrected by measurement, which means every workload
carries a follow-up obligation.

**Negative.** Readiness probes have their own failure mode. A probe that is too
aggressive, or that checks a dependency rather than the workload itself, can mark a
healthy pod unready and cause an outage on its own. Probe configuration is a real
design decision, not boilerplate.

**Negative, and important.** A readiness probe answers "is this component working". It
does not answer "can a user complete a request". On 2026-09-07 a NetworkPolicy denied
all ingress to the `web` pods. Both pods remained `1/1 Running` and `Ready` throughout,
and the service was unreachable. **Every health signal was green while the service was
down.** Probes are necessary and they are not sufficient, and the observability work in
a later phase has to close that gap with black-box checks that test the path a real
request takes.

## Alternatives considered

| Option | Why rejected |
| --- | --- |
| Requests only, no limits | Better scheduling, no protection against a memory leak taking out a node. Rejected for memory; adopted for CPU, for the reasons above |
| Limits only, no requests | The scheduler ignores limits when placing pods, so this gives the illusion of control while leaving placement unmanaged. The worst of the options |
| Set limits equal to requests everywhere, Guaranteed QoS | Strongest eviction protection and the simplest mental model. Rejected because it wastes capacity this cluster does not have: every pod would reserve its peak at all times |
| Liveness probes as well as readiness | Deferred rather than rejected. A liveness probe restarts a container that is running but wedged, which is a real and different failure. It is also the probe most likely to cause an outage when misconfigured, since a slow dependency can trigger a restart loop. It will be introduced deliberately, with its own reasoning, rather than added by reflex |
| A LimitRange to enforce defaults at the namespace level | The correct long-term mechanism, and it will be adopted. Rejected as the starting point because a default that silently applies teaches nothing about why the number was chosen |

## How this changes on AWS

Not at all, and that is the point. Requests, limits, QoS classes, probes and eviction
ordering are identical on EKS. What changes is the consequence of getting it wrong: on
EKS the Cluster Autoscaler responds to unschedulable pods by adding an instance, so a
requests error becomes a bill rather than an outage. Requests set too high are one of
the most common sources of unnecessary EKS spend, which makes this the rare homelab
constraint that is *stricter* than production and therefore builds the better habit.

## Revisit when

1. The cluster gains a second tenant or workload class, at which point CPU limits stop
   being optional.
2. CPU becomes a contended resource, which it currently is not: measured 2026-09-07 at
   7 percent on zp-cp-1 and 1 percent on zp-w-1.
3. A LimitRange is introduced, which changes enforcement from convention to policy.
4. Liveness probes are introduced, which requires its own decision record.
