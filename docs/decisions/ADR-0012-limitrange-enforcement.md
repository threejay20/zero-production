# ADR-0012. Enforce resource requests with a LimitRange

**Status:** Accepted
**Decided:** 2026-09-12
**Related:** ADR-0009 (probes and resource requests), ADR-0010 (MetalLB and Traefik), ADR-0011 (private certificate authority)

## Context

ADR-0009 requires every workload to declare a memory request and limit and a CPU request.
That rule governs the manifests written in this repository. **It has no reach over software
installed from someone else's chart or manifest.**

Measured 2026-09-12, seven containers declared nothing at all:

| Namespace | Containers with no requests |
| --- | --- |
| cert-manager | controller, cainjector, webhook |
| metallb-system | controller, speaker on each of two nodes |
| kube-system | local-path-provisioner |

The `local-path-provisioner` finding matters more than the count. It is part of K3s itself,
not a third-party addition, and it sits in the same namespace as `coredns` and
`metrics-server`, both of which declare 70Mi correctly. **Declaring resources is a
convention, not a requirement, and conventions are followed by whoever felt like it.**

The consequence is an accounting error rather than a shortage. The scheduler subtracts
declared requests from a node's capacity when deciding what fits, and containers declaring
nothing subtract nothing, so the node is committed to more than the scheduler believes.

```
                requests before    requests after
zp-cp-1              236Mi              332Mi
zp-w-1                32Mi              192Mi
                     ─────              ─────
                     268Mi              524Mi      difference 256Mi
```

256 MB against roughly 2.3 GB of capacity is about eleven percent of the budget invisible
to the component responsible for placing work.

## Decision

Apply a `LimitRange` named `zp-defaults` to four namespaces, in
`kubernetes/limits/limitrange.yaml`.

| Namespace | defaultRequest | default limit | Reasoning |
| --- | --- | --- | --- |
| metallb-system | 10m CPU, 32Mi | 256Mi memory | Measured usage 16 to 19Mi |
| cert-manager | 10m CPU, 32Mi | 256Mi memory | Measured usage 10 to 21Mi |
| default | 10m CPU, 32Mi | 256Mi memory | Covers ad-hoc pods, which would otherwise be BestEffort and evicted first |
| kube-system | 10m CPU, 64Mi | **none** | local-path-provisioner measured 46Mi, hence the higher request |

Two deliberate asymmetries.

**No default CPU limit anywhere**, consistent with ADR-0009. CPU limits are enforced by
throttling, which produces latency correlating with nothing visible, and CPU has never been
this cluster's binding constraint.

**No default memory limit in `kube-system`.** A container exceeding a memory limit is
killed, and these are the distribution's own components. Improving the scheduler's
arithmetic there is worth doing; **introducing a new way to kill the control plane's
dependencies is not.** The requests fix the accounting without adding that risk.

Requests are grounded in measurements taken 2026-09-11 rather than chosen for roundness.

## Alternatives rejected

| Option | Why not |
| --- | --- |
| A policy engine such as Kyverno | Strictly more capable: it can reject workloads outright, require probes, and enforce the rest of ADR-0009 rather than one part. Rejected on memory, an estimated 300 MB against a 2.3 GB budget, and because it is a substantial component to introduce for a problem a built-in feature already solves |
| Override each chart's values to add resources | Works, and breaks on every upgrade. It also does not cover manifests with no values mechanism, which is how MetalLB and cert-manager were installed |
| ResourceQuota instead | A different job. A quota caps the total a namespace may consume and does nothing about individual containers declaring nothing. Complementary, and worth adding later |
| Do nothing and rely on the written rule | The status quo, which produced a 256 MB accounting error nobody noticed across two installations |

## Consequences

**The scheduler's arithmetic now matches what the cluster is carrying.** Capacity exhaustion
presents as a pod stuck in `Pending` with a clear message rather than a container killed at
random on a node reporting free memory.

**The rule applies to software nobody here wrote**, which is the entire point. A chart
installed next month is covered the moment it lands, with nobody needing to remember.

**Containers that declared nothing were BestEffort**, the first thing the kubelet evicts
under memory pressure. They are now Burstable, so a memory squeeze no longer takes out the
certificate authority and the load balancer first.

**It is not retroactive.** Admission rules apply when a container is created. The seven
existing containers kept their empty declarations until they were explicitly restarted. In
a cluster where workloads are rarely restarted, a policy can sit unapplied for months while
appearing to be in force. **Writing the policy and the policy taking effect are separate
events, and only the first is visible in git.**

**It guarantees a number exists, not that the number is right.** A 32Mi default on
something that needs 400Mi is still wrong, merely wrong in a way the scheduler can see.
**Defaults are a floor under carelessness, not a substitute for measuring.**

**A default limit that is too low kills the container.** This is why `kube-system` has
none. The same risk exists in the other three and is accepted because measured usage is an
order of magnitude below the 256Mi ceiling.

**The cluster is now smaller.** The scheduler will refuse placements it previously
accepted. Correct, and still a loss of apparent capacity, arriving as the observability
stack is being planned.

**Coverage is not automatic.** A namespace created later gets no LimitRange unless someone
remembers, which is the same class of problem one level up.

**A LimitRange can only fill in blanks.** It cannot reject a workload for declaring
something absurd, cannot require a readiness probe, and cannot enforce anything else in
ADR-0009. It closes one gap out of several.

## How this maps to the production architecture

Identically. `LimitRange` is upstream Kubernetes and behaves the same on EKS.

What changes is the consequence of getting it wrong. Here, requests set too low mean a node
quietly over-committed. On EKS with the Cluster Autoscaler, requests set too **high** launch
instances nothing needs, so the error arrives as a bill rather than an outage. Both
directions matter and only one is visible here.

The 256 MB of undeclared workload found on this cluster would, at EKS scale, be the kind of
error that becomes thousands of dollars a month of either waste or instability depending on
which way it leans.

## Revisit when

A new namespace is created. Coverage is manual and this is where it will be forgotten.

Kyverno or another policy engine becomes affordable, at which point the rest of ADR-0009
can be enforced and this record is superseded.

A default proves wrong in practice, most likely a container killed against the 256Mi
ceiling. Replace the default for that workload with an explicit declaration rather than
raising it for everything.

The 40 MB per pod overhead factor in the budget is revised, since declared requests and
actual consumption are different numbers measured for different purposes and should not
drift into each other.
