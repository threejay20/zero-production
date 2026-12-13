# ADR-0026. Disruption budgets, and why maxUnavailable

**Status:** Accepted, built and measured in the lab
**Decided:** 2026-12-13
**Related:** ADR-0009 (readiness probes, which recorded this gap in its own consequences), ADR-0013 (Argo CD owns `kubernetes/`), ADR-0024 and ADR-0025 (Karpenter, which is what made this urgent)

## Context

ADR-0009 made readiness probes mandatory and then wrote down its own limit:

> A readiness probe answers "is this component working", not "can a user complete
> a request".

ADR-0025 turned that limit into a cost. Karpenter consolidates nodes every
evening, replaces them after thirty days, and rolls them during upgrades. Pods
move on purpose, several times a day, on on-demand machines as readily as on
Spot. What happens to a request during one of those moves stopped being a
theoretical question.

Nobody knew the answer, so it was measured rather than argued about.

### What was measured

Two replicas of the `web` workload. A steady ten requests a second from inside
the cluster, 600 requests over sixty seconds, with the disruption applied about
forty-five seconds in.

| Run | Disruption | Failures |
| --- | --- | --- |
| 1 | One pod deleted, with the two pods on different nodes | 0 of 600 |
| 2 | Both pods moved onto one node, then that node drained | 12 of 600 |
| 3 | Identical to run 2, with a budget in place | 0 of 600 |

Run 1 was too gentle to show anything, and knowing why matters. The surviving
replica was on the other node, every request was its own short-lived connection,
and the workload answers in about a millisecond, so almost nothing was ever in
flight when the pod went away.

Run 2 is the real baseline. Twelve failures inside a window of about 1.2
seconds. Eleven reported `Connection refused` and one reported a timeout, and
those are two different faults.

The eleven are explained by a rule kube-proxy writes whenever a Service has no
ready pods behind it, confirmed on this cluster:

```
-A KUBE-SERVICES -d <clusterIP>/32 ... "<namespace>/<service> has no endpoints"
   ... -j REJECT --reject-with icmp-port-unreachable
```

Kubernetes answers on behalf of a Service it knows is empty, refusing
immediately rather than dropping the packet. That is why the failures came back
instantly instead of hanging until the client gave up.

Run 2's drain evicted both pods back to back with no pause, because nothing in
the cluster said it should not.

## Decision

Every workload in this cluster that serves requests declares a
PodDisruptionBudget, and the budget uses `maxUnavailable` rather than
`minAvailable`.

The first one is `kubernetes/web-pdb.yaml`:

```yaml
apiVersion: policy/v1
kind: PodDisruptionBudget
metadata:
  name: web
spec:
  maxUnavailable: 1
  selector:
    matchLabels:
      app: web
```

It is applied by Argo CD from git, not with `kubectl apply`, per ADR-0013.
Anything hand-applied to an object in that folder is undone by self-heal, which
this project learned the hard way during these runs: a `kubectl scale` to zero
was reverted within seconds while the cluster was being inspected.

### Why maxUnavailable

`minAvailable` states how many pods must remain. `maxUnavailable` states how
many may be gone at once. At two replicas both permit exactly one eviction, so
they appear interchangeable. They diverge when the replica count changes, and
the divergence is not symmetric.

With `minAvailable: 1`, a workload scaled down to a single replica permits zero
evictions. A drain of that node retries forever and never finishes. A node that
cannot be drained cannot be patched, upgraded, or consolidated, and the symptom
is a command that hangs with no error to search for.

With `maxUnavailable: 1`, the same workload permits the drain to take its only
pod, and the service is unavailable for the seconds until a replacement is ready
elsewhere.

So the choice is which failure is preferable: an operation that cannot complete,
or a service that briefly cannot serve. This platform has one engineer, no
on-call rotation, and single-replica workloads only in environments that are by
definition not production. A silently stuck drain is the worse outcome here.

### What the budget actually does

An eviction is a request, not an order. It goes through the Eviction API, which
checks every budget covering the pod and refuses the request if granting it
would breach the floor. `kubectl drain` then retries in a loop rather than
failing. Run 3's output:

```
evicting pod default/web-...-ltlvw
evicting pod default/web-...-99mmw
error when evicting pods/"web-...-ltlvw" (will retry after 5s): Cannot evict pod
  as it would violate the pod's disruption budget.
pod/web-...-99mmw evicted
evicting pod default/web-...-ltlvw
error when evicting pods/"web-...-ltlvw" (will retry after 5s): Cannot evict pod
  as it would violate the pod's disruption budget.
evicting pod default/web-...-ltlvw
pod/web-...-ltlvw evicted
node/zp-w-1 drained
```

Drain asked for both at once, because it does not consult the budget itself. One
request won the race and was granted. The other was refused twice, five seconds
apart, while a replacement started on the other node and passed its readiness
probe. The drain took roughly ten seconds longer than it did without a budget,
and the service never dropped below one ready pod.

### The other half, which is not a platform problem

The budget closes the window where a Service has no pods. It does nothing for a
request already being served by the pod that is going away. That is graceful
shutdown, and the question is what a container does when it is told to stop.

Kubernetes sends a signal to process one inside the container, waits
`terminationGracePeriodSeconds` (thirty by default), then sends `SIGKILL`, which
nothing can catch. Graceful shutdown is a window, not a promise.

