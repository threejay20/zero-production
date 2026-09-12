# ADR-0010. MetalLB and Traefik for external access

**Status:** Accepted
**Decided:** 2026-09-10
**Supersedes:** the ingress controller decision recorded in ADR-0006
**Related:** ADR-0006 (Kubernetes distribution), ADR-0007 (node network design), ADR-0009 (probes and resource requests)

## In plain language

This is how anything outside the cluster reaches what is inside it.

Two pieces do the job. The first hands out network addresses and makes them findable,
which on a rented cloud happens automatically and on a laptop does not happen at all
unless something is installed to do it. The second reads the web address typed into a
browser and sends the request to the right place, which is what lets one address serve
many different sites.

The software originally chosen for the second job was retired by its own maintainers
six months before it was due to be installed, with no further security fixes ever. That
was found by checking its current version before writing the install command. The
replacement is actively maintained and also understands the newer standard, so the
eventual move to that standard can be learned rather than forced.

The honest limitation: only one machine at a time answers for an address. If it dies
another takes over within seconds, so failing over is real. But traffic is never shared
across both machines, which a real cloud load balancer would do.

## Context

ADR-0006 disabled K3s' bundled servicelb, so a Service of `type: LoadBalancer` sits
at `<pending>` forever. That was deliberate: bare metal has no cloud load balancer API
to call, and seeing that plainly is the point. Nothing in the cluster is reachable from
outside it until something fills the gap.

ADR-0006 also recorded the intention to install ingress-nginx, on the grounds that it
held the larger share of real deployments.

**That reasoning is now obsolete.** The Kubernetes project retired ingress-nginx in
March 2026. There are no further releases, no bug fixes and no security patches. Its
announced successor, InGate, is also end of life and sits under `kubernetes-retired`.

A second thing changed underneath the original decision. The `Ingress` API itself is
feature-frozen. It is not deprecated and every existing cluster still runs it, but all
new work goes into the **Gateway API**, which is generally available and at v1.6.

Measured cluster workload capacity before this work: **2242 MB**, split 1168 MB on
zp-cp-1 and 1074 MB on zp-w-1.

## Decision

Two components, decided together because neither is useful alone.

### MetalLB v0.16.1, layer 2 mode

Installed from the upstream native manifest. Configuration is in
`kubernetes/metallb/pool.yaml`:

| Setting | Value | Why |
| --- | --- | --- |
| Address pool | 192.168.56.20 to .30 | Verified against the live host-only adapter and the VirtualBox DHCP server config. `.1` is the host, `.11` and `.12` the nodes, `.13` to `.19` held for future nodes, `.101` to `.254` is the DHCP range, currently disabled and permanently avoided |
| Mode | Layer 2 | The lab has no BGP-capable router |
| `interfaces` | `enp0s8` | Pins advertisement to the host-only interface. Without it MetalLB may advertise on the NAT interface, where every node holds the identical 10.0.2.15 |

Memberlist requires TCP and UDP 7946 between nodes. Those ports were read off the
speaker DaemonSet on the live cluster rather than assumed, and ufw rules were added on
both nodes. The metrics port 9120 was deliberately **not** opened, because Prometheus
will scrape it from the pod network, which an existing rule already permits.

### Traefik, chart 41.5.0, app v3.7.13

Installed by us from the upstream Helm chart, not via K3s' bundled add-on, which
remains disabled. Values are in `kubernetes/traefik/values.yaml`.

| Setting | Value | Why |
| --- | --- | --- |
| Replicas | 1 | Memory budget. Not a production choice, see consequences |
| Service type | LoadBalancer | Takes a MetalLB address |
| Address | 192.168.56.21, via the `metallb.io/loadBalancerIPs` annotation | The front door needs a stable address because clients resolve it from a static hosts file. The annotation is used rather than the deprecated `spec.loadBalancerIP` field |
| Resources | request 50m CPU / 64Mi, limit 192Mi memory | ADR-0009. The chart defaults to no requests at all |
| Access log | enabled, JSON | Raw material for the logging phase, and immediately useful for seeing which rule matched |

**Ingress now, Gateway API later, on this same Traefik.** Traefik implements both.
Introducing two unfamiliar routing APIs at once would leave no way to attribute a
failure to either. Ingress is also what every existing cluster runs, so understanding
it is what makes the later migration meaningful rather than mechanical.

## Consequences

### Positive

The cluster is reachable from outside for the first time. `http://shiftpilot.lab`
resolves to 192.168.56.21, Traefik matches the `Host` header against an Ingress rule
and forwards to the `web` Service.

Traefik is far cheaper than the budget assumed: **18 MB measured** against 150 MB
estimated for ingress-nginx.

One address serves any number of services. Adding a second application is a new
Ingress resource, not a new load balancer.

Choosing a controller deliberately, rather than accepting the bundled one, means the
version is pinned, the values are in git, and an upgrade is a reviewable change.

### Negative

