# ADR-0007. Two adapters per node, host-only network for all cluster traffic

**Status:** Accepted
**Decided:** 2026-09-01, during the first node build
**Recorded:** 2026-09-07, retroactively
**Referenced by:** `docs/runbooks/node-build.md`
**Related:** ADR-0005 (virtualisation platform), ADR-0006 (Kubernetes distribution)

## In plain language

This says how the two lab machines are wired up.

Each machine has two network connections doing two different jobs. One reaches the
internet, so software can be downloaded. The other is a private connection used for
everything the machines say to each other.

The private one uses fixed addresses that never change. That matters because this is a
laptop: it moves between WiFi networks, and if the machines' addresses moved with it,
the cluster would break every time. The obvious alternative, giving each machine a real
address on whatever network the laptop is on, was rejected for exactly that reason.

The trap recorded here: the internet connection gives every machine the identical
address, so any software that guesses which connection to use guesses wrong. It has to
be told, twice, in two different places.

## Context

The nodes need two things that pull in opposite directions.

**Outbound internet access**, so `apt`, `curl | sh` installers and container image
pulls work.

**A stable, private address per node**, because a Kubernetes cluster is built on nodes
knowing each other's addresses. etcd peers, the flannel overlay, kubelet, and the
API server certificate all bind to or advertise specific IPs. An address that changes
breaks the cluster in ways that look like Kubernetes faults rather than networking
faults.

The complication is that the host is a **laptop**. It moves between WiFi networks. Its
address changes, its subnet changes, and sometimes it has no network at all.

## Decision

Each node gets **two** VirtualBox network adapters.

| Interface | Type | Address | Purpose |
| --- | --- | --- | --- |
| enp0s3 | NAT | 10.0.2.15, DHCP | Outbound only. Package and image downloads |
| enp0s8 | Host-only | Static | All cluster traffic |

Host-only network: **192.168.56.0/24**. The host is 192.168.56.1. zp-cp-1 is
192.168.56.11, zp-w-1 is 192.168.56.12.

Addresses are set statically with netplan on each node, not by DHCP.

Kubernetes is told, explicitly, to use the host-only interface for both node identity
and the data path:

```
--node-ip=192.168.56.11
--advertise-address=192.168.56.11
--tls-san=192.168.56.11
--flannel-iface=enp0s8
```

## Consequences

**Positive.** The cluster's addressing is completely independent of whatever network
the laptop is attached to. The lab works on hotel WiFi, on a phone hotspot, and with
no network at all. Nothing in the cluster is exposed to the network the laptop is on,
because the host-only network is not routed anywhere.

**Positive.** Two interfaces separate two concerns that are genuinely different:
reaching the internet, and being reachable by peers. On AWS this is the same
distinction as a NAT gateway route versus VPC-internal addressing.

**Negative, and it is the trap this design creates.** VirtualBox NAT gives **every**
guest the identical address, 10.0.2.15, and that interface holds the default route.
Any software that picks "the IP on the default route" picks the same address on every
node. K3s does exactly that unless told otherwise, so all nodes would register under
one address and the cluster would be incoherent.

That is why there are two separate flags, not one. `--node-ip` fixes **node identity**,
which is how nodes are registered and addressed. `--flannel-iface` fixes the **data
path**, which is where the VXLAN overlay builds its tunnels. Setting one without the
other produces a cluster that appears healthy and silently drops cross-node pod
traffic. One multi-homed host, two settings, both defaulting wrong.

**Negative, found 2026-09-07.** The nodes have no name resolution for each other.
`zp-cp-1` and `zp-w-1` are nicknames that exist only in the workstation's
`~/.ssh/config`. From inside the lab the nodes can only reach each other by IP. This
was not a deliberate choice, it is an omission, and it will matter as soon as any
node-to-node tooling is written.

**Neutral.** Static addressing means a new node requires a manual address allocation.
At two or three nodes this is correct. At thirty it would not be.

## Alternatives considered

| Option | Why rejected |
| --- | --- |
| Bridged adapter only | Nodes get real addresses on the laptop's current network, which is simple and fast. Rejected because the addresses change every time the laptop joins a different WiFi network, breaking etcd, the API server certificate and the flannel overlay at once. It also exposes the lab to whatever network the laptop is attached to, which on public WiFi is unacceptable |
| NAT only | Simplest, and gives outbound access. Rejected because the host cannot initiate a connection to a guest without port forwarding, and every guest has the same address, so nodes cannot address each other at all |
| Host-only only | Correct addressing, no internet. Rejected because the nodes could not install packages or pull images |
| Internal network plus a NAT gateway VM | Closest to a real VPC with public and private subnets, and genuinely instructive. Rejected on memory: a third VM for routing costs 500 MB or more, which the budget cannot carry. Worth building after a RAM upgrade, as it would let the private subnet be genuinely private |
| DHCP reservations on the host-only network | Removes per-node manual configuration. Rejected because VirtualBox's host-only DHCP server is another moving part, and static addressing on two nodes is less work than configuring it |

## How this changes on AWS

The two-interface split maps directly onto VPC design. Outbound access comes from a
NAT gateway route in a private subnet, replacing the NAT adapter. Node-to-node
addressing comes from VPC private addressing, replacing the host-only network. The
`--node-ip` problem does not arise, because EC2 instances have distinct private
addresses and the VPC CNI uses them.

What transfers is the reasoning: **outbound reachability and peer addressability are
separate concerns, and conflating them is how multi-homed hosts break.**

The rejected "internal network plus NAT gateway VM" option is the design that most
closely matches the AWS reference architecture, and its rejection here is a pure
resource constraint rather than a design judgement.

## Follow-up required

Add `/etc/hosts` entries on both nodes mapping `zp-cp-1` to 192.168.56.11 and `zp-w-1`
to 192.168.56.12, so node-to-node tooling can use names. Update
`docs/runbooks/node-build.md` in the same change.

## Revisit when

1. A third node is added and static allocation starts to feel like bookkeeping.
2. A RAM upgrade makes a routing VM affordable, at which point the internal-network
   design becomes the better teaching tool.
3. Any component needs to be reachable from another physical machine on the real
   network, which this design deliberately prevents.
