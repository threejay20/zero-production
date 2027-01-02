# ADR-0032: Closing the capacity shortfall on zp-w-1

Date: 2027-01-02

Status: Accepted

## Context

With the broker deployed, zp-w-1 had reserved 2156 MiB of its 2478 MiB allocatable memory,
leaving 322 MiB. Object storage, the API and the worker were still to come, needing roughly
700 MiB reserved honestly, plus 192 MiB for the second database instance already owed under
ADR-0030.

Two measurements taken the same day showed the existing reservations were badly overstated.
The broker requested 256Mi and used 120Mi. The database requested 256Mi and used 76Mi. A
request is a reservation the scheduler honours whether or not it is used, so 320 MiB of
reservable space was being held by nothing.

zp-cp-1 appeared to have room and did not. The scheduler reported 576 MiB reserved out of
2504, or 23 per cent, while the node was using 75 per cent of its memory. The gap is the K3s
server process itself, which holds the API server, the scheduler, the controller manager and
etcd outside Kubernetes and is therefore absent from the scheduler's arithmetic entirely.
Placing work there on the strength of the scheduler's figure would exhaust the machine, and
the first casualty could be etcd, which took the control plane down once already on
2026-09-15 through disk contention on that same node.

Across the whole cluster, the sum of every pod's memory was about 1811 MiB against 3762 MiB
reported in use by the two nodes. Less than half of what the machines consume is inside a
pod.

Both virtual machines were found to be allocated 2560 MB, not the 2048 and 1536 recorded in
earlier notes. The machines had been grown at some point and the record was never updated.

## Decision

Two changes together.

Raise zp-w-1 from 2560 MB to 3584 MB, taking the laptop's virtual machine allocation from
5 GB to 6 GB of its 16 GB.

Cut the two measured reservations to match reality with a margin: the broker from 256Mi to
160Mi against a measured 120Mi, and the database from 256Mi to 192Mi against a measured 76Mi.
The database is cut less than the measurement would allow because 76 MiB is an idle database,
`max_connections` is 40, and each backend costs memory, so the figure under load is higher
and is not yet known.

Leave Prometheus and Grafana alone. Between them they hold 781 MiB of pod memory and are the
obvious place to look for savings, and Grafana's request was set in October after five
out-of-memory kills in one morning. A number arrived at by being wrong twice is not a number
to adjust on a hunch.

## Alternatives rejected

| Option | Why not |
| --- | --- |
| Right-size and trim the observability stack, no growth | Costs no laptop memory, and would have cut Prometheus retention and stopped Grafana when idle. Rejected because Grafana's request was set from real crashes, and because it leaves almost no margin, which makes the worker's appetite for resizing photographs a live danger rather than a budgeted one |
| Add a third node, zp-w-2 | The only option that creates a genuinely second place for work, making node failure and rescheduling demonstrable rather than theoretical. Rejected on efficiency: a new machine spends roughly 350 MB on the K3s agent and another 150 on its own kernel before running anything, so a quarter of it is overhead |
| Place work on zp-cp-1 | The scheduler would allow it and the machine cannot take it. Also the inverse of the production design, where the control plane is not a machine we own at all |
| Measure every remaining component before deciding | Refuses to act on estimates, which is defensible given that two estimates came in at half and one at double. Rejected because the wall would likely be hit mid-deployment, and because the growth is reversible in one command |

## Consequences

**Reservable space went from 322 MiB to roughly 1506 MiB.** Reserved memory fell from 87 per
cent to 80 per cent through right-sizing alone, then to 57 per cent once the machine was
larger. Overcommitment on limits fell from 261 per cent to 185 per cent as a side effect.
Available memory on the node went from 512 MB to 1466 MB, and the laptop still reported 6.38
GB free with both machines running.

**Both pods had to be replaced.** A running container's reservation cannot be changed, so
changing the number means a new pod. With one database instance that is a brief outage, taken
deliberately while the database holds nothing that matters.

**Cutting a request raises the chance of eviction.** Kubernetes evicts pods that are using
more than they reserved when a node comes under memory pressure, so both the broker and the
database are now easier targets than they were, and a broker holding undelivered messages is a
poor thing to evict. The correct answer is a PriorityClass rather than a reservation inflated
to act as a safety margin. Gap 77.

**The laptop is now carrying 6 GB of virtual machines.** Windows 11 and a browser take what
they take. A further increase is possible and is not free, and the next component that does
not fit should be met with a measurement rather than another gigabyte.

## How this maps to the production architecture

None of this exists on a managed cluster in the same shape. Amazon runs the EKS control plane
on machines that are not yours, so the invisible consumer that makes zp-cp-1 look empty has no
equivalent, and every node you pay for is available for your own work.

Growing a node becomes changing an instance type in a node group, or letting Karpenter pick a
size, and is a rolling replacement rather than a shutdown. The right-sizing half of this
decision maps across unchanged and matters more there, because on AWS over-reserved memory is
billed for whether or not it is used, and the usual tool for finding it is the Vertical Pod
Autoscaler in recommendation mode rather than two readings taken by hand.

The habit is what transfers. Measure settled, reserve what was measured plus a margin, and
record the measurement next to the number so the next person knows whether it was observed or
guessed.

## Revisit when

Object storage, the API and the worker are deployed and measured, which turns every figure
above marked "roughly" into a real one.

The second database instance is added.

A component does not fit. The answer at that point is a measurement and then a choice between
trimming, a third node, and more laptop memory, in that order.
