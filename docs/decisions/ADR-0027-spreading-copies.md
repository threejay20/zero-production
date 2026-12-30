# ADR-0027. Spreading copies across machines

**Status:** Accepted, built and observed in the lab
**Decided:** 2026-12-30
**Related:** ADR-0013 (Argo CD owns `kubernetes/`), ADR-0019 (three zones in production), ADR-0024 (Karpenter, whose own chart ships both mechanisms), ADR-0026 (the disruption budget, which this sits beside)

## Context

ADR-0026 measured what happens when both copies of a workload are removed at
once: twelve failures in six hundred requests, inside a window of about 1.2
seconds. A disruption budget fixed that by limiting how many may go at a time.

It did not address how both copies came to be on one machine in the first place.
On 1 December they were on different nodes, and nothing in the Deployment
required that. The scheduler spreads by preference when nothing else is pulling,
and a preference is not a promise. After a node restart, or while one node is
cordoned, or when memory is tight on one side, both can land together. That is
the state the twelve failures came from, and it was reached deliberately in
testing by cordoning one node.

Two mechanisms express "do not put these in one place", and they describe the
problem from opposite ends. Pod anti-affinity is a rule about neighbours: do not
place me where a pod matching this description already is. Topology spread is a
rule about shape: keep the count of these pods even across whatever a given
label groups.

## Decision

A topology spread constraint on the `web` pod template, applied through git so
Argo CD owns it:

```yaml
topologySpreadConstraints:
  - maxSkew: 1
    topologyKey: kubernetes.io/hostname
    whenUnsatisfiable: ScheduleAnyway
    labelSelector:
      matchLabels:
        app: web
```

Topology spread rather than anti-affinity, because the mechanism takes a label.
`kubernetes.io/hostname` groups machines; `topology.kubernetes.io/zone` groups
availability zones. The production version of this rule is the same four lines
with one word changed, which is what ADR-0019's three-zone design needs.

### Soft in the lab, hard in production

`whenUnsatisfiable` has two values and the choice is not a matter of taste.
`DoNotSchedule` leaves a pod in `Pending` rather than break the rule.
`ScheduleAnyway` places it and breaks the rule.

**The strength has to match how many places there are to put pods.** This
cluster has two nodes and runs two replicas, which is zero slack. A rolling
update creates a replacement before removing an old pod, so for a moment three
`web` pods want to exist. Under `DoNotSchedule` the third has nowhere to go, it
stays `Pending`, the Deployment waits for it to become ready, and the rollout
stops indefinitely with the old version still serving. Nothing fails and nothing
proceeds, and the cause is a scheduling rule in a different part of the file
from the thing that appears stuck.

Production has three zones and therefore the slack, so the production form is
`DoNotSchedule` keyed on zone.

### What was observed

Both pods were forced onto one node by cordoning the other, then the cordon was
removed and both nodes were schedulable again.

```
web-c848b4668-k8n46   1/1   Running   81s   zp-w-1
web-c848b4668-k9d74   1/1   Running   12m   zp-w-1
```

They stayed. Nothing moved them back, and nothing would have.

Separately, when both pods were deleted with both nodes free, the replacements
landed one per node.

So the rule steers placement and does not repair it. **The family these
constraints belong to is named `IgnoredDuringExecution`, and that is exactly
what it means:** the rule is consulted while a pod is being placed and never
consulted again.

**One honest limit on that evidence.** On a two-node cluster the default
scheduler already prefers the emptier node, so this observation cannot separate
the constraint from behaviour that would have happened anyway. What the
constraint buys here is that the intent is declared rather than inherited from a
default that may change, and that the same block becomes a zone rule in
production. On two nodes it is largely a statement of intent. On three zones it
is load-bearing.

## Alternatives rejected

| Option | Why not |
| --- | --- |
| Pod anti-affinity on hostname | Separates machines and nothing else. Topology spread takes a label, so the same rule covers zones by changing one word. Not wrong, and the Karpenter chart uses both for its own controller |
| `DoNotSchedule` in the lab | Wedges rolling updates, as described above. Workable with the Deployment told to remove before it adds, which means running on a single replica during every update and keeping two settings in step. Rejected as two things to get wrong instead of one |
| `ScheduleAnyway` in production | Makes the rule advisory where it matters most, which undoes part of the reason ADR-0019 chose three zones |
| Relying on the budget alone | The budget limits how many pods are removed at once. It has no opinion on where they are, so co-location stays reachable |
| A descheduler, now | The component that would actually repair a violated spread. Rejected for now rather than dismissed; see the consequences |

## Consequences

**A violated spread persists indefinitely.** This is the main thing to know
about what was built. Both copies can still end up on one machine, and once they
are there nothing in this cluster moves them. The exact state that produced
twelve failures in ADR-0026 remains reachable, which means **the budget is still
doing the real protective work and this record does not replace it.**

**Nothing repairs drift, and the component that would is not installed.** A
descheduler evicts pods so they are rescheduled somewhere better. Eviction is a
voluntary disruption, so a descheduler would be governed by ADR-0026's budget,
which is a pleasing interlock and also a reason to think carefully before adding
one to a two-node cluster.

**The label selector is separate from the Deployment's own.** It decides which
pods are counted in the skew arithmetic, not which pods are owned. Pointed at
the wrong set, the constraint balances pods that have nothing to do with this
workload, and nothing reports an error.

**Changing the pod template triggers a rolling update.** Applying this replaced
both pods and produced a new ReplicaSet. Expected, and worth remembering as the
cost of any edit to that block.

## How this maps to the production architecture

The same object, with two words different: `topology.kubernetes.io/zone` as the
key, and `DoNotSchedule` as the strength. Three zones give the slack that two
nodes do not.

Karpenter's own chart already does this for its controller, combining a pod
anti-affinity on hostname with a zone spread set to `DoNotSchedule`. That is the
shape to copy when a workload genuinely must not share a failure domain, and the
reason it can afford the hard form is that it runs on the managed node group
described in ADR-0024, which has three nodes across three zones.

## Revisit when

**A descheduler is considered**, which is the only thing that closes the gap
between "placed well" and "stays placed well".

**Production exists**, at which point the zone form is written and the hard
strength becomes available.

**A workload runs more replicas than there are nodes or zones**, which breaks
the assumption that even spreading is achievable at all and changes what
`maxSkew` should be.
