# ADR-0020. Kubernetes on AWS: what we rent and what we still run

**Status:** Accepted
**Decided:** 2026-11-13
**Related:** ADR-0006 (Kubernetes distribution), ADR-0017 (Terraform and who owns what), ADR-0019 (AWS network)
**See also:** `docs/postmortems/2026-09-15-control-plane-restart.md`

## In plain language

A Kubernetes cluster has two halves. The control plane makes the decisions: the API
server, the scheduler, and etcd, the database that remembers everything. The workers are
the machines the application actually runs on.

In the lab we run both halves ourselves. On AWS, with EKS (Elastic Kubernetes Service),
**AWS runs the control plane and we run the workers.**

This is written as Terraform, checked against a real AWS account, and never built.

## Context

### Why rent the control plane

On 2026-09-15 the lab's control plane restarted because etcd, on a virtual machine with
2.5 GB of memory, became too slow to renew its leases. Finding out why took an afternoon
in the systemd journal.

On EKS that incident is not ours to have. AWS runs the API server and etcd across three
zones, backs etcd up, patches it and replaces it when it fails. We never see those
machines. The price is about 73 USD a month per cluster.

| Job | In the lab | On EKS |
| --- | --- | --- |
| Running the API server and etcd | us | AWS |
| Backing up etcd | us, at shutdown | AWS |
| Surviving the loss of a control plane machine | cannot, there is one | AWS, across three zones |
| Upgrading the control plane | us | AWS, when we ask |
| Running, sizing and patching the workers | us | **us** |
| Everything inside the cluster | us | **us** |

EKS does not remove the work. It removes the half that was hardest to run on a laptop and
leaves the half that costs the most money.

## Decision

One Terraform module, `terraform/aws/modules/eks`, called by all three environments. It
plugs into the network module through one line: the cluster and its workers go in the
private subnets the network module hands out.

| | Production | Staging | Development |
| --- | --- | --- | --- |
| Kubernetes version | 1.36 | 1.36 | 1.36 |
| Workers, minimum | 3 | 1 | 1 |
| Workers, maximum | 9 | 2 | 3 |
| Worker size | t3.large | t3.large | t3.large |
| Resources planned, with the network | 39 | 28 | 28 |
| Monthly floor if built, approximate | 352 USD | 166 USD | 166 USD |

### Version 1.36, and a rule about when it changes

AWS offered 1.31 to 1.37 on the day this was decided, checked with
`aws eks describe-cluster-versions` and not assumed.

**1.36 because it is what the lab runs.** Every manifest and chart in this project has been
proven on it. The newest version is the least tested by anyone, and the charts we depend
on tend to trail it.

**The support setting is STANDARD, stated explicitly.** AWS supports a version at the
normal price for about fourteen months. After that the default is to keep the cluster
running on "extended support" at roughly six times the control plane price, about 438 USD
a month instead of 73. With STANDARD, AWS upgrades the cluster instead. A version choice
has an expiry date, and this setting makes missing it an upgrade and not a bill.

### The API endpoint: private for workers, narrow for everyone else

The endpoint is the address of the API server, the thing `kubectl` talks to. Left alone,
the provider makes it reachable from the whole internet and gives the workers no private
path, so they talk to their own control plane out through the NAT gateway and back.

**Private access is on**, so workers reach the API inside the network.

**Public access is on, restricted to a listed address range.** Engineers work from home
and there is no VPN in this design yet, so a private-only endpoint would lock everyone
out. Credentials are one lock. Limiting who can reach the door at all is a second, so that
a leaked key is useless from anywhere else.

The range in the configuration, `203.0.113.0/24`, is a stand-in reserved for
documentation. A real deployment would use the address the VPN or office comes out of.

### Worker counts

**Production keeps at least 3**, one per zone. Fewer would leave a zone empty at the
quietest hour and make "three zones" a claim on paper.

**Production's maximum of 9 is a guess.** Traffic rises elevenfold at shift changes, but
machines at the quiet hour are mostly idle, so machines do not rise elevenfold. The real
figure comes from a load test that has not been run.

**Staging and development sit at 1** when idle, because nobody's payroll depends on them.

### Settings with no default

The worker minimum and maximum and the API address range have no default value. Leaving
one out is an error. A default is a decision made on behalf of someone who was not asked,
and these three differ by environment or carry security weight, so the caller must state
them.

### Two roles, each as narrow as its job

Nothing in AWS may act without a role. The control plane's role can only be worn by the
EKS service. The workers' role can only be worn by EC2 machines, and carries three
permission lists: join the cluster, give pods addresses from the subnet, and pull
container images.

### Terraform sets the starting count, then lets go of it

The workers start at the minimum. An autoscaler will move the count through the day.
Terraform is told to ignore that one number after creation, because otherwise an unrelated
`apply` during the Monday rush would put the count back to the minimum. This is the rule
from ADR-0017, one owner per thing, applied to a single field.

## Consequences

### Positive

**The September outage has no equivalent here.** The part of the cluster that failed in
the lab is the part AWS runs.

**Three settings the provider would have chosen silently are now chosen on purpose**: an
internet-wide API endpoint, no private path for workers, and extended support. All three
were found by reading the first plan.

**What was learned in the lab carries over**, because the version matches.

### Negative

**None of this has been built.** A plan confirms the configuration is well formed. It does
not confirm that workers join or that pods start.

**A plan does not check that a version exists.** That was checked separately, by asking
AWS.

**There is no autoscaler yet.** The node group has a minimum and a maximum, and nothing in
this design moves the count between them. Until one is added, the cluster stays at the
minimum.

**Pods have no identities of their own.** Every pod on a worker shares that worker's role.
Giving individual pods their own narrow roles is the standard fix and is not designed yet.

**Worker size is unmeasured.** A t3.large holds about 35 pods under AWS's networking
plugin, because each pod takes a real address and a machine can only carry so many. Whether
that suits ShiftPilot is unknown until the application exists.

**The public endpoint still exists.** Narrowed, not removed. Private-only is the stronger
position and needs a VPN this design does not have.

**684 USD a month is the floor across three environments** before a single request is
served, against a budget of 2,500.

## Revisit when

**Version 1.36 is within a few months of leaving standard support.** Plan the upgrade
before AWS performs it.

**A VPN exists.** Then the public endpoint can be switched off.

**A load test has been run.** Replace the maximum of 9 and the worker size with measured
numbers.

**The application layer is designed**, which is when pod identities and the autoscaler stop
being optional.
