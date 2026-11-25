# ADR-0024. Node autoscaling with Karpenter

**Status:** Accepted, built and validated. Never applied, in line with the rest of the AWS reference architecture
**Decided:** 2026-11-21
**Amended:** 2026-11-24, when the node group was resized
**Related:** ADR-0013 (Argo CD cannot install Argo CD), ADR-0019 (the AWS network), ADR-0020 (EKS, which named this as missing and is amended here), ADR-0022 (pod identities), ADR-0023 (the load balancer and tag discovery), ADR-0025 (what Karpenter is allowed to build)

## Context

ADR-0020 recorded the gap in its own negatives:

> There is no autoscaler. The node group has a minimum and a maximum and nothing
> moves the count between them, so the cluster stays at the minimum.

Two different autoscalers exist and they do different jobs. The Horizontal Pod
Autoscaler makes pods. A node autoscaler makes machines. The second is triggered
by the first running out of room: a pod stuck in `Pending` because nothing has
space is the signal. This record covers the machine half.

The traffic decides which one fits. From the company profile, written before any
of this was built:

> Shift boundaries produce an 11x spike lasting 6 to 10 minutes, three times a
> day, per timezone.

US Pacific and Central means roughly six of those a day.

The length of the spike matters more than its size. Cluster Autoscaler changes
an Auto Scaling group's desired count and then waits for a machine to boot and
join the cluster, which takes three to five minutes. A spike lasting six to ten
would be most of the way through before the capacity arrived, and the machines
would still be running, and billed, during the quiet hour that follows. AWS
describes Karpenter as launching "right-sized compute resources in under a
minute", and says Karpenter suits "workloads that encounter periods of high,
spiky demand" while managed node groups suit workloads "that tend to be more
static and consistent".

## Decision

Karpenter, self-managed, in this cluster.

| Piece | Where | Layer |
| --- | --- | --- |
| `karpenter.sh/discovery` tag on private subnets | `modules/networking` | Environment |
| The same tag on the cluster security group | `modules/karpenter` | Environment |
| SQS interruption queue and five EventBridge rules | `modules/karpenter` | Environment |
| The controller's six permission lists, its role and its pod identity binding | `modules/karpenter` | Environment |
| The Helm release that installs the controller | `modules/karpenter-controller` | Platform |
| The NodePools and the EC2NodeClass | `modules/karpenter-capacity` | Platform |

Planned per environment: development 65, staging 65, production 76. The platform
layer is validated only, for the reason ADR-0023 records.

ADR-0025 covers what Karpenter is then allowed to build, which is a separate set
of decisions and will be revisited on a different schedule.

### The node group stays, with a different job

Karpenter is a pod, and a pod needs a node, so Karpenter cannot create the
machine it is running on. AWS says so directly: "We recommend a minimum of one
small node group with at least one worker node" and "Do not run Karpenter on a
node that is managed by Karpenter." The Karpenter Helm chart enforces it as
well, with a rule that refuses to schedule onto any node carrying
`karpenter.sh/nodepool`.

The failure this avoids is a deadlock rather than a crash. If Karpenter's own
pod is evicted when its node is consolidated away, Kubernetes reschedules it
like any other pod, and the scheduler needs a node with room on it. If every
node was created by Karpenter and none has room, then the only component that
could create one is the pod sitting in `Pending` waiting for it. Nothing has
failed and nothing recovers. It is the same shape as ADR-0013's rule that Argo
CD cannot install Argo CD.

So ADR-0020's node group stays, holding the components that have to exist before
Karpenter can do anything. Today that is Karpenter itself, CoreDNS and the load
balancer controller. It no longer carries the application.

That changes how it should be sized. The question is not how much work it has to
do, which is very little. It is how many machines can fail before the cluster
can no longer repair itself.

| | Before | Now | Why |
| --- | --- | --- | --- |
| Production | 3 to 9 | 3 to 4 | One per zone. Losing a whole zone still leaves two. The maximum is room for a replacement to start before a sick machine is removed, not room for traffic |
| Staging | 1 to 2 | unchanged | Already the right shape |
| Development | 1 to 3 | 1 to 2 | One machine. Losing it strands the cluster until the node group is rebuilt by hand, which is an acceptable trade for an environment nothing depends on. Two would be the answer for anything that mattered |

The maximum is no longer the ceiling on how much the cluster can run. That
ceiling now lives in the NodePool limits in ADR-0025.

Two things that follow from this and are not done yet. The node group's machine
type, `t3.large`, was chosen when those workers ran the application, and three
small controllers do not need it. And nothing stops application pods being
scheduled onto those machines, which would fill the floor Karpenter has to stand
on. The usual answer is a taint, and the Karpenter chart already tolerates the
conventional one.

### Discovery by tag, for the second time

Karpenter finds the subnets it may launch into, and the security group it must
attach, by reading `karpenter.sh/discovery` and matching the value against the
cluster name. This is the same mechanism ADR-0023 recorded for the load balancer
controller. It is not a quirk of one component, it is how this ecosystem joins
things together, and it has the same property: Terraform cannot see the
dependency.

The subnet tag lives in the networking module, which has no concept of a
cluster. It works because the environment passes the same `name` to both
modules, and nothing enforces that.

