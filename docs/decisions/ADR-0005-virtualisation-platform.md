# ADR-0005. VirtualBox as the homelab virtualisation platform

**Status:** Accepted
**Decided:** 2026-09-02, during the first node build
**Recorded:** 2026-09-07, retroactively
**Related:** ADR-0006 (Kubernetes distribution), ADR-0007 (node network design), ADR-0008 (host hypervisor mode)

## In plain language

This says what the lab runs on, and why not something else.

The lab needs several separate computers to practise on. There is one laptop, so they
are simulated. The software doing the simulating is VirtualBox, chosen because this
laptop runs Windows Home, which cannot use Microsoft's own equivalent at all, and
because Windows has to stay usable for everyday work.

Each simulated computer is a complete machine with its own operating system, rather
than the lighter option of containers. That costs memory, and it buys the thing the
project exists for: rebooting a machine, firewalling it, and losing it are all real
here. With containers, none of them would be.

## Context

The homelab must run a multi-node Kubernetes cluster with real node boundaries, so
that node failure, node reboot, pod rescheduling and cross-node networking can be
demonstrated rather than described. It runs on one HP ENVY 17: i7-1260P, 16 GB RAM,
Windows 11 Home, single NVMe, single NIC.

Ground truth established in assignment A0-01 constrained the choice:

1. The edition is Windows 11 **Home**. Hyper-V Manager is not shipped on Home, so a
   Hyper-V-based lab is not available without changing the Windows licence.
2. Physical RAM is 16 GB, with roughly 2.9 GB available at a normal working idle.
3. Windows must remain the daily driver. Dual-booting into Linux would free the whole
   machine but makes the lab something used on purpose rather than something left
   running.

## Decision

Use Oracle VirtualBox 7.2.6 with full Ubuntu Server 24.04 LTS guests, minimized
installation.

Each node is a separate virtual machine with its own kernel, its own systemd, its own
disk and its own network interfaces. Network design is recorded separately in
ADR-0007.

Allocation as built: zp-cp-1 at 2048 MB, zp-w-1 at 1536 MB.

## Consequences

**Positive.** Node failure is real: powering off zp-w-1 removes a kernel from the
cluster, and everything Kubernetes does in response is genuine. Node-level work
(systemd units, kernel parameters, firewall rules, disk layout, SSH hardening) is
practised on real machines and transfers directly to EC2. VirtualBox is free, runs on
Windows Home, and its CLI is scriptable, which Phase 3 depends on for Vagrant.

**Negative.** A full guest OS costs roughly 200 to 300 MB of RAM per node before any
workload runs. Measured 2026-09-07, the two guests present 3430 MB to their kernels
out of 3584 MB allocated, and 1188 MB of that is consumed before a single application
pod is scheduled. Boot time is minutes rather than seconds.

**Negative, discovered after the fact.** Running VirtualBox with raw hardware
virtualisation requires disabling Windows security features that are on by default.
That trade is recorded in ADR-0008 and was not anticipated when this decision was
made.

**Neutral, and stated plainly.** This is not high availability. One host, one disk,
one power supply, one NIC. Multi-node Kubernetes behaviour is real here. Physical
redundancy is not, and no document in this repository will claim otherwise.

## Alternatives considered

| Option | Why rejected |
| --- | --- |
| Hyper-V | Not available on Windows 11 Home. Enabling the Windows Hypervisor Platform also forces VirtualBox into NEM mode, which produced repeated guest hangs. See ADR-0008 |
| VMware Workstation | Free for personal use and technically capable, but it shares the same host-hypervisor coexistence problem, and adds a second thing to learn that teaches nothing about Kubernetes |
| WSL2 with k3d or kind | Cheapest in RAM and fastest to stand up, but every "node" is a container sharing one kernel. Node reboot, kernel tuning, systemd, node-level firewalling and true node failure cannot be practised. The homelab exists to teach the layer these tools abstract away |
| Docker Desktop with kind | Same objection, plus a licence question and a resident daemon on the host |
| Bare-metal Linux, dual boot | Best performance and closest to a real server, but it removes Windows as the working environment and turns the lab into an event rather than something always available |

## How this changes on AWS

None of this survives contact with production, which is expected. On AWS the nodes are
EC2 instances in an EKS managed node group across three Availability Zones, and the
hypervisor is Nitro and not our concern.

What transfers is everything built on top of the node boundary: the separation of node
identity from data path, per-node firewalling, the node build procedure, and the habit
of treating a node as cattle. The single-host limitation is exactly the gap the AWS
reference architecture exists to describe.

## Revisit when

1. Physical RAM is upgraded past 16 GB, which changes the node count and the memory
   budget but not this decision.
2. Windows is upgraded to Pro, which makes Hyper-V available and reopens the
   comparison, though at the cost of ADR-0008's trade.
3. Phase 3 introduces Vagrant, which must drive VirtualBox through its CLI. If that
   proves unworkable, revisit.
