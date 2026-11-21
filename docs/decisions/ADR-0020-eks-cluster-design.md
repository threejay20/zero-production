# ADR-0020. Kubernetes on AWS: what we rent and what we still run

**Status:** Accepted, amended by ADR-0024
**Decided:** 2026-11-13
**Related:** ADR-0006 (Kubernetes distribution), ADR-0017 (Terraform and who owns what), ADR-0019 (AWS network)
**See also:** `docs/postmortems/2026-09-15-control-plane-restart.md`

## Context

A Kubernetes cluster has two halves. The control plane makes the decisions: the API
server, the scheduler, and etcd. The workers are the machines the application runs on. In
the lab we run both. On EKS, AWS runs the control plane and we run the workers.

On 2026-09-15 the lab's control plane restarted because etcd, on a virtual machine with
2.5 GB of memory, became too slow to renew its leases, and finding out why took an
afternoon in the systemd journal. **On EKS that incident is not ours to have.** AWS runs
the API server and etcd across three zones, backs it up, patches it and replaces it when
it fails, for about 73 USD a month per cluster.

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

Written as Terraform, checked against a real AWS account, never built.

## Decision

One module, `terraform/aws/modules/eks`, called by all three environments. It plugs into
the network module through one line: the cluster and its workers go in the private subnets
that module hands out.

| | Production | Staging | Development |
| --- | --- | --- | --- |
| Kubernetes version | 1.36 | 1.36 | 1.36 |
| Workers, minimum | 3 | 1 | 1 |
| Workers, maximum | 9 | 2 | 3 |
| Worker size | t3.large | t3.large | t3.large |
| Resources planned, with the network | 39 | 28 | 28 |
| Monthly floor if built | 352 USD | 166 USD | 166 USD |

**Version 1.36 because it is what the lab runs**, so every manifest and chart here has been
proven on it. AWS offered 1.31 to 1.37 on the day this was decided, checked with
`aws eks describe-cluster-versions` rather than assumed. The newest version is the least
tested by anyone and the charts we depend on tend to trail it.

**The support setting is STANDARD, stated explicitly.** AWS supports a version at the
normal price for about fourteen months, after which the default is extended support at
roughly six times the control plane price, about 438 USD a month instead of 73. With
STANDARD, AWS upgrades the cluster instead. **A version choice has an expiry date, and this
setting makes missing it an upgrade rather than a bill.**

**Private API access is on**, so workers reach the API inside the network. Left alone the
provider gives them no private path, so they would talk to their own control plane out
through the NAT gateway and back.

**Public API access is on, restricted to a listed range.** Engineers work from home and
there is no VPN in this design, so private-only would lock everyone out. Credentials are
one lock; limiting who can reach the door is a second, so a leaked key is useless from
anywhere else. The range in the configuration, `203.0.113.0/24`, is a stand-in reserved for
documentation.

**Production keeps at least 3 workers**, one per zone, so that "three zones" is not a claim
on paper. **Production's maximum of 9 is a guess**: traffic rises elevenfold at shift
changes, but machines at the quiet hour are mostly idle, so machines do not rise
elevenfold. The real figure comes from a load test that has not been run.

**The worker minimum, maximum and API range have no default value.** Leaving one out is an
error. A default is a decision made on behalf of someone who was not asked, and these three
differ by environment or carry security weight.

**Terraform sets the starting worker count then lets go of it**, via `ignore_changes` on
that one field, because otherwise an unrelated apply during the Monday rush would put the
count back to the minimum. One owner per thing, from ADR-0017, applied to a single field.

## Alternatives rejected

| Option | Why not |
| --- | --- |
| Run our own control plane on EC2 | Reproduces exactly the failure of 2026-09-15 and the work that followed it, for the one component AWS runs well |
| The newest version, 1.37 | Least tested by anyone, and the charts this project depends on trail it |
| Leave the support setting at its default | EXTENDED, which silently turns a missed upgrade into roughly 438 USD a month |
| A private-only API endpoint | Stronger, and needs a VPN this design does not have |
| Let Terraform own the worker count | An unrelated apply during a busy hour would scale the cluster back down |

## Consequences

**The September outage has no equivalent here**, because the part that failed in the lab is
the part AWS runs.

**Three settings the provider would have chosen silently are now chosen on purpose**: an
internet-wide API endpoint, no private path for workers, and extended support. All three
were found by reading the first plan.

**What runs in the lab carries over**, because the version matches.

**None of this has been built.** A plan confirms the configuration is well formed. It does
not confirm that workers join or that pods start.

**A plan does not check that a version exists.** That was checked separately by asking AWS.

**There is no autoscaler.** *(Answered by ADR-0024, which chose Karpenter and changes the
node group from "the workers" to a small floor that holds the system components. Not yet
built, so the paragraph below is still true in practice.)* The node group has a minimum and a maximum and nothing moves
the count between them, so the cluster stays at the minimum.

**Pods have no identities of their own.** Every pod on a worker shares that worker's role.

**Worker size is unmeasured.** A t3.large holds about 35 pods under AWS's networking
plugin, because each pod takes a real address. Whether that suits ShiftPilot is unknown
until the application exists.

**The public endpoint still exists**, narrowed rather than removed.

**684 USD a month is the floor across three environments** before a single request is
served, against a budget of 2,500.

## Revisit when

Version 1.36 is within a few months of leaving standard support. Plan the upgrade before
AWS performs it.

A VPN exists, which is when the public endpoint can be switched off.

A load test has been run, which replaces the maximum of 9 and the worker size with measured
numbers.

The application layer is designed, which is when pod identities and the autoscaler stop
being optional.
