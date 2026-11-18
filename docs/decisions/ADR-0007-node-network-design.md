# ADR-0007. Two adapters per node, and why the cluster never uses the laptop's network

**Status:** Accepted
**Decided:** 2026-09-01, during the first node build
**Recorded:** 2026-09-07, retroactively
**Referenced by:** `docs/runbooks/node-build.md`
**Related:** ADR-0005 (virtualisation platform), ADR-0006 (Kubernetes distribution)

## Context

The nodes need two things that pull in opposite directions.

**Outbound internet access**, so package installs and container image pulls work.

**A stable private address per node**, because a Kubernetes cluster is built on nodes
knowing each other's addresses. etcd peers, the flannel overlay, kubelet and the API server
certificate all bind to or advertise specific addresses. **An address that changes breaks
the cluster in ways that look like Kubernetes faults rather than networking faults.**

The complication is that the host is a laptop. It moves between WiFi networks, its address
and subnet change, and sometimes it has no network at all.

## Decision

Each node gets two VirtualBox adapters, doing two different jobs.

| Interface | Type | Address | Purpose |
| --- | --- | --- | --- |
| enp0s3 | NAT | 10.0.2.15, DHCP | Outbound only. Downloads |
| enp0s8 | Host-only | Static | All cluster traffic |

Host-only network `192.168.56.0/24`. The host is `.1`, zp-cp-1 is `.11`, zp-w-1 is `.12`,
set statically with netplan rather than by DHCP.

Kubernetes is then told explicitly to use the host-only interface, for both node identity
and the data path:

```
--node-ip=192.168.56.11
--advertise-address=192.168.56.11
--tls-san=192.168.56.11
--flannel-iface=enp0s8
```

**Those are two separate settings for two separate things, and both default wrong here.**
`--node-ip` fixes node identity, which is how nodes are registered and addressed.
`--flannel-iface` fixes the data path, which is where the overlay builds its tunnels.
Setting one without the other produces a cluster that looks healthy and silently drops
traffic between pods on different nodes.

## Alternatives rejected

| Option | Why not |
| --- | --- |
| Bridged adapter only | Nodes get real addresses on whatever network the laptop is on. Rejected because those addresses change every time the laptop joins a different WiFi network, breaking etcd, the API certificate and the overlay at once, and because it exposes the lab to that network |
| NAT only | Gives outbound access and nothing else. Every guest has the identical address, so nodes cannot address each other at all |
| Host-only only | Correct addressing, no internet, so no packages and no images |
| Internal network plus a NAT gateway VM | Closest to a real VPC with public and private subnets, and the design that matches the AWS architecture. Rejected on memory: a third machine for routing costs 500 MB or more. **This rejection is purely a resource constraint rather than a design judgement** |
| DHCP reservations on the host-only network | Another moving part, and static addressing on two nodes is less work than configuring it |

## Consequences

**The cluster's addressing is completely independent of the laptop's network.** The lab
works on hotel WiFi, on a phone hotspot, and with no network at all. Nothing in the cluster
is exposed to the network the laptop is attached to, because the host-only network is not
routed anywhere.

**Two interfaces separate two genuinely different concerns**: reaching the internet, and
being reachable by peers. On AWS this is the same distinction as a NAT gateway route versus
addressing inside the VPC.

**The trap this design creates is the identical NAT address.** VirtualBox gives every guest
10.0.2.15, and that interface holds the default route. Any software that picks "the address
on the default route" picks the same one on every node, and K3s does exactly that unless
told otherwise, so all nodes would register under one address and the cluster would be
incoherent. **One multi-homed host, two settings, both defaulting wrong.**

**The nodes have no name resolution for each other**, found 2026-09-07. `zp-cp-1` and
`zp-w-1` exist only in the workstation's SSH config, so from inside the lab the nodes can
reach each other by address only. Not a deliberate choice, an omission, and it matters as
soon as any node-to-node tooling is written. The fix is `/etc/hosts` entries on both nodes
and a matching change to `docs/runbooks/node-build.md`.

**Static addressing means a new node needs a manual allocation.** Correct at two or three
nodes, wrong at thirty.

## How this maps to the production architecture

The two-interface split maps directly onto VPC design. Outbound access comes from a NAT
gateway route in a private subnet, replacing the NAT adapter. Node-to-node addressing comes
from VPC private addressing, replacing the host-only network. The `--node-ip` problem does
not arise, because EC2 instances have distinct private addresses and the VPC CNI uses them.

The reasoning is the same at both scales: **outbound reachability and peer addressability
are separate concerns, and conflating them is how multi-homed hosts break.**

## Revisit when

A third node is added and static allocation starts to feel like bookkeeping.

A RAM upgrade makes a routing VM affordable, at which point the internal-network design
becomes the closer match to the AWS architecture.

Any component needs to be reachable from another physical machine, which this design
deliberately prevents.
