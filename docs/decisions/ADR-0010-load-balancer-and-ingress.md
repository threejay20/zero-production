# ADR-0010. MetalLB and Traefik for external access

**Status:** Accepted
**Decided:** 2026-09-10
**Supersedes:** the ingress controller decision recorded in ADR-0006
**Related:** ADR-0006 (Kubernetes distribution), ADR-0007 (node network design), ADR-0009 (probes and resource requests)

## Context

ADR-0006 disabled K3s' bundled servicelb, so a `type: LoadBalancer` Service sits pending
forever. That was deliberate: bare metal has no cloud load balancer API to call. Nothing in
the cluster is reachable from outside until something fills the gap.

ADR-0006 also recorded the intention to install ingress-nginx, because it held the larger
share of real deployments.

**That reasoning is now obsolete.** The Kubernetes project retired ingress-nginx in March
2026. No further releases, no bug fixes, no security patches. Its announced successor,
InGate, is also end of life. This was found by checking the current version before writing
the install command rather than after.

A second thing changed underneath the original decision. The `Ingress` API is
feature-frozen. It is not deprecated and every existing cluster still runs it, but new work
goes into the **Gateway API**, now generally available at v1.6.

Measured workload capacity before this work: 2242 MB, split 1168 MB and 1074 MB.

## Decision

Two components, decided together because neither is useful alone.

### MetalLB v0.16.1, layer 2 mode

Installed from the upstream manifest, configured in `kubernetes/metallb/pool.yaml`.

| Setting | Value | Why |
| --- | --- | --- |
| Address pool | 192.168.56.20 to .30 | Verified against the live host-only adapter and the VirtualBox DHCP config. `.1` is the host, `.11` and `.12` the nodes, `.13` to `.19` reserved, `.101` to `.254` is the DHCP range and permanently avoided |
| Mode | Layer 2 | The lab has no BGP-capable router |
| `interfaces` | `enp0s8` | Pins advertisement to the host-only interface. Without it MetalLB may advertise on the NAT interface, where every node holds the identical 10.0.2.15 |

Memberlist needs TCP and UDP 7946 between nodes. Those ports were read off the live speaker
DaemonSet rather than assumed, and ufw rules added on both nodes. The metrics port 9120 was
deliberately **not** opened, because Prometheus scrapes it from the pod network, which an
existing rule already permits.

### Traefik, chart 41.5.0, app v3.7.13

Installed from the upstream Helm chart, not K3s' bundled add-on, which stays disabled.
Values in `kubernetes/traefik/values.yaml`.

| Setting | Value | Why |
| --- | --- | --- |
| Replicas | 1 | Memory budget. Not a production choice, see consequences |
| Service type | LoadBalancer | Takes a MetalLB address |
| Address | 192.168.56.21, via the `metallb.io/loadBalancerIPs` annotation | The front door needs a stable address because clients resolve it from a static hosts file. The annotation rather than the deprecated `spec.loadBalancerIP` |
| Resources | 50m CPU / 64Mi request, 192Mi limit | ADR-0009. The chart defaults to no requests at all |
| Access log | enabled, JSON | Immediately useful for seeing which rule matched |

**Ingress now, Gateway API later, on this same Traefik**, which implements both.
Introducing two unfamiliar routing APIs at once would leave no way to attribute a failure
to either, and Ingress is what every existing cluster runs today.

## Alternatives rejected

| Option | Why not |
| --- | --- |
| ingress-nginx | The original plan in ADR-0006. Retired March 2026. Its installation artifacts still work, **which makes it tempting and makes it worse**, because a platform built on an unmaintained controller invites exactly one question |
| Envoy Gateway | The most current choice, Gateway API native, and Envoy is the data plane behind most service meshes and cloud load balancers. Rejected on two counts: likely 250 to 400 MB against a 2012 MB budget, and it does not serve the Ingress API at all, so the cluster could not run what every existing deployment uses |
| K3s' bundled Traefik | Same software, zero effort. Rejected because its version and configuration are managed by K3s' auto-deploy mechanism rather than by us, so the version is not pinned in git and an upgrade is not a reviewable change |
| MetalLB in BGP mode | Genuine multi-node traffic distribution, and the mode real deployments use. Requires a BGP-capable router, and the lab network is a VirtualBox host-only adapter |
| NodePort only | Costs nothing and works. Rejected because it forces clients to know a node address and a five-digit port, and it dies with the node whose address was memorised |
| kube-vip, or Cilium's address management | Both viable, not evaluated in depth, because MetalLB is the reference implementation for this problem |