The security group tag is applied with `aws_ec2_tag`, the resource ADR-0023
rejected for the subnets. That is not a reversal. There it would have split
ownership with `aws_subnet`, which already manages those tags. Here EKS creates
the security group and nothing of ours manages it, so there is no second owner.
The question was never which resource to use. It was who else is managing the
thing.

### The interruption queue

AWS gives warning before a node goes away. Without the queue, Karpenter finds
out when the node stops answering, which on a reclaimed Spot machine throws away
about two minutes of notice.

Five rules feed it: Spot interruption, rebalance recommendation, instance state
change, capacity reservation interruption, and AWS health events. They match
events for the whole account, which looks like a mistake and is what the
published template does. Nothing in the event says which cluster an instance
belongs to, so the filtering happens inside Karpenter.

The queue policy also carries an explicit `Deny` on any use of the queue that did
not arrive over TLS. A policy that allows one thing does not forbid everything
else, because other grants can exist elsewhere, and in IAM an explicit `Deny`
cannot be overridden by any `Allow`.

## Alternatives rejected

| Option | Why not |
| --- | --- |
| Cluster Autoscaler | Three to five minutes to add capacity against a six to ten minute spike. The machines would arrive for the quiet part and be paid for anyway |
| EKS Auto Mode | Considered seriously and reversed. See below |
| Leaving it at the node group's minimum | What ADR-0020 had, which is a cluster that cannot answer a shift change |
| The community `terraform-aws-modules` Karpenter module | Maintained and widely used, and it would be the first third-party Terraform module here. The six permission lists were transcribed from the published CloudFormation instead, so each statement can be read against its source |

### Why not Auto Mode, which was chosen first and then not

Auto Mode was the first answer, on the reasoning that a company would rather buy
a managed service than own the machinery. That argument is strong for a team of
one and it is why this was close.

Three things changed it, and none of them is speed. Auto Mode runs Karpenter
underneath, so any argument about how quickly it reacts applies to both.

It is not only an autoscaler. It takes over compute, load balancing, storage,
networking, DNS and the pod identity agent. AWS's own guidance says that after
enabling it you should "uninstall any components you had installed that are now
managed by Auto Mode, like Karpenter or the AWS Load Balancer Controller". That
is the whole of ADR-0023 and part of ADR-0022.

It removes access to the nodes. AWS: "Prevents direct access to the nodes by
disallowing SSH or SSM access", Bottlerocket images only, immutable, with a
forced 21-day node lifetime. Both incidents root-caused on this platform were
solved by getting onto a machine: the control plane restart in the systemd
journal, and the node-exporter firewall defect on the node itself.

It changes what happens during an incident. The controllers run outside the
cluster, AWS notes that "you won't have the same visibility into the logs", and
the documented escalation path for an Auto Mode component failure is to open a
support ticket. For one engineer, the time between noticing a problem and being
allowed to look at it matters more than the maintenance saved.

There is also a management fee on top of EC2. AWS publishes no percentage. Their
own worked example comes out at about 12 percent, which is roughly 22 USD a
month on production's compute floor and grows with everything added to it.

Auto Mode remains the right answer for a team that would rather not own this,
and it coexists with managed node groups, so the door is not closed.

## Consequences

Six permission lists are ours to own and keep current, and there is no
AWS-managed policy to attach. Unlike the load balancer controller there was not
even a single file to vendor, because the project publishes CloudFormation. They
were transcribed statement for statement from the template released with chart
version 1.15.3, and the two have to move together. Nothing enforces that. Also
worth checking at a first real install: that chart ships a controller image
tagged 1.14.1, which is unexplained.

No AWS service level agreement covers any of it. The autoscaling documentation
says Karpenter "is open-source software which AWS customers are responsible for
installing, configuring, and managing" and that there is "no AWS Service Level
Agreement (SLA) for Karpenter". That is the price of the control this decision
was made to keep.

Three identical sets of EventBridge rules will exist in one account, one per
environment, each matching every qualifying event. Development's queue will
receive production's Spot interruptions and its Karpenter will ignore them.
Noisy, harmless, and not avoidable, because nothing in the event identifies the
cluster.

The map keys in the interruption rules are load-bearing. In a `for_each`, the key
is the resource's identity in state, so changing one character is a delete and a
create rather than a rename. Harmless while nothing is applied. On a running
cluster it would remove the interruption rules for the seconds in between, and
would need a `moved` block.

The service account name is stated rather than generated. The chart's default for
that field is empty, and it then builds a name from the release name. The pod
identity association names `karpenter` exactly. If the two disagreed, nothing
would crash: the controller would fall through to the worker node's permissions
and be refused by AWS with an error that says nothing about service accounts.

Karpenter holds a permission for a feature that is switched off. The zonal shift
list was transcribed from the published template, which includes it, while the
chart setting stays false because zonal shift is not enabled on the cluster. An
unused grant, kept deliberately so the six lists still match their source.

## Revisit when

**The node group is tainted**, which is the remaining piece of keeping
application pods off the machines the platform stands on.

**Its machine type is revisited**, now that three small controllers are all it
holds.

**A load test exists**, which is the first time the node group's size can be
checked rather than reasoned about.

**The team grows past one engineer**, which weakens the main argument against
Auto Mode.
