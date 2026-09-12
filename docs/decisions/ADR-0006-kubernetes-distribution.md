# ADR-0006. K3s with embedded etcd as the Kubernetes distribution

**Status:** Accepted
**Decided:** 2026-09-03
**Recorded:** 2026-09-07, retroactively
**Related:** ADR-0005 (virtualisation platform), ADR-0007 (node network design), ADR-0009 (readiness probes and resource requests)

## In plain language

This says which version of Kubernetes the lab runs, and what was deliberately switched
off.

Kubernetes comes in several packagings. This one, K3s, is a small complete version that
fits on a laptop while still being the genuine article, so what is learned here works
on a proper cluster.

One choice costs memory on purpose. K3s offers a simple built-in database for storing
the cluster's state, and a heavier one that every production cluster actually uses. We
took the heavier one, because practising a backup and restore against the simple one
would teach nothing that transfers anywhere.

Two conveniences were switched off so that the work they hide has to be done by hand:
the bundled web traffic router, and the piece that pretends there is a load balancer
when there is not.

The honest warning inside: this is not identical to what a large cluster runs, and one
of the differences has already led to a wrong conclusion while debugging.

## Context

The homelab runs Kubernetes across two virtual machines. Measured workload capacity on
2026-09-07 is **2242 MB**, split 1168 MB on zp-cp-1 and 1074 MB on zp-w-1. The cluster
has to carry, over the course of this project, an ingress controller, a monitoring
stack, a GitOps controller and a small number of application workloads. It also has to
be broken deliberately and repeatedly.

The purpose of the cluster is to teach Kubernetes that transfers to a managed cluster
on AWS. Anything learned here that is only true here is worse than useless, because it
is a confident wrong answer waiting to be given in an interview or an incident.

Four sub-decisions were made together and are recorded together because they were
driven by the same constraints.

## Decision

Run **K3s v1.36.4+k3s1**, with a server on zp-cp-1 and a single agent on zp-w-1.

1. **K3s** rather than kubeadm, MicroK8s or a managed cluster.
2. **Embedded etcd**, via `--cluster-init`, rather than K3s' default SQLite datastore.
3. **Traefik disabled**, via `--disable=traefik`.
4. **servicelb disabled**, via `--disable=servicelb`.

Measured cost after installation, 2026-09-07: 799 MB used on the server, 389 MB on the
agent.

## Consequences

### Positive

The Kubernetes API is genuine. K3s is CNCF-conformant and passes the upstream
conformance suite, so every manifest, controller behaviour, RBAC rule and kubectl
workflow learned here is the real thing.

Embedded etcd means the datastore is the one every production cluster runs. An etcd
backup and restore exercise produces a skill that applies to a real outage. The same
exercise against SQLite would produce nothing transferable.

Disabling Traefik and servicelb removes two conveniences that would have hidden two
important problems: choosing and configuring an ingress controller, and the fact that
bare metal has no load balancer. Both are now work we have to do, which is the point.

### Negative

**K3s is not upstream Kubernetes, and the differences are not all cosmetic.** Several
components are replaced with lighter equivalents, and at least one has already
produced a wrong lesson. K3s bundles kube-router for NetworkPolicy enforcement, which
**rejects** blocked traffic. Calico and Cilium, which a real cluster is more likely to
run, **drop** it. The observable symptom is "connection refused" here and a timeout
there. A debugging heuristic learned in this cluster was wrong the first time it was
applied, on 2026-09-04. Every such difference is a trap, and they will not all be
found in advance.

**Embedded etcd costs memory on a budget that has none spare.** The commonly cited
figure is roughly 200 MB over the SQLite datastore. *That figure comes from K3s
documentation and has never been measured on this hardware.* Measuring it honestly
would require two full K3s installs on a scratch node and would yield a number true
only for an empty cluster, so it has deliberately not been measured. Treat it as an
order of magnitude, not a fact.

**One server node is one etcd member, which is a quorum of one.** This is not high
availability and must never be described as such. If zp-cp-1's disk is lost, the
cluster is lost. `--cluster-init` makes it possible to add server nodes later; it does
not make this cluster redundant today.