## Consequences

**The cluster is reachable from outside for the first time.** `http://shiftpilot.lab`
resolves to 192.168.56.21, Traefik matches the `Host` header against an Ingress rule and
forwards to the `web` Service. One address serves any number of services; adding an
application is a new Ingress resource, not a new load balancer.

**Traefik is far cheaper than the budget assumed**: 18 MB measured against 150 MB estimated
for ingress-nginx.

**Layer 2 mode elects a single announcing node.** All traffic for an address enters through
whichever speaker won the election, regardless of where the pods are. If that node dies
another takes over within seconds, so **failover is real**. Traffic is never spread across
nodes, so **load balancing across nodes is not**. An AWS Network Load Balancer has capacity
in every Availability Zone and genuinely distributes. This does not, and no document here
will claim otherwise.

**One Traefik replica is a single point of failure for every service behind it.**
Production wants at least two with a PodDisruptionBudget. A budget compromise, not a
design.

**MetalLB was installed from a manifest that sets no resource requests**, violating
ADR-0009. **Policy written in a document is not policy enforced by the cluster.** Direct
evidence for the LimitRange that ADR-0009 deferred.

**There is no DNS.** Every client wanting `shiftpilot.lab` needs a manual hosts file entry.
The same gap ADR-0007 recorded for the nodes.

**Helm hides what it installs.** The chart was rendered with `helm template` and read before
applying, which caught that the real keys are `service.spec.type` and `accessLog`, not the
more obvious `service.type` and `logs.access`. **A wrong key in a values file does not
error.** It is silently ignored and you get defaults while believing otherwise.

**Ingress is a feature-frozen API.** Time spent on it buys immediate relevance and no
future capability. An accepted trade, not a free one.

| Component | Estimated | Measured 2026-09-10 |
| --- | --- | --- |
| MetalLB controller | | 16 MB |
| MetalLB speaker, per node | | 19 MB |
| **MetalLB total** | 60 MB | **54 MB** |
| **Traefik** | 150 MB, for ingress-nginx | **18 MB** |

Node-level capacity fell from 2242 MB to 2012 MB, a loss of 230 MB, while the new pods
report 72 MB between them. **The sum of `kubectl top pod` understates what workloads cost a
node**, because each pod also brings container runtime bookkeeping, network namespaces and
page cache for its image. Budget from node measurements, not pod totals.

## How this maps to the production architecture

**MetalLB disappears entirely.** The AWS Load Balancer Controller watches Services and
Ingresses and provisions a real Network or Application Load Balancer through the AWS API.
No address pool, no ARP to answer, no announcing node to elect, and traffic genuinely
spreads across Availability Zones.

**The ingress controller question stays but changes shape.** An Application Load Balancer
can serve Ingress resources directly, in which case there is no in-cluster proxy at all.
Running Traefik behind a Network Load Balancer is also common, and buys portability and
richer routing at the cost of another hop.

**DNS and certificates stop being manual.** Route 53 driven by external-dns creates records
from Ingress hostnames, and ACM issues and renews certificates and terminates TLS at the
load balancer.

The concepts are identical at both scales: hostname and path routing, the separation
between "get me an address" and "route by name", the difference between failover and
distribution, and pinning versions.

## Revisit when

Gateway API is added, on this same Traefik, as a deliberate second step. That supersedes
the Ingress half of this decision without touching the MetalLB half.

A second Traefik replica becomes affordable. **The single point of failure is the weakest
part of this decision and the first thing a memory upgrade should buy.**

Traefik's own maintenance status changes. ingress-nginx was the obvious choice until it was
not, and nothing prevents that happening again.

A BGP-capable router enters the lab, which turns simulated distribution into real
distribution.

Anything else needs to reach the lab by name, at which point manual hosts files stop being
tenable.
