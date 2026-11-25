# ADR-0025. What Karpenter is allowed to build

**Status:** Accepted, built and validated. Never applied, in line with the rest of the AWS reference architecture
**Decided:** 2026-11-25
**Related:** ADR-0017 (Terraform), ADR-0018 (remote state), ADR-0020 (EKS), ADR-0023 (the platform layer), ADR-0024 (why Karpenter)

## Context

ADR-0024 chose Karpenter and installed it. On its own that does nothing. A
Karpenter with no rules builds no machines, so the cluster can only run whatever
fits on the three nodes in the managed node group.

The rules live in two Kubernetes objects. An `EC2NodeClass` is the machine
template: what a node is, which image, which role, which subnets and security
groups. A `NodePool` is the rulebook: what Karpenter may build, how much of it,
and when it may take a node away again.

Kavira's traffic shapes most of the answers. It is flat for most of the day with
three short spikes, which produces two different kinds of node: machines that
run all day, and machines that exist for six to ten minutes and then do not.

## Decision

### Capacity: on-demand underneath, Spot on top

Spot machines are roughly seventy percent cheaper and AWS can reclaim them with
two minutes' notice.

The saving scales with how long a machine lives, which inverts the obvious
answer. On production's figures, Spot on the always-on baseline would save
around 126 USD a month. Spot on the spike machines, which exist for about thirty
minutes a day in total, would save around 2.60. The nodes where Spot pays are
the ones that are least tolerable to lose.

Production and staging therefore run two pools. Karpenter builds from the
highest weight first and falls through to a lower one when that pool's limit is
reached, so the on-demand pool's `limits.cpu` is the line between baseline and
spike.

| Environment | Pool | Weight | Capacity | CPU limit |
| --- | --- | --- | --- | --- |
| Production | `baseline` | 100 | on-demand | 32 |
| Production | `spike` | 10 | spot | 256 |
| Staging | `baseline` | 100 | on-demand | 8 |
| Staging | `spike` | 10 | spot | 32 |
| Development | `default` | 10 | spot | 16 |

One capacity type per pool, deliberately. A pool offered both would take
whichever is cheaper, which is Spot, for everything.

Staging keeps production's two-pool shape at a smaller size, so the fallback
from one pool to the other is exercised somewhere other than production.

Development is Spot only, and the reason is not the saving, which is small at
that size. Nodes are removed in production regardless of how they were rented,
by consolidation every evening, by expiry, and by upgrades. A reclaimed Spot
node in development rehearses that event, by itself, somewhere it costs nothing.

Spot on the spike machines is kept despite saving almost nothing today, because
it costs nothing to configure and the saving grows on its own as the spike
grows. That is a habit, not a cost decision, and it is recorded as one.

### What Karpenter may choose

| Setting | Value | Reason |
| --- | --- | --- |
| Architecture | `amd64` only | Graviton machines are roughly twenty percent cheaper and need every image built twice. Deferred to the CI phase rather than rejected |
| Instance category | `c`, `m`, `r` | Wide enough to find capacity when one family is short during a spike, narrow enough to leave out the specialised and expensive families |
| Processors per machine | 2, 4 or 8 | Smaller machines spend too much of themselves on the agents every node has to run. Larger ones make one failure take too much of Kavira with it |
| Consolidation | `WhenEmptyOrUnderutilized`, after five minutes | The chart's default delay is `0s`, which reacts to every momentary lull. Five minutes ignores a dip inside a shift change |
| Node expiry | 720 hours | No machine in the fleet carries an unexamined kernel for more than thirty days |

The processor count is written as a list of allowed values rather than a range.
The documentation shows that key used only with `In`, and never with the
greater-than form.

The five minute delay is set where it is because of a gap rather than a
preference. Consolidation stops pods and starts them elsewhere, and nothing in
ShiftPilot yet makes that safe for a request that is in flight. See the
consequences.

### The machine image is discovered, not written down

The `EC2NodeClass` picks the image by identifier, and Terraform reads that
identifier from the parameter AWS publishes for the recommended EKS image at
this cluster's Kubernetes version.

So when AWS releases a patched image, the identifier changes in the next
`terraform plan`. Somebody reads it, and applying it is what rolls the nodes.
Patches arrive without anyone chasing them, and the moment they land is still
chosen by a person.

### The two objects ship as a Helm chart

`NodePool` and `EC2NodeClass` are custom resources. Kubernetes does not know
those words until the Karpenter chart installs their definitions.

Terraform's own resource for applying a Kubernetes object validates it against
the live cluster during `plan`. On a first apply the definitions do not exist
yet, because the chart that installs them is in the same run. So the plan fails
the first time and succeeds every time after, which is a hard fault to find: it
works for anyone who has already run it once.