**Layer 2 mode elects a single announcing node.** All traffic for an address enters
through whichever speaker won the election, regardless of where the pods are. If that
node dies another speaker takes over within seconds, so **failover is real**. There is
no distribution of traffic across nodes, so **load balancing across nodes is not**.
An AWS Network Load Balancer has capacity in every Availability Zone and genuinely
spreads traffic. This does not, and no document here will claim otherwise.

**One Traefik replica is a single point of failure for every service behind it.** If
that pod dies, everything is unreachable until it restarts. Production wants at least
two, with a PodDisruptionBudget. This is a budget compromise, not a design.

**MetalLB was installed from an upstream manifest that sets no resource requests**,
which violates ADR-0009. Policy written in a document is not policy enforced by the
cluster. This is direct evidence for the LimitRange that ADR-0009 deferred, and for
admission policy later.

**There is no DNS.** Every client that wants to reach `shiftpilot.lab` needs a manual
entry in its own hosts file. That does not scale past this laptop and is the same gap
ADR-0007 recorded for the nodes.

**Helm hides what it installs.** The chart was rendered with `helm template` and read
before applying, which caught that the real value keys are `service.spec.type` and
`accessLog`, not the more obvious `service.type` and `logs.access`. A wrong key in a
Helm values file does not error, it is silently ignored and you get defaults while
believing otherwise.

**Ingress is a feature-frozen API.** Time spent on it buys immediate relevance and no
future capability. That is an accepted trade, not a free one.

### Measured cost

| Component | Estimated | Measured 2026-09-10 |
| --- | --- | --- |
| MetalLB controller | | 16 MB |
| MetalLB speaker, per node | | 19 MB |
| **MetalLB total** | 60 MB | **54 MB** |
| **Traefik** | 150 MB, for ingress-nginx | **18 MB** |

Node-level capacity fell from 2242 MB to 2012 MB, a loss of 230 MB, while the new pods
report 72 MB between them. **The sum of `kubectl top pod` understates what workloads
cost a node**, because each pod also brings container runtime bookkeeping, network
namespaces and page cache for its image. Budget from node measurements, not from pod
totals.

## Alternatives considered

| Option | Why rejected |
| --- | --- |
| ingress-nginx | The original plan in ADR-0006. Retired March 2026: no releases, no bug fixes, no security patches. Its installation artifacts still work, which makes it tempting and makes it worse, because a portfolio project built on an unmaintained controller invites exactly one question |
| Envoy Gateway | The most current choice, Gateway API native, and Envoy is the data plane behind most service meshes and cloud load balancers. Rejected on two counts: likely 250 to 400 MB against a 2012 MB budget, and it does not serve the Ingress API at all, so the thing every existing cluster runs would never be learned |
| K3s' bundled Traefik, by re-enabling it | Same software, zero effort. Rejected because the bundled add-on's version and configuration are managed by K3s' auto-deploy mechanism rather than by us, so the version is not pinned in git and an upgrade is not a reviewable change |
| MetalLB in BGP mode | Genuine multi-node traffic distribution and the mode real deployments use. Rejected because it requires a BGP-capable router, and the lab network is a VirtualBox host-only adapter |
| NodePort only, no load balancer | Costs nothing and works. Rejected because it forces clients to know a node address and a five-digit port, and it dies with the node whose address was memorised |
| kube-vip, or Cilium's LoadBalancer IP management | Both viable. Not evaluated in depth, because MetalLB is the reference implementation for this problem and the concept transfers regardless of which one is used |

## How this changes on AWS

**MetalLB disappears entirely.** The AWS Load Balancer Controller watches for Services
and Ingresses and provisions a real Network Load Balancer or Application Load Balancer
through the AWS API. There is no address pool to define, no ARP to answer, no
announcing node to elect, and traffic genuinely spreads across Availability Zones.

**The ingress controller question stays**, but changes shape. An ALB can serve Ingress
resources directly through the AWS Load Balancer Controller, in which case there is no
in-cluster proxy at all. Running Traefik or another controller behind an NLB is also
common, and buys portability and richer routing at the cost of another hop.

**DNS stops being manual.** Route 53, usually driven by external-dns, creates records
automatically from Ingress hostnames. **Certificates stop being manual** too: ACM
issues and renews them and terminates TLS at the load balancer.

What transfers is everything conceptual: hostname and path routing, the separation
between "get me an address" and "route by name", the difference between failover and
distribution, and the habit of pinning versions.

## Revisit when

1. **Gateway API is added.** Planned, on this same Traefik, as a deliberate second
   step. That work supersedes the Ingress half of this decision without replacing the
   MetalLB half.
2. **A second Traefik replica becomes affordable.** The single point of failure is the
   weakest part of this decision and the first thing a memory upgrade should buy.
3. **Traefik's own maintenance status changes.** ingress-nginx was the obvious choice
   until it was not, and nothing prevents that happening again. Check before assuming.
4. **A BGP-capable router enters the lab**, which would make MetalLB's BGP mode
   available and turn simulated load balancing into real distribution.
5. **Anything else needs to reach the lab by name**, at which point manual hosts files
   stop being tenable and a real DNS server is required.