**K3s hides the parts of cluster bootstrapping that interviews ask about.**
Certificate authority creation, kubelet bootstrap tokens, static pod manifests for the
control plane components, and the order in which the control plane comes up are all
handled invisibly. kubeadm makes an operator do these by hand. That gap is real and
will need closing separately.

**Nothing is reachable from outside the cluster until further work is done.** With
servicelb disabled, a Service of `type: LoadBalancer` sits in `<pending>` forever.
This is intended, and it is still a cost paid on the day it was chosen. MetalLB
carries 60 MB in the revised core profile as a direct result.

### Neutral

K3s is packaged and maintained by SUSE rather than by the Kubernetes project. That is
a supply-chain consideration for a production decision and is not material for a
homelab.

## Alternatives considered

| Option | Why rejected |
| --- | --- |
| kubeadm | The closest thing to building a cluster by hand, and it teaches certificates, etcd bootstrapping and control plane assembly properly. Rejected on memory: control plane components run as separate processes and the overhead is roughly double. Also rejected on time, because the early fights are with the installer rather than with Kubernetes. Worth revisiting as a standalone exercise once the memory budget allows |
| MicroK8s | Comparable footprint and genuinely easy. Rejected because snap confinement inserts an extra layer between an operator and the processes being debugged, and because its addon-driven workflow builds habits that do not transfer to any other cluster |
| kind or k3d | Cheapest of all, and already rejected in ADR-0005 for the same reason: containers sharing one kernel are not nodes, and node-level operations cannot be practised on them |
| Managed EKS | The actual target architecture, and the thing this lab is measured against. Rejected for the learning phase because a managed control plane removes exactly the node and control plane work this project exists to teach, and because a cluster that costs money per hour is a cluster nobody breaks on purpose |
| K3s default SQLite datastore | Saves memory the cluster does not have. Rejected because backup, restore, quorum and datastore failure are core operational skills, and practising them against SQLite teaches none of them |
| Keep Traefik | Works immediately and is perfectly good software. Rejected because ingress-nginx holds the larger share of real deployments and its annotation set is what job postings and existing manifests assume |
| Keep servicelb | Gives a working `type: LoadBalancer` out of the box. Rejected because it papers over the defining constraint of bare-metal Kubernetes, which is that there is no cloud load balancer to call. MetalLB exists because of that constraint and installing it is the lesson |

## How this changes on AWS

Most of this decision disappears on EKS, and knowing which parts disappear is the
useful output.

The control plane becomes AWS's problem. There is no `--cluster-init` decision, no
etcd to size, no etcd to back up, and no single-member quorum, because AWS runs it
across three Availability Zones and backs it up. servicelb has no equivalent question:
the AWS Load Balancer Controller provisions a real NLB or ALB, so `type: LoadBalancer`
works and MetalLB is not needed. Networking changes shape entirely, because the VPC
CNI gives every pod a real VPC address instead of flannel's overlay, which trades the
254-pods-per-node ceiling for ENI limits per instance type and the risk of exhausting
a subnet. NetworkPolicy stops being free: the VPC CNI does not enforce it, so Calico or
Cilium becomes an explicit addition, and its drop-versus-reject behaviour differs from
what this cluster does.

What transfers is everything above the API: manifests, controllers, probes, rollout
behaviour, RBAC, GitOps, and the operational habits.

## Revisit when

1. **Physical RAM is upgraded past 16 GB.** A second and third server node would make
   etcd a genuine three-member quorum and change the honest description of this
   cluster from "one control plane node" to "tolerates one control plane failure".
   That is the single largest realism upgrade available.
2. **A second K3s-specific behavioural difference produces a wrong conclusion.** One
   has already been logged. A pattern of them would mean the distribution is actively
   teaching the wrong thing, and the trade would no longer be worth it.
3. **Phase 12 requires a side-by-side comparison against EKS** and a K3s divergence
   prevents the comparison from being honest.
4. **Target roles start expecting kubeadm-level bootstrapping knowledge.** That is a
   gap this decision creates and does not close.