That is the same timing problem ADR-0023 solved by splitting the platform into
its own layer, and the workaround is an apply in two passes, which this platform
declined once already.

The two objects are therefore written into a small local chart under
`modules/karpenter-capacity/chart`, installed by a second Helm release that
depends on the first. Helm does no such validation, so the problem does not
arise, and no fourth provider is added. It is a wrapper around a tool
limitation and is worth describing as exactly that.

The boundary this sets is worth stating, because the question comes up again
with every Kubernetes object from here on. The one NodePool that makes a cluster
able to schedule anything ships with the cluster. Any NodePool after that is a
workload decision and belongs in Git with everything else Argo CD owns.

## Alternatives rejected

| Option | Why not |
| --- | --- |
| One pool allowing both capacity types | Karpenter takes the cheaper offer, so everything lands on Spot. The baseline and spike split needs two pools, different weights and a limit |
| On-demand everywhere in production | Defensible, and it would have avoided a failure mode during the busiest ten minutes of the day for about 2.60 USD a month. Rejected because the Spot configuration costs nothing and the saving grows with the spike |
| Spot everywhere, including the baseline | Where the money actually is, around 126 USD a month. Rejected because nothing yet protects a request when a pod is stopped, which makes frequent unplanned eviction of the always-on fleet a poor trade |
| The `Balanced` consolidation policy | Karpenter weighs each consolidation against the disruption it would cause, which is closer to the intent than a fixed timer. Rejected for now because the judgement is not ours and the documentation does not say how it is weighed. A delay is a number this platform can explain and tune |
| Graviton processors | Roughly twenty percent cheaper, and every image would need building for two architectures. Deferred until CI exists, as a requirement on that work rather than an oversight |
| Pinning the image to a dated version | Nothing is replaced until someone changes the version, which in practice means running unpatched machines for months |
| Tracking the newest image automatically | AWS's own guide does not do it, and the documentation never states that the form is supported. It would also replace nodes at a moment nobody chose |
| Terraform's Kubernetes provider for the two objects | Validates against the cluster at plan time, which fails on a first apply. Needs a two-pass apply and adds a fourth provider |
| Argo CD for the two objects | The cleanest ownership boundary and where this platform is going, but Argo CD does not exist on the AWS side yet, and a cluster with no NodePool cannot schedule Argo CD either |

## Consequences

**Nothing yet protects a request that is in flight when a pod is stopped.** This
is the largest consequence and it is not Karpenter's fault. Consolidation, node
expiry and upgrades all move pods, on on-demand machines as readily as on Spot.
A clock-in survives that only once ShiftPilot shuts down gracefully, reports
readiness honestly, and carries a PodDisruptionBudget. None of the three exists.
Until they do, every consolidation is an unprotected move, which is why the
delay is five minutes rather than one.

Every capacity number here is reasoned rather than measured. The 32 and 256
processor limits, the 8 and 32 in staging, the 16 in development, the two to
eight machine size and the five minute delay are all starting positions argued
from the company's traffic profile. This is the same status as ADR-0020's
original maximum of nine workers.

Instances Karpenter creates sit outside Terraform, so the provider's
`default_tags` never reach them. The `EC2NodeClass` carries its own tag block
instead. Without it, the only untagged instances in the account would be the
ones that appear and disappear on their own, which is exactly the set anyone
would want to find on a cost report.

Two values cross a state boundary as strings. The platform layer builds the
interruption queue name and the node role name from the cluster name, because
the module that created them is in the other Terraform state and cannot be
referenced. Rename either at the source and nothing fails loudly: Karpenter
starts with interruption handling quietly disabled, or cannot launch a node at
all. A remote state backend turns both into references, and ADR-0018 is where
that lands.

A chart now exists whose only purpose is to carry two files. It will need
maintaining like any other chart, and anyone reading the repository will
reasonably ask why it is there, which is why the reason is written inside its
own `Chart.yaml` as well as here.

## Revisit when

**ShiftPilot has graceful shutdown, readiness probes and a PodDisruptionBudget**,
which is the point at which the consolidation delay can come down and the
`Balanced` policy becomes worth reconsidering.

**CI exists**, which is when Graviton becomes available by adding one
architecture to the requirements, provided the pipeline builds images for both.

**A load test exists**, which is the first time the pool limits and the machine
size range can be checked rather than argued.

**A remote state backend exists**, which removes both string joins.

**Argo CD reaches the AWS side**, which is when any NodePool beyond the first
should stop being Terraform's business.
