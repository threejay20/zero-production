# ADR-0005. VirtualBox as the homelab virtualisation platform

**Status:** Accepted
**Decided:** 2026-09-02, during the first node build
**Recorded:** 2026-09-07, retroactively
**Related:** ADR-0006 (Kubernetes distribution), ADR-0007 (node network design), ADR-0008 (host hypervisor mode)

## Context

The pre-production environment needs several separate machines, so that node failure, node
reboot, pod rescheduling and cross-node networking can be exercised before any of it
reaches customers. There is one laptop, so they are simulated.

Three facts from the hardware survey constrained the choice:

**The edition is Windows 11 Home**, which does not ship Hyper-V Manager, so a Hyper-V
environment is unavailable without changing the Windows licence.

**Physical RAM is 16 GB**, with roughly 2.9 GB free at a normal working idle.

**Windows has to stay the daily driver.** Dual-booting would free the whole machine but
makes the environment something started on purpose rather than something always available.

## Decision

Oracle VirtualBox 7.2.6, with full Ubuntu Server 24.04 LTS guests, minimised installation.

Each node is a complete machine with its own kernel, systemd, disk and network interfaces,
rather than a container. As built: zp-cp-1 at 2048 MB, zp-w-1 at 1536 MB. Network design is
in ADR-0007.

**Full machines are what make failure real.** Powering off a node removes a kernel from the
cluster, and everything Kubernetes does in response is genuine. With containers sharing one
kernel, none of it would be.

## Alternatives rejected

| Option | Why not |
| --- | --- |
| Hyper-V | Not available on Windows 11 Home. Enabling the Windows Hypervisor Platform also forces VirtualBox into a fallback mode that produced repeated guest hangs. See ADR-0008 |
| VMware Workstation | Capable and free for personal use, but it has the same conflict with the host hypervisor and adds a second product to operate for no gain in capability |
| WSL2 with k3d or kind | Cheapest in memory and fastest to start, but every "node" is a container sharing one kernel. Node reboot, kernel tuning, systemd, node firewalling and real node failure cannot be reproduced at all. **Those operations are in scope for this platform** |
| Docker Desktop with kind | Same objection, plus a licence question and a resident daemon on the host |
| Bare-metal Linux, dual boot | Best performance and closest to a real server, but it removes Windows as the working environment |

## Consequences

**Node-level work is identical to what EC2 requires**: systemd units, kernel parameters,
firewall rules, disk layout, SSH hardening. VirtualBox is also free, runs on Windows Home,
and is scriptable from the command line, which Phase 3 depends on.

**A full guest costs roughly 200 to 300 MB of memory before any workload runs.** Measured
2026-09-07: the two guests present 3430 MB to their kernels out of 3584 MB allocated, and
1188 MB is consumed before a single application pod is scheduled. Boot time is minutes
rather than seconds.

**Running on raw hardware virtualisation required disabling Windows security features that
are on by default.** Not anticipated when this was decided, and recorded in ADR-0008.

**This is not high availability.** One host, one disk, one power supply, one network card.
Multi-node Kubernetes behaviour is real here; physical redundancy is not, and no document
in this repository will claim otherwise.

## How this maps to the production architecture

None of it survives, which is expected. Nodes become EC2 instances in an EKS managed node
group across three Availability Zones, and the hypervisor is Nitro and outside our
responsibility.

Everything built on the node boundary carries over unchanged: the separation of node
identity from data path, per-node firewalling, the build procedure, and treating a node as
disposable. **The single-host limitation is exactly the gap the AWS reference architecture
exists to close.**

## Revisit when

Physical RAM is upgraded past 16 GB, which changes the node count and the memory budget but
not this decision.

Windows is upgraded to Pro, which makes Hyper-V available and reopens the comparison, at
the cost of ADR-0008's trade.

Phase 3 introduces Vagrant, which has to drive VirtualBox from the command line.
