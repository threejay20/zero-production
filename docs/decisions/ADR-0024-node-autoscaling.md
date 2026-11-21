# ADR-0024. Node autoscaling with Karpenter

**Status:** Accepted, partially built
**Decided:** 2026-11-21
**Related:** ADR-0009 (resource requests), ADR-0019 (the AWS network), ADR-0020 (EKS, which named this as missing), ADR-0022 (pod identities), ADR-0023 (the load balancer and tag discovery)

## Context

ADR-0020 recorded the gap in its own negatives:

> There is no autoscaler. The node group has a minimum and a maximum and nothing
> moves the count between them, so the cluster stays at the minimum.

Two different autoscalers exist and they do different jobs. **The Horizontal Pod
Autoscaler makes pods. A node autoscaler makes machines.** The second is
triggered by the first running out of room: a pod stuck in `Pending` because
nothing has space is the signal. This record covers the machine half only.

The traffic decides which mechanism fits. From the company profile, written
before any of this was built:

> Shift boundaries produce an 11x spike lasting 6 to 10 minutes, three times a
> day, per timezone.

US Pacific and Central means roughly six of those a day.

**The duration matters more than the magnitude.** Cluster Autoscaler reacts by
changing an Auto Scaling group's desired count, then waiting for an instance to
boot and the kubelet to join: three to five minutes on a good day. A spike
lasting six to ten would be most of the way through before the capacity arrived,
and the machines would be paid for during the quiet part that follows. AWS
describes Karpenter as launching "right-sized compute resources in under a
minute", and its own guidance says Karpenter suits "workloads that encounter
periods of high, spiky demand" while managed node groups suit workloads "that
tend to be more static and consistent".

## Decision

Karpenter, self-managed, in this cluster.

| Piece | Where | Status |
| --- | --- | --- |
| `karpenter.sh/discovery` tag on private subnets | `modules/networking` | Built |
| The same tag on the cluster security group | `modules/karpenter` | Built |
| SQS interruption queue and five EventBridge rules | `modules/karpenter` | Built |
| The controller's six IAM policies | `modules/karpenter` | **Not written** |
| The Helm release, NodePool and EC2NodeClass | `platform/` | **Not written** |

Planned per environment: development 50, staging 50, production 61.

**The node group stays.** Karpenter is a pod and cannot provision the machine it
runs on. AWS is explicit: "We recommend a minimum of one small node group with
at least one worker node" and "Do not run Karpenter on a node that is managed by
Karpenter." So ADR-0020's node group changes role rather than disappearing: from
"the workers" to a small floor that holds the system components, with Karpenter
handling everything above it. **The same shape as ADR-0013's rule that Argo CD
cannot install Argo CD.**

ADR-0020's maximum of 9 therefore stops being the ceiling on application
capacity and becomes the ceiling on the floor.

### Discovery by tag, for the second time

Karpenter finds the subnets it may launch into, and the security group it must
attach, by reading `karpenter.sh/discovery` and matching the value against the
cluster name. This is the same mechanism ADR-0023 recorded for the load balancer
controller. **It is not a quirk of one component, it is how this ecosystem joins
things**, and it has the same property: Terraform cannot see the dependency.

The subnet tag lives in the networking module, which has no concept of a
cluster. It works because the environment passes the same `name` to both
modules, and nothing enforces that.

The security group tag is applied with `aws_ec2_tag`, the resource ADR-0023
rejected for the subnets. That is not a reversal. There it would have split
ownership with `aws_subnet`, which already manages those tags. Here EKS creates
the security group and nothing of ours manages it, so there is no second owner.
**The question was never which resource to use, it was who else is managing the
thing.**

### The interruption queue

AWS warns before a node goes away. Without the queue, Karpenter finds out when
the node stops answering, which on Spot throws away about two minutes of notice.

