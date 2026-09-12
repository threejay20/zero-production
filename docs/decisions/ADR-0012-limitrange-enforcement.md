# ADR-0012. Enforce resource requests with a LimitRange

**Status:** Accepted
**Decided:** 2026-09-12
**Related:** ADR-0009 (probes and resource requests), ADR-0010 (MetalLB and Traefik), ADR-0011 (private certificate authority)

## In plain language

Every piece of software running here is supposed to say how much memory it needs, so
the cluster can do the sums. We do that in the files we write. The software other
people wrote mostly does not, and we found seven such pieces, including one that
belongs to Kubernetes itself.

That meant the cluster believed a quarter of a gigabyte of running software was free.
Nothing would have warned us until something got killed on a machine that reported
plenty of space.

This adds a rule inside the cluster: anything that arrives without saying what it
needs gets a sensible number filled in automatically. The rule is enforced by the
cluster, so it covers everybody's software, not just ours.

## Context

ADR-0009 requires every workload to declare a memory request and limit and a CPU
request. That rule governs the manifests written in this repository. It has no reach
over software installed from someone else's chart or manifest.

Measured 2026-09-12, seven containers declared nothing at all:

| Namespace | Containers with no requests |
| --- | --- |
| cert-manager | controller, cainjector, webhook |
| metallb-system | controller, speaker on each of two nodes |
| kube-system | local-path-provisioner |

The `local-path-provisioner` finding matters more than the count. It is part of K3s
itself, not a third-party addition, and it sits in the same namespace as `coredns` and
`metrics-server`, both of which declare 70Mi correctly. **Declaring resources is a
convention, not a requirement, and conventions are followed by whoever felt like it.**

The consequence is an accounting error rather than a memory shortage. The scheduler
subtracts declared requests from a node's capacity when deciding what fits. Containers
declaring nothing subtract nothing, so the node is committed to more than the
scheduler believes. Measured before and after enforcement:

```
                requests before    requests after
zp-cp-1              236Mi              332Mi
zp-w-1                32Mi              192Mi
                     ─────              ─────
                     268Mi              524Mi      difference 256Mi
```

256 MB, against a cluster with roughly 2.3 GB of workload capacity, is about eleven
percent of the budget invisible to the component responsible for placing work.

## Decision

Apply a `LimitRange` named `zp-defaults` to four namespaces, defined in
`kubernetes/limits/limitrange.yaml`.

| Namespace | defaultRequest | default limit | Reasoning |
| --- | --- | --- | --- |
| metallb-system | 10m CPU, 32Mi | 256Mi memory | Measured usage 16 to 19Mi |
| cert-manager | 10m CPU, 32Mi | 256Mi memory | Measured usage 10 to 21Mi |
| default | 10m CPU, 32Mi | 256Mi memory | Covers ad-hoc pods, which would otherwise be BestEffort and evicted first |
| kube-system | 10m CPU, 64Mi | **none** | local-path-provisioner measured 46Mi, hence the higher request |

Two deliberate asymmetries.

**No default CPU limit in any namespace**, consistent with ADR-0009. CPU limits are
enforced by throttling, which produces latency that correlates with nothing visible,
and CPU has never been this cluster's binding constraint.

**No default memory limit in `kube-system`.** A container that exceeds a memory limit
is killed. These are the Kubernetes distribution's own components, and breaking them
breaks the cluster. Improving the scheduler's arithmetic is worth doing there;
introducing a new way to kill the control plane's dependencies is not. The requests
fix the accounting without adding that risk.

Requests are grounded in measurements taken 2026-09-11 rather than chosen for
roundness.

## Consequences

### Positive

The scheduler's arithmetic now matches what the cluster is actually carrying. Capacity
exhaustion will present as a pod stuck in `Pending` with a clear message, which is
diagnosable, rather than as a container killed at random on a node reporting free
memory, which is not.

The rule applies to software nobody here wrote, which is the entire point. A chart
installed next month is covered the moment it lands, with no one needing to remember.

Containers that previously declared nothing were in the **BestEffort** quality class,
which is the first thing the kubelet evicts under memory pressure. They are now
Burstable, so a memory squeeze no longer takes out the certificate authority and the
load balancer first.

Defaults are per namespace, so a component known to be larger can get a larger floor
without inflating the figure for everything else.

### Negative

**It is not retroactive.** Admission rules apply when a container is created. The seven
existing containers kept their empty declarations until they were explicitly
restarted. In a cluster where workloads are not restarted often, a policy can sit
unapplied for months while appearing to be in force. **Writing the policy and the
policy taking effect are separate events**, and only the first one is visible in git.

**It guarantees a number exists, not that the number is right.** A 32Mi default on
something that really needs 400Mi is still wrong, merely wrong in a way the scheduler
can see. Defaults are a floor under carelessness, not a substitute for measuring.

**A default limit that is too low kills the container.** This is why `kube-system` has
none. The same risk exists in the other three namespaces and is accepted there because
the measured usage is an order of magnitude below the 256Mi ceiling.

**The cluster is now smaller.** The scheduler will refuse placements it previously
accepted. That is correct and it is still a loss of apparent capacity, arriving at the
moment the observability stack is being planned.

**Coverage is not automatic.** A namespace created later gets no LimitRange unless
someone remembers to add one, which is the same class of problem this record exists to
solve, one level up.

**A LimitRange can only fill in blanks.** It cannot reject a workload for declaring
something absurd, cannot require a readiness probe, and cannot enforce anything else
in ADR-0009. It closes one gap out of several.

## Alternatives considered

| Option | Why rejected |
| --- | --- |
| A policy engine such as Kyverno | Strictly more capable: it can reject workloads outright, require probes, and enforce the rest of ADR-0009 rather than one part of it. Rejected on memory, at an estimated 300 MB against a 2.3 GB budget, and because it is a substantial component to introduce in order to solve a problem a built-in feature already solves |
| Override each chart's values to add resources | Works, and breaks on every upgrade. It also does not cover manifests with no values mechanism, which is how MetalLB and cert-manager were installed |
| ResourceQuota instead | A different job. A quota caps the total a namespace may consume, which is useful and does nothing about individual containers declaring nothing. The two are complementary and a quota is worth adding later |
| Do nothing and rely on the written rule | The status quo, which produced a 256 MB accounting error nobody noticed across two installations |

## How this changes on AWS

Not at all. `LimitRange` is upstream Kubernetes and behaves identically on EKS.

What changes is the consequence of getting it wrong. Here, requests that are too low
mean a node quietly over-committed. On EKS with the Cluster Autoscaler, requests that
are too **high** cause instances to be launched that nothing needs, so the error
arrives as a bill rather than an outage. Both directions matter; only one of them is
visible in this lab.

The 256 MB of undeclared workload found here would, on a large EKS cluster, be the
kind of error that scales into thousands of dollars a month of either waste or
instability depending on which way it leans.

## Revisit when

1. **A new namespace is created.** Coverage is manual and this is where it will be
   forgotten.
2. **Kyverno or another policy engine becomes affordable**, at which point the rest of
   ADR-0009 can be enforced rather than just this part, and this record is superseded.
3. **A default proves wrong in practice**, most likely a container being killed against
   the 256Mi ceiling. Replace the default for that workload with an explicit
   declaration rather than raising the default for everything.
4. **The 40 MB per pod overhead factor in the budget is revised**, since declared
   requests and actual consumption are different numbers measured for different
   purposes and should not be allowed to drift into each other.
