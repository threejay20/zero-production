# Zero_Production

Building a startup's entire cloud infrastructure and DevOps platform from Day 0 to production, and learning to think like the Senior DevOps Engineer who owns it.

**Fictional employer:** Kavira Technologies
**Product:** ShiftPilot, workforce scheduling and time-tracking SaaS
**My role:** Employee #20, first and only Senior DevOps Engineer

## What this repository is

Two things at once:

1. A **reference AWS production architecture**, designed the way a real platform for this company would be designed.
2. A **homelab implementation** that approximates it with free and open-source software on a single HP ENVY 17 laptop (i7-1260P, 16 GB RAM, Windows 11 Home).

The homelab is where the work happens. AWS is the target the work is measured against. Every major decision is recorded with what we chose, what we rejected, why, and how the design would change on AWS.

## Scope and constraints

The homelab runs on a single physical laptop. Multi-node Kubernetes behaviour is real and
demonstrable here: scheduling, replication, pod rescheduling on node failure, rolling
updates, recovery. Physical redundancy is not, because there is one host, one disk, one
power supply and one NIC.

This repository therefore distinguishes **simulated HA** from **real HA** throughout, and
the AWS reference architecture shows what the same platform looks like across three
Availability Zones. The full comparison is in
`docs/01-architecture/architecture-and-budget.md`.

## Layout

```
docs/
  00-charter/        company profile, requirements, roadmap and repo strategy
  01-architecture/   AWS reference, homelab design, resource budget, tech selection
  decisions/         Architecture Decision Records
assignments/         work assigned to me, phase by phase
PROGRESS.md          master progress tracker
```

## Status

**Phase 2 complete. Phase 6 (Kubernetes) in progress.**

Two hardened Ubuntu 24.04 nodes running a two-node K3s cluster with embedded etcd, correct
multi-homed networking, key-only SSH, per-host firewalls and unattended security patching.
First workload deployed with a readiness probe and resource requests, then verified against
deliberately injected faults.

Not yet built: Ingress, persistent storage, Helm, GitOps, observability, CI/CD, Terraform.
