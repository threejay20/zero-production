# ADR-0023. How a request reaches a pod on AWS

**Status:** Accepted
**Decided:** 2026-11-19
**Related:** ADR-0010 (MetalLB and Traefik in the lab), ADR-0013 (Argo CD, and what cannot install itself), ADR-0017 (Terraform and who owns what), ADR-0019 (the AWS network), ADR-0020 (EKS), ADR-0022 (pod identities)

## Context

In the lab, an Ingress is read by Traefik, which is already running and already
holds an address from MetalLB. On AWS there is no equivalent sitting there. **An
Ingress on a bare EKS cluster creates nothing at all**, because nothing is
watching it.

What fills the gap is the AWS Load Balancer Controller: a pod that reads Ingress
objects and calls the AWS API to build a real load balancer. AWS does not ship
it as a managed EKS addon, so it is software this platform installs and owns.
ADR-0022 already gave it permission to act. This decides how it gets installed
and how it finds where to put things.

## Decision

### The controller finds its subnets by reading tags

Nothing in the Ingress, and nothing in Terraform, tells the controller which
subnets to use. It lists every subnet in the VPC and looks for a tag.

| Tag | Applied to | Means |
| --- | --- | --- |
| `kubernetes.io/role/elb` | the public subnets | internet-facing load balancers go here |
| `kubernetes.io/role/internal-elb` | the private subnets | internal load balancers go here |

It then takes one subnet per availability zone, and refuses to build an
Application Load Balancer unless it finds at least two zones. A subnet with
fewer than eight free addresses is skipped, which is a limit the /20 private
subnets from ADR-0019 are comfortably clear of.

**The database subnets deliberately carry neither tag**, so no load balancer can
ever be placed in the tier that has no route to the internet.

The tags live in the networking module, on the subnets it already creates. They
are identical in all three environments, so passing them in per environment
would be the same decision made three times and three more places for the drift
that already happened once on 13 November. The alternative of letting the EKS
module reach over with `aws_ec2_tag` resources is possible and was rejected: it
puts two owners on one resource's tags, which is the failure ADR-0017 exists to
prevent.

### No cluster tag

Nearly every guide also adds `kubernetes.io/cluster/<name>` to each subnet. It
has not been required since controller version 2.1.1, and now does one job only:
breaking ties when a zone holds more than one candidate subnet.

This design has exactly one public and one private subnet per zone, so **there
are no ties**. Adding it would also mean the networking module needing to know
the cluster's name, which it does not and should not.

### Two layers, applied in order

The controller cannot be installed by the same configuration that creates the
cluster. Terraform configures providers during **plan**, and the Helm provider
needs the cluster's address and certificate authority, which are
`(known after apply)` before the cluster exists.

That failure is worse than an error. On a first apply into an empty account it
sometimes appears to work, then breaks on the next run or on `destroy`. ADR-0017
already records the relevant behaviour from the lab: **the Helm provider reports
an unreachable cluster as empty**, which Terraform reads as "the releases are
gone" and plans to create them again.

```
terraform/aws/environments/<env>   layer 1: network, cluster, database
terraform/aws/platform/<env>       layer 2: what runs inside the cluster
```

Separate states, applied in order. Layer 2 reads the cluster with
`aws_eks_cluster` rather than creating it.

### The controller itself

`terraform/aws/modules/load-balancer-controller`, chart 1.14.0, controller
v2.14.1, in `kube-system`. Values are rendered from a template so the cluster
name, region and VPC identifier come from the layer that read them.

Two replicas, stated rather than inherited, because every Ingress in the cluster
depends on this one controller and ADR-0010 records the single Traefik replica in
the lab as the weakest part of that decision.

No service account annotation appears anywhere. Under the older IRSA mechanism
the role identifier goes on the service account inside the cluster; under pod
identity the binding lives in AWS, so the cluster side only has to use the name
the association agreed on.

### The path a request takes

