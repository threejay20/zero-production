# Zero_Production

Building a startup's cloud infrastructure and DevOps platform from day zero to production.

**Company:** Kavira Technologies, a scenario company
**Product:** ShiftPilot, workforce scheduling and time-tracking software
**Role:** Employee #20, first and only Senior DevOps Engineer
**Status:** In progress. Last updated 2027-01-01

## What this repository is

Two things at once:

1. A **working platform** on a two-node Kubernetes cluster, built with free and open-source
   software on a single HP ENVY 17 laptop (i7-1260P, 16 GB RAM, Windows 11 Home).
2. A **reference AWS production architecture**, designed the way a real platform for this
   company would be designed, written as Terraform and never applied.

The homelab is where the platform actually runs. AWS is the architecture it is measured
against. Every significant decision is recorded with what was chosen, what was rejected,
why, and what the choice costs.

## Measured results

| What was tested | Result | Where |
| --- | --- | --- |
| Draining the node that held both copies of the web app, at ten requests a second | 12 of 600 requests failed. With a disruption budget in place, the same drain failed none | [ADR-0026](docs/decisions/ADR-0026-disruption-budgets.md) |
| First restore of the cluster from a backup | Restored, and proven to be a restore rather than a restart. It took 31.5 minutes, of which about 90 seconds was the restore itself. The rest was finding out that the published procedure was incomplete for this cluster, which is now a runbook | [Runbook](docs/runbooks/restore-etcd.md) |
| Blocking traffic to the web app while its pods stayed healthy | `kubectl` still reported both copies ready. The outside check caught the outage | [ADR-0016](docs/decisions/ADR-0016-black-box-probing-and-alerting.md) |
| First security scan of the application image | 29 findings, 5 critical, all in one image library and all fixed before publishing | [ADR-0029](docs/decisions/ADR-0029-building-and-publishing.md) |
| Real memory cost of adding PostgreSQL | About 646 MB, close to double the 356 MB the pods asked for | [ADR-0030](docs/decisions/ADR-0030-the-database.md) |

## Where to start reading

Each Architecture Decision Record (ADR) states the problem, the choice, the alternatives
rejected with reasons, and what the decision costs. If you only have a few minutes:

1. **[ADR-0026, disruption budgets](docs/decisions/ADR-0026-disruption-budgets.md)**: a
   problem found, measured, fixed and measured again.
2. **[ADR-0019, the AWS network](docs/decisions/ADR-0019-aws-network-design.md)**: address
   planning, availability zones, and where the money actually goes.
3. **[Postmortem, control plane restart](docs/postmortems/2026-09-15-control-plane-restart.md)**:
   the incident that shaped several later decisions.

Worth reading next:
[ADR-0006](docs/decisions/ADR-0006-kubernetes-distribution.md), choosing a Kubernetes
distribution under a hard memory limit;
[ADR-0021](docs/decisions/ADR-0021-database-design.md), the difference between a failure a
standby fixes and a mistake only a backup fixes; and
[ADR-0025](docs/decisions/ADR-0025-karpenter-capacity.md), why cheap Spot machines save the
most where they are hardest to lose.

## Status

### Running on the homelab

| Area | What is there |
| --- | --- |
| Cluster | Two hardened Ubuntu 24.04 nodes running K3s with embedded etcd, key-only SSH, a firewall on each host and unattended patching |
| Traffic | Traefik behind MetalLB, with valid TLS (encrypted connections) from a private certificate authority run by cert-manager |
| Delivery | Argo CD applies what is in git and reverts changes made by hand. Terraform owns five Helm releases, with state in S3 under versioning and locking |
| Secrets | Sealed Secrets, so passwords are encrypted before they reach git |
| Monitoring | Prometheus, Grafana and Alertmanager sending real alerts, plus checks that load the site the way a visitor would |
| Database | PostgreSQL 18 run by the CloudNativePG operator, in a namespace that enforces the restricted pod security standard |
| Backups | A verified cluster snapshot at every shutdown, copied off the node and restored from once |

The site currently behind the ingress is a plain nginx page that stands in for ShiftPilot
until the application is deployed.

### Built, not yet deployed

**ShiftPilot itself.** The API, a photo-processing worker and the database schema are
written. Continuous integration checks the code, runs the tests, builds the image, scans it
and publishes it with a tag that identifies one exact build. Nothing deploys it yet, because
its message queue (RabbitMQ) and object storage (MinIO) are not in the cluster.

### Designed for AWS, never applied

| Layer | What it covers | How far it has been checked |
| --- | --- | --- |
| Environment | Network, Kubernetes on EKS, PostgreSQL on RDS, per-pod AWS permissions, and the permissions and queue Karpenter needs | Planned against a real account: 206 resources across development, staging and production |
| Platform | Load balancer controller, the Karpenter node autoscaler, and the rules for which machines it may build | Validated only. It reads from a cluster that has never been built, so it cannot be planned |

Nothing in this architecture has been built and nothing has been spent on it. The only AWS
resource in real use is the S3 storage for Terraform state.

### Next

1. RabbitMQ and MinIO in the cluster, then the first ShiftPilot deployment
2. Automatic promotion of new images to development
3. A restore onto a freshly built machine, **the largest untested part of recovery**
4. Centralised logging, then distributed tracing
5. Pod autoscaling

[PROGRESS.md](PROGRESS.md) tracks every capability and known gap. A box there is ticked only
when the capability has been demonstrated in the running system.

## Scope and constraints

The platform runs on one physical machine. Multi-node Kubernetes behaviour is real and
demonstrable: scheduling, replication, pod rescheduling on node failure, rolling updates,
recovery. **Physical redundancy is not**, because there is one host, one disk, one power
supply and one network card. There is also one control plane node and one copy of the
database, so losing either is an outage.

This repository therefore distinguishes **simulated** from **real** high availability
throughout, and the AWS reference architecture shows what the same platform looks like
across three Availability Zones. Full comparison in
[the architecture and budget document](docs/01-architecture/architecture-and-budget.md).

## Layout

```
app/                 ShiftPilot: the API, the photo worker, migrations and tests
argocd/              the Argo CD applications
docs/
  00-charter/        company profile, requirements, roadmap and repository strategy
  01-architecture/   AWS reference, homelab design, resource budget, technology selection
  decisions/         Architecture Decision Records, ADR-0005 onward
  postmortems/       incident writeups
  runbooks/          operational procedures
helm/                chart values
kubernetes/          manifests
platform/            the PostgreSQL operator, pinned by content
scripts/             backup and fault-injection scripts
terraform/
  lab/               the five Helm releases running on the homelab
  aws/               modules, environments and the platform layer for the AWS design
PROGRESS.md          platform capability tracker, including known gaps
```