Five rules feed it: Spot interruption, rebalance recommendation, instance state
change, capacity reservation interruption, and AWS health events. **They match
events for the whole account**, which looks like a mistake and is what the
published template does. Nothing in the event says which cluster an instance
belongs to, so the filtering happens inside Karpenter.

## Alternatives rejected

| Option | Why not |
| --- | --- |
| Cluster Autoscaler | Three to five minutes to add capacity against a six to ten minute spike. The machines would arrive for the quiet part and be paid for anyway |
| **EKS Auto Mode** | See below. Considered seriously and reversed |
| Leaving it at the node group's minimum | What ADR-0020 has today, which is a cluster that cannot answer a shift change |
| The community `terraform-aws-modules` Karpenter module | Maintained, widely used, and would be the first third-party Terraform module here. Deferred rather than rejected; the IAM is not written yet and this is reopened when it is |

### Why not Auto Mode, which was chosen first and then not

Auto Mode was the initial answer, on the reasoning that a company would prefer a
managed service over owning the machinery. That argument is strong for a team of
one and it is why this was close.

Three things changed it.

**It is not an autoscaler.** Auto Mode takes compute, load balancing, storage,
networking, DNS and the pod identity agent. AWS's own guidance says that after
enabling it you should "uninstall any components you had installed that are now
managed by Auto Mode, like Karpenter or the AWS Load Balancer Controller". That
is the whole of ADR-0023 and part of ADR-0022.

**It removes node access.** AWS: "Prevents direct access to the nodes by
disallowing SSH or SSM access", Bottlerocket images only, immutable, with a
forced 21-day node lifetime. Both of this platform's root-caused incidents were
found by getting onto a machine: the control plane restart in the systemd
journal, and the node-exporter firewall defect on the node itself.

**It changes what happens during an incident.** The controllers run outside the
cluster, AWS notes that "you won't have the same visibility into the logs", and
the documented escalation path for an Auto Mode component failure is to open a
support ticket. **For a single engineer, the time between noticing a problem and
being allowed to look at it matters more than the time saved not maintaining
it.**

It also carries a management fee on top of EC2. AWS publishes no percentage;
their own worked example comes out at 12 percent, which is roughly 22 USD a
month on production's compute floor and grows with everything added.

Auto Mode remains the right answer for a team that would rather not own this,
and it can coexist with managed node groups, so the door is not closed.

## Consequences

**Six IAM policies become ours to own and keep current**, and there is no
AWS-managed policy to attach. Unlike the load balancer controller there is not
even a single JSON file to vendor: the project publishes CloudFormation.

**No AWS service level agreement covers any of it.** The autoscaling
documentation says Karpenter "is open-source software which AWS customers are
responsible for installing, configuring, and managing" and that there is "no AWS
Service Level Agreement (SLA) for Karpenter". That is the cost of the control
this decision was made to keep.

**Three identical sets of EventBridge rules will exist in one account**, one per
environment, each matching every qualifying event. Development's queue will
receive production's Spot interruptions and its Karpenter will ignore them.
Noisy, harmless, and not avoidable: nothing in the event identifies the cluster.

**A third thing now joins by string rather than by reference.** The subnet tag,
the security group tag, and the queue name all have to match values chosen
elsewhere. Only the security group identifier is a real Terraform reference.

**The map keys in the interruption rules are load-bearing.** In a `for_each`,
the key is the resource's identity in state, so changing one character is a
delete and a create rather than a rename. Harmless while nothing is applied; on
a running cluster it would take the interruption rules away for the seconds in
between, and would need a `moved` block.

**This is half built.** The IAM and the controller itself are not written, so
nothing scales yet and ADR-0020's negative still stands in practice.

## Revisit when

**The IAM is written**, which reopens the question of hand-writing it against
using the community module.

**The controller is installed**, which completes this and turns ADR-0020's
maximum of 9 into a floor rather than a ceiling.

**A load test exists**, which is the first time any of these numbers can be
checked rather than reasoned about.

**The team grows past one engineer**, which weakens the main argument against
Auto Mode.