```mermaid
flowchart LR
    user((Customer))
    dns[Route 53]
    alb["Application Load Balancer<br/>public subnet, one per zone"]
    tg["Target group<br/>holds pod addresses"]
    pod["Pod<br/>private subnet"]

    user --> dns --> alb --> tg --> pod
```

| Step | Lab | AWS |
| --- | --- | --- |
| Name resolution | `/etc/hosts` on every client | Route 53 |
| Address | MetalLB announces `192.168.56.21` from one node | The load balancer has capacity in every zone |
| Routing by hostname | Traefik, a pod in the cluster | The load balancer's own listener rules |
| Reaching the pod | Service, then kube-proxy, then iptables | **The target group holds pod addresses directly** |

That last row is the real difference. With `target-type: ip`, which the VPC CNI
makes possible because every pod has a genuine VPC address, **the load balancer
sends traffic straight to the pod.** The Service is used to discover which pods
exist and is not in the data path at all. In the lab every request passes through
Traefik and then the kube-proxy iptables chain traced in September.

The controller's own default is `instance`, which sends traffic to a node port
and back through kube-proxy. Choosing `ip` is a decision, not a default.

## Alternatives rejected

| Option | Why not |
| --- | --- |
| A `helm_release` beside the cluster in one configuration | The provider ordering problem above. Appears to work once, then breaks |
| Argo CD installs the controller | ADR-0013's rule generalises: something outside has to place the first thing. The controller is cluster plumbing, not an application, and it has to exist before any Ingress works |
| Tags passed in per environment as a variable | Identical in all three, so it is one decision made three times and three chances to copy it wrong |
| Tags applied by the EKS module with `aws_ec2_tag` | Works, and puts two owners on one resource's tags |
| Adding `kubernetes.io/cluster/<name>` | Not required since controller 2.1.1, breaks ties this design cannot have, and couples the network module to the cluster's name |
| EKS Auto Mode | AWS runs load balancing itself and the controller disappears, along with most of the control this platform is built to exercise |
| `target-type: instance` | The controller's default. Puts kube-proxy back in the data path for no gain when pods already hold VPC addresses |

## Consequences

**The load balancer is created by neither Terraform nor Kubernetes.** It is
created by a pod, in response to an object, using permissions Terraform granted.
Nothing owns it in ADR-0017's sense, and `terraform plan` will never show it.
That is the correct design and it is also a gap in the written record of what
exists.

**The join between the network and the controller is a string.** Everywhere else
in this design two things are joined by a reference that Terraform reads to work
out build order. A tag is read at runtime by software Terraform does not manage.
**Remove it and `terraform plan` reports no changes while load balancers stop
being created.** `depends_on` cannot express this; nothing can.

**This is the first layer that cannot be verified by a plan.** Everything else in
`terraform/aws/` was checked against a real account. `terraform plan` here fails
at the data source, because it reads a cluster that has never been built.
`terraform validate` passes on all three environments and proves only that the
grammar is correct. Two different levels of confidence now exist in this
repository and they should not be described as one.

**Three things must now move together on upgrade**: the chart version, the
vendored IAM policy JSON, and `load_balancer_controller_version` in the eks
module. Nothing enforces it, and a mismatch shows up as the controller failing a
single API call at an unpredictable moment.

**Two applies now have an order**, and nothing enforces that either. Applying the
platform layer against an account where the environment layer has not run fails
with the error above, which is at least loud.

**Route 53 and certificates are not designed.** The path above assumes a name
that resolves and a certificate on the listener. Neither exists, so the diagram
is the architecture rather than a description of anything running.

**There is still no application.** The Ingress that would exercise all of this
has nothing behind it.

## Revisit when

An application exists, which is the first time an Ingress can be written and the
`target-type` decision becomes real rather than stated.

DNS and certificates are designed, which closes the two gaps in the request path.

The controller is upgraded, which means changing three things together and
reading what the new permission list added.

Anything is ever applied, at which point the layer ordering stops being a note
and becomes a procedure.
