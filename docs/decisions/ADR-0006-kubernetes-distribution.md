# ADR-0006. K3s with embedded etcd, and two conveniences switched off

**Status:** Accepted
**Decided:** 2026-09-03
**Recorded:** 2026-09-07, retroactively
**Related:** ADR-0005 (virtualisation platform), ADR-0007 (node network design), ADR-0009 (probes and resource requests)

## Context

Kubernetes comes in several packagings. This environment needs one that fits the available
hardware while still behaving like the cluster the company will run on AWS, because
**anything true only in this cluster is worse than useless.** It becomes a confident wrong
answer during an incident.

Measured workload capacity on 2026-09-07 is 2242 MB, split 1168 MB on zp-cp-1 and 1074 MB
on zp-w-1. That has to carry an ingress controller, a monitoring stack, a GitOps
controller and application workloads, and it has to be broken deliberately and repeatedly.

## Decision

K3s v1.36.4+k3s1, a server on zp-cp-1 and one agent on zp-w-1. Four sub-decisions made
together because the same constraints drove them.

| Choice | Flag | Why |
| --- | --- | --- |
| K3s | | Small, complete, and conformant, so the API behaves as production does |
| Embedded etcd | `--cluster-init` | The datastore every production cluster runs |
| Traefik off | `--disable=traefik` | The ingress controller is a decision this platform makes, not one a distribution makes for it |
| servicelb off | `--disable=servicelb` | Hides the defining constraint of bare metal, which is that there is no load balancer to call |

Measured after installation, 2026-09-07: 799 MB used on the server, 389 MB on the agent.

**The datastore choice costs memory on purpose.** K3s defaults to SQLite, which is lighter.
A restore procedure written against SQLite would not apply to any cluster this company
runs, and backup, restore, quorum and datastore failure are operations this platform has to
support.

## Alternatives rejected

| Option | Why not |
| --- | --- |
| kubeadm | Builds certificates, etcd bootstrapping and control plane assembly by hand, which is the real gap this choice creates. Rejected on memory, because the control plane components run as separate processes at roughly double the overhead, and on time, because the early work is with the installer rather than with the platform |
| MicroK8s | Comparable footprint and genuinely easy. Rejected because snap confinement puts a layer between an operator and the processes being debugged, and its addon workflow has no equivalent on any other cluster |
| kind or k3d | Cheapest of all, already rejected in ADR-0005: containers sharing one kernel are not nodes |
| Managed EKS | The production target, and what this environment is measured against. Rejected for pre-production because a managed control plane removes the node and control plane work this environment exists to cover, and because **failure testing has to be free to be routine** |
| K3s default SQLite datastore | Saves memory the cluster does not have, at the cost of every datastore operation above |
| Keep Traefik | Perfectly good software. Rejected because ingress-nginx holds the larger share of real deployments and its annotations are what existing manifests assume |
| Keep servicelb | Gives a working `type: LoadBalancer` immediately, by pretending a load balancer exists. MetalLB is the honest answer to the same problem |

## Consequences

**The Kubernetes API is genuine.** K3s passes the upstream conformance suite, so every
manifest, controller behaviour, RBAC rule and kubectl workflow is the real thing.

**K3s is not upstream Kubernetes, and the differences are not all cosmetic.** It bundles
kube-router for NetworkPolicy, which **rejects** blocked traffic. Calico and Cilium, which
a production cluster is more likely to run, **drop** it. The symptom is "connection
refused" here and a timeout there. A debugging heuristic taken from this cluster was wrong
the first time it was applied, on 2026-09-04. Every such difference is a trap and they will
not all be found in advance.

**Embedded etcd costs memory on a budget with none spare.** The commonly cited figure is
about 200 MB over SQLite. *That comes from K3s documentation and has never been measured on
this hardware*, and measuring it honestly would need two full installs on a scratch node
for a number true only of an empty cluster. Treat it as an order of magnitude, not a fact.

**One server node is one etcd member, which is a quorum of one.** This is not high
availability and must never be described as such. If zp-cp-1's disk is lost, the cluster is
lost. `--cluster-init` makes it possible to add servers later; it does not make this
cluster redundant today.

**K3s performs the bootstrapping work invisibly**: certificate authority creation, kubelet
bootstrap tokens, static pod manifests for the control plane, and the order those
components come up in. Nobody here has had to do any of it, which is a real gap and needs
closing separately.

**Nothing is reachable from outside until further work is done.** With servicelb off, a
`type: LoadBalancer` Service sits pending forever. Intended, and still a cost: MetalLB
carries 60 MB in the core profile as a direct result.

K3s is packaged by SUSE rather than the Kubernetes project, which is a supply-chain
consideration for a production decision and not material at this scale.

## How this maps to the production architecture

Most of this decision disappears on EKS, and knowing which parts disappear is the useful
output.

The control plane becomes AWS's responsibility, so there is no `--cluster-init`, no etcd to
size or back up, and no single-member quorum. servicelb has no equivalent question, because
the AWS Load Balancer Controller provisions a real load balancer and MetalLB is not needed.
Networking changes shape entirely: the VPC CNI gives every pod a real VPC address instead
of flannel's overlay, trading a 254-pods-per-node ceiling for network interface limits per
instance type and the risk of exhausting a subnet. **NetworkPolicy stops being free**,
because the VPC CNI does not enforce it, so Calico or Cilium becomes an explicit addition
with different drop-versus-reject behaviour from this cluster.

Everything above the API carries over unchanged: manifests, controllers, probes, rollout
behaviour, RBAC, GitOps, and the operational procedures built on them.

## Revisit when

Physical RAM is upgraded past 16 GB. A second and third server would make etcd a genuine
three-member quorum, changing the honest description from "one control plane node" to
"tolerates one control plane failure". **The single largest resilience upgrade available
on this hardware.**

A second K3s-specific difference produces a wrong conclusion. One has already been logged;
a pattern of them would mean the distribution is actively misleading us.

The platform needs a cluster assembled without a distribution's help, which this decision
creates a gap in and does not close.
