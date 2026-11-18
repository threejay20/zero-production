# Zero_Production

Building a startup's cloud infrastructure and DevOps platform from day zero to production.

**Company:** Kavira Technologies, a scenario company
**Product:** ShiftPilot, workforce scheduling and time-tracking SaaS
**Role:** Employee #20, first and only Senior DevOps Engineer

## What this repository is

Two things at once:

1. A **reference AWS production architecture**, designed the way a real platform for this
   company would be designed, written as Terraform and planned against a real account.
2. A **working implementation** that approximates it with free and open-source software on
   a single HP ENVY 17 laptop (i7-1260P, 16 GB RAM, Windows 11 Home).

The homelab is where the platform actually runs. AWS is the architecture it is measured
against. Every significant decision is recorded with what was chosen, what was rejected,
why, and what the choice costs.

## Scope and constraints

The platform runs on one physical machine. Multi-node Kubernetes behaviour is real and
demonstrable: scheduling, replication, pod rescheduling on node failure, rolling updates,
recovery. **Physical redundancy is not**, because there is one host, one disk, one power
supply and one network card.

This repository therefore distinguishes **simulated** from **real** high availability
throughout, and the AWS reference architecture shows what the same platform looks like
across three Availability Zones. Full comparison in
`docs/01-architecture/architecture-and-budget.md`.

## Status

**Running on the homelab**

Two hardened Ubuntu 24.04 nodes running K3s with embedded etcd, correct multi-homed
networking, key-only SSH, per-host firewalls and unattended patching. On top of that: a
private certificate authority with cert-manager issuing valid TLS, Traefik behind MetalLB,
persistent storage proven to survive a full uninstall, secrets encrypted at rest in git,
Prometheus with Grafana and Alertmanager delivering real alerts, black-box probing that
catches failures `kubectl` reports as healthy, and Argo CD reconciling from git with
self-healing.

Terraform owns all five Helm releases, adopted without restarting a single container, with
state in S3 under versioning and locking.

**Designed for AWS, planned, never applied**

A network module, an EKS module, a database module and pod identities, called by three
environments. 122 resources across development, staging and production, each plan read
against the design before being discarded. Nothing has been applied and nothing has been
spent.

**Not yet built**

CI/CD, centralised logging, distributed tracing, autoscaling, and a tested disaster
recovery procedure. Backups are taken and verified; **no restore has ever been attempted**,
which is the largest open risk and is tracked as such.

## Layout

```
docs/
  00-charter/        company profile, requirements, roadmap and repository strategy
  01-architecture/   AWS reference, homelab design, resource budget, technology selection
  decisions/         Architecture Decision Records, ADR-0005 onward
  postmortems/       incident writeups
  runbooks/          operational procedures
terraform/
  lab/               the five Helm releases running on the homelab
  aws/               modules and environments for the reference architecture
kubernetes/          manifests
helm/                chart values
scripts/             backup and fault-injection scripts
sprints/             phase-by-phase work records
PROGRESS.md          platform capability tracker, including known gaps
```

## Where to start reading

`docs/decisions/` is the most useful entry point. Each record states the problem, the
choice, the alternatives rejected with reasons, and what the decision costs. The three
worth reading first:

**ADR-0006** on the Kubernetes distribution, for a choice made under a hard memory
constraint, including the place where the more expensive option was taken on purpose.

**ADR-0019** on the AWS network, for address planning, availability zones, and where the
money actually goes.

**ADR-0021** on the database, for the distinction between a failure a standby fixes and a
mistake only a backup fixes.

`docs/postmortems/2026-09-15-control-plane-restart.md` is the incident that shaped several
later decisions.