The signal sent is `SIGTERM` unless the image declares otherwise. This image
does declare otherwise, which was checked rather than assumed:

```
$ sudo k3s crictl inspecti docker.io/library/nginx:alpine | grep -i stopsignal
        "StopSignal": "SIGQUIT",
          "created_by": "STOPSIGNAL SIGQUIT",
```

So Kubernetes sends `SIGQUIT`, which nginx documents as graceful: workers close
their listen sockets and continue serving existing clients until those finish.

**The lab workload therefore has all three protections, and only two of them
were put there deliberately.** The third arrived from the people who maintain
the nginx image, it has been true the whole time, and nobody here could have
said so before 13 December.

That matters because it does not generalise. A signal has no inherent meaning.
`SIGQUIT` is graceful for nginx because nginx contains code that catches it; the
operating system's default for `SIGQUIT` is to terminate and dump core, so
copying `STOPSIGNAL SIGQUIT` into another image would make things worse. And the
signal only helps if it reaches the right process: an image whose command runs
through a shell leaves the shell as process one, a plain shell does not pass
signals to its children, and the application hears nothing before it is killed.

### The rule this creates

Every application image deployed to this platform must handle its own shutdown.
Specifically it must catch the signal it is sent, stop accepting new work,
finish what it is already holding, and exit inside the grace period. The image
must also be built so the signal reaches the application rather than a shell
wrapper.

This is the same kind of standard as ADR-0009's requirement that every workload
declares a readiness probe. It cannot be supplied by Terraform, by Kubernetes or
by this platform. Only the application can do it, so it is written down here as
a condition of being deployable rather than discovered on the day ShiftPilot
ships.

## Alternatives rejected

| Option | Why not |
| --- | --- |
| `minAvailable: 1` | Identical behaviour at two replicas, but it permits zero evictions at one replica, which hangs a drain indefinitely. The failure is silent and the recovery is to notice and delete the budget |
| A percentage, such as `minAvailable: 50%` | Scales with the replica count, which is attractive, but percentages for `minAvailable` round up, so three replicas would require two available and the behaviour changes without anyone editing the file |
| No budget | Measured at 12 failures in 600. Rejected on the evidence |
| Anti-affinity instead of a budget | A different protection, not a substitute. Anti-affinity stops two pods sharing a node, so no single drain reaches both. A budget limits how many go at once however they are placed. Both are wanted; the Karpenter chart ships both for itself. Anti-affinity is not yet written here |
| Applying it with `kubectl apply` | Argo CD owns that folder and would revert it. It goes through git |

## Consequences

Drains take longer and the delay is visible. About ten seconds here, which is
one readiness probe cycle plus the five second retry interval. On a larger
Deployment, a drain now takes roughly the replacement time multiplied by the
number of pods it has to move.

A budget governs voluntary disruption only. A drain, a consolidation, an
upgrade. It does nothing when a node loses power or a Spot machine is reclaimed,
because there is nothing to refuse.

**It does not protect a request that is already in flight.** This is the
important limit. The budget controls how many pods are removed, not how any one
of them is removed. The pod it permits to go still goes immediately, and
whatever it was serving dies with it. That is the twelfth failure in run 2, the
one that timed out rather than being refused, and nothing added here addresses
it.

The test is nearly blind to that remaining failure. This workload answers in
about a millisecond, so at ten requests a second a pod is mid-request roughly
one percent of the time, and the expected number of requests caught in flight
during a one second disruption is close to zero. A real API call writing to a
database takes a few hundred milliseconds and would be caught a third of the
time. **Run 3's zero is evidence that the no-endpoints window closed, and is not
evidence that in-flight requests survive.**

A budget whose selector matches no pods is not an error. It is accepted,
reports happily, and protects nothing. The selector must match the pod template
labels, not the Deployment's name.

A budget that is too strict blocks the platform from doing its job. Karpenter
honours budgets during consolidation, so a budget that never permits a
disruption prevents nodes being reclaimed, which shows up as a bill rather than
an outage.

## How this maps to the production architecture

Identically. PodDisruptionBudgets are a core Kubernetes object and behave the
same on EKS.

What changes is who is doing the disrupting. Here it is a person typing
`kubectl drain`. On EKS it is Karpenter consolidating at the end of the day,
node expiry after thirty days, and AWS performing operations on its own
schedule. The budget is consulted every time, without anyone being present, so
getting it wrong is noticed later and by someone else.

That cuts in both directions, and ADR-0025's five minute consolidation delay
exists because of the half this record does not fix.

## Revisit when

**ShiftPilot exists**, at which point the shutdown rule above stops being a
standard on paper and has to be verified against a real application. Python
under a production server is a different question from nginx, and the first
thing to check is whether the signal reaches the application at all.

**A pre-stop delay is considered.** Graceful shutdown handles requests already
running. It does not handle a connection that arrives in the gap between
kube-proxy still routing to a pod and that pod closing its listen socket. No
such failure was observed in run 3, but the sample was about ten requests, which
is too small to conclude anything.

**The load generator can produce slow requests**, which is what would make the
in-flight failure visible at all. Until then this test cannot measure the thing
that is still broken.

**Anti-affinity or topology spread is added**, which prevents the situation
rather than limiting it.

**A workload here runs more than two replicas**, at which point whether one
unavailable is still the right number is worth asking again.
