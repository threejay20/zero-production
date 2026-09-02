# Roadmap, repository strategy and decision records

## Part 1. The roadmap

Sprints are two weeks, the way the engineering team already works. The "company month" column is what the fictional business is experiencing while I do the work, so the pressure stays realistic.

| Sprint | Phase | Company month | What I deliver | Gate before moving on |
| --- | --- | --- | --- | --- |
| **0** | **0. Requirements** | M0 | Company profile, requirements with IDs, roadmap, naming and tagging standards, Git strategy, ADR process, environment strategy | I can defend every availability number and every rejected alternative without saying "best practice" |
| 1 | 1. Architecture | M0 | Full network design, IP plan, DNS, TLS, routing, segmentation, request path from internet to container, Mermaid diagrams | I can draw the whole thing on a whiteboard from memory and explain every arrow |
| 2 to 3 | 2. Homelab foundation | M1 | VMs, Ubuntu, SSH hardening, users, least privilege, firewall, storage, DNS, TLS, Docker, backups | A node can be destroyed and rebuilt from code in under 20 minutes |
| 4 | 3. Terraform | M1 | Module structure, state, locking, variables, outputs, drift, import, refactoring, an AWS free-tier apply | I can explain state, drift, and why `terraform import` exists, and I have recovered from a corrupted state file |
| 5 | 4. Environments | M2 | dev, staging, production isolation. Config, secrets, promotion, deployment permissions | A secret cannot leak from production into dev, and I can prove it |
| 6 | 5. Application | M2 | ShiftPilot containerised: frontend, API, worker, Postgres, Redis, queue, object storage, auth. Multi-stage builds, health checks, resource limits, non-root | Image under 200 MB, starts in under 10 s, runs as non-root with a read-only root filesystem |
| **7 to 12** | **6. Kubernetes** | M3 to M5 | **The largest block of the project.** Six modules, below | Six separate gates, one per module |
| 13 | 7. CI/CD | M6 | GitHub Actions, OIDC, build once and promote by digest, security gates, GitOps deploy, rollback | A pull request goes to production through the pipeline with one human approval and no manual step |
| 14 | 8. DevSecOps | M7 | SAST, dependency scanning, secret scanning, container scanning, IaC scanning, policy admission, audit logging, vulnerability SLA | A deliberately vulnerable pull request is blocked at the correct gate, and I can say which gate and why |
| 15 | 9. Observability | M8 | Prometheus, Grafana, Alertmanager, SLOs, error budgets, burn-rate alerts, RED and USE dashboards | An injected fault pages a human in under 60 seconds with a runbook link |
| 16 | 10. Logging | M8 | Loki, structured logging, correlation IDs, retention, log-to-trace-to-metric navigation | I can follow one failed clock-in from an alert to the exact log line and the trace |
| 17 to 18 | 11. Backup and DR | M9 | Database, etcd, Kubernetes objects, object storage, Terraform state. RPO and RTO measured, not assumed. Restore drills | I destroy the database and restore it inside the DR-1 RTO of one hour, timed, with a witness |
| 19 | 12. High availability | M10 | Failure domains, stateless design, replication, health checks, failover, graceful degradation, honest simulated versus real HA documentation | I can state precisely which of our HA claims are real and which are simulated, and why |
| 20 | 13. AWS cost | M11 | Cost model for the reference architecture, NAT and data-transfer traps, right-sizing, Spot, Savings Plans, three optimisation scenarios | I cut a realistic bill by 40 percent without breaking an SLO, and I can explain the risk I accepted |
| 21 | 14. Documentation and portfolio | M12 | README, diagrams, runbooks, ADRs, postmortems, troubleshooting guides, the finished repository | A stranger can understand the platform in 15 minutes and rebuild it in a day |
| Continuous | Incidents, interviews, daily simulation | throughout | Injected incidents, phase-end technical interviews, daily engineering tasks | Scored, with weak areas retested later |

### The Kubernetes block, expanded

Six modules, each with a build, a break, a troubleshoot and a document step.

| Module | Sprint | Content | The deliberate breakage |
| --- | --- | --- | --- |
| K1. Architecture and the control loop | 7 | Build `zp-lab` with kubeadm. etcd, PKI, apiserver, scheduler, controller manager, kubelet, kube-proxy, container runtime. Full trace of `kubectl apply -f deployment.yaml` from client to running container. Reconciliation as a model | Stop etcd. Delete a certificate. Corrupt a static pod manifest. Explain each symptom before fixing it |
| K2. Workloads | 8 | Pod, ReplicaSet, Deployment, StatefulSet, DaemonSet, Job, CronJob, Namespace, ConfigMap, Secret. Probes, resource requests and limits, QoS classes, rolling updates | CrashLoopBackOff, ImagePullBackOff, OOMKilled, a failing readiness probe, a deployment stuck at 1/3 |
| K3. Networking | 9 | Cilium and the CNI contract, ClusterIP, NodePort, LoadBalancer, MetalLB, Ingress, CoreDNS, kube-proxy and its iptables or eBPF datapath, NetworkPolicy. The complete internet-to-container path | Service with no endpoints, Ingress 404 versus 502, a DNS outage, a NetworkPolicy that silently blocks the database |
| K4. Storage and state | 10 | Ephemeral storage, PV, PVC, StorageClass, dynamic provisioning, CSI, StatefulSet identity, CloudNativePG. Kill pods and prove the data survived. The honest trade-offs of databases in Kubernetes versus RDS | PVC stuck Pending, a volume that will not detach, a StatefulSet that will not reschedule |
| K5. Security and packaging | 11 | RBAC, ServiceAccounts, Pod Security Standards, security contexts, capabilities, read-only root filesystems, image security, Kyverno admission, audit logging. Then Helm properly: charts, values, templates, releases, dependencies, and reading the rendered output | RBAC permission denied that is actually a ClusterRole scope error. An admission policy that blocks a legitimate deploy |
| K6. GitOps, observability and scaling | 12 | Argo CD, desired state, drift detection, sync, rollback, environment promotion via ApplicationSets. Then metrics for nodes, pods, apiserver and etcd. Then requests and limits, HPA, VPA and Cluster Autoscaler concepts, a real load test that triggers a real scale event | Argo fighting a manual change. An HPA that will not scale because metrics-server is unhealthy. A scale-up that fails because there is nowhere to put the pod |

After every module: the AWS mapping, explained as architectural difference rather than a lookup table. After the block: a full Kubernetes technical interview, scored.

---

## Part 2. Repository strategy

### The decision: two repositories

| Repository | Contains | Who and what writes to it |
| --- | --- | --- |
| **`zero-production`** | Docs, ADRs, Terraform, Ansible, Vagrant, application source, Dockerfiles, Helm charts as source, GitHub Actions workflows, runbooks | Humans, via pull request |
| **`zero-production-gitops`** | Rendered environment state: which chart version and which image digest is deployed to dev, staging and production | CI, mechanically. Humans only to approve a production promotion |

Why two rather than one, since one is simpler:

1. **CI writing to the same repository that triggers CI is a loop** you spend a career adding `[skip ci]` hacks to avoid.
2. **Different access models.** Argo CD needs read access to the deployment state. It does not need read access to application source. A compromised Argo instance should not be a source-code breach.
3. **The audit trail becomes clean.** `git log` on the GitOps repository is literally the production change log, which is a SOC 2 change-management control (COMP-2) rather than a report someone writes afterwards.
4. **Promotion becomes a diff.** Promoting staging to production is a pull request that changes one image digest. A reviewer can see exactly what is changing.

The cost: two repositories to keep in sync, and a mental model that takes a week to click. Worth it. This becomes **ADR-0002**.

### Structure of `zero-production`

```
zero-production/
  README.md
  PROGRESS.md
  docs/
    00-charter/          company profile, requirements, roadmap, standards
    01-architecture/     AWS reference, homelab, network, resource budget
    02-kubernetes/       cluster design, module notes, AWS mapping
    03-terraform/
    04-security/
    05-ci-cd/
    06-observability/
    07-logging/
    08-disaster-recovery/
    09-incident-response/  incidents and postmortems
    10-troubleshooting/
    runbooks/
    decisions/           ADR-0001, ADR-0002, ...
    diagrams/
  infrastructure/
    vagrant/             VM definitions and cloud-init
    ansible/             node hardening, roles, inventory
    terraform/
      modules/           networking, compute, kubernetes, database, storage, monitoring, security
      environments/
        dev/ staging/ production/
      aws-reference/     the real AWS design, plan-validated in CI
  kubernetes/
    base/                raw manifests used for teaching
    charts/              our Helm charts
  app/
    api/ web/ worker/    ShiftPilot source and Dockerfiles
  .github/workflows/
  scripts/
```

### Structure of `zero-production-gitops`

```
zero-production-gitops/
  apps/
    dev/ staging/ production/     one Application or ApplicationSet per environment
  platform/
    dev/ staging/ production/     ingress, cert-manager, observability, policy
  README.md
```

### Git strategy

* **Trunk-based with short-lived branches.** `main` is always deployable. Branches live under three days. Long-lived `develop` branches are how a team of eight ends up with a merge nobody can review.
* **Conventional Commits.** `feat:`, `fix:`, `chore:`, `docs:`, `refactor:`. This drives automatic semantic versioning and changelog generation, so the commit format is doing real work rather than being ceremony.
* **`main` is protected.** No direct pushes, one review required, all status checks green, signed commits from M6.
* **Tags are immutable and semantic.** `v1.4.2`. The image digest, not the tag, is what is promoted between environments (TR-4).
* **Secrets never enter Git.** A pre-commit hook plus a CI scan (SEC-2). If one ever does, the runbook is: rotate the secret first, then clean history. In that order, always. History cleaning without rotation is theatre.

---

## Part 3. Architecture Decision Records

### ADR-0001. We will record architecture decisions

**Status:** Accepted
**Date:** 2026-08-27
**Context.** I am the only person who holds the reasoning behind this platform. When a second engineer joins (BR-6), or when I am asked in month 14 why the queue is NATS and not SQS-equivalent, or when a future me wants to reverse a decision, the reasoning must exist outside my head. Code shows *what*. Only a written record shows *why*, and *what was rejected*.

Undocumented decisions get re-litigated every six months, and rejected alternatives get proposed again by people who do not know they were already considered and dismissed for good reasons.

**Decision.** Every decision that is expensive to reverse, affects more than one component, or rejects a credible alternative gets an ADR in `docs/decisions/`, numbered sequentially, never deleted. Superseded ADRs are marked superseded and left in place, because the history of a decision is part of the decision.

**Consequences.**
* Good: onboarding becomes reading rather than interrogation. Interviews become easy, because the reasoning is already written. SOC 2 change-management evidence largely writes itself.
* Bad: it is work, and it is work at exactly the moment I would rather be building.
* Mitigation: ADRs are short. One page. If it takes more than 30 minutes it is too long.

**Requirements addressed:** BR-6, COMP-2, OPS-5

### Template

```markdown
# ADR-NNNN. <short imperative title>

**Status:** Proposed | Accepted | Superseded by ADR-NNNN | Rejected
**Date:** YYYY-MM-DD
**Requirements:** <IDs from docs/00-charter/requirements.md>

## Context
What forces are at play? What constraint, requirement or pain made this a decision
rather than a default? What would happen if we did nothing?

## Options considered
| Option | Pros | Cons | Cost | Risk |

## Decision
What we are doing, stated as a decision and not as a discussion.

## Consequences
What becomes easier. What becomes harder. What we are now committed to.
What would have to be true for us to revisit this.

## Blast radius
What breaks if this component fails, and who notices first.
```

### ADR backlog

| ADR | Subject | Written in |
| --- | --- | --- |
| 0001 | Record architecture decisions | Done |
| 0002 | Two repositories, split platform and GitOps state | Sprint 0 |
| 0003 | Environment strategy and isolation model | Sprint 0 |
| 0004 | Naming and tagging standards | Sprint 0 |
| 0005 | Virtualisation and Linux foundation | Sprint 2, after A0-01 verifies the machine |
| 0006 | Kubernetes distribution strategy, three clusters | Sprint 2 |
| 0007 | CNI selection, Cilium over flannel and Calico | Sprint 9 |
| 0008 | Database in Kubernetes locally, managed RDS in production | Sprint 10 |
| 0009 | GitOps tool selection, Argo CD over Flux | Sprint 12 |
| 0010 | Secrets architecture, Vault and External Secrets versus SOPS | Sprint 11 |
| 0011 | Observability stack sizing under a 16 GB constraint | Sprint 15 |
| 0012 | Service tiers, SLOs and the error budget policy | Sprint 15 |

**Note on ADR-0005:** it is deliberately not written yet. I have a recommendation (VMware Workstation Pro, Ubuntu 24.04, Vagrant, WSL2 as workstation), but I have not verified the machine's actual state. Writing an ADR on unverified assumptions is how a platform gets built on a false premise. Assignment A0-01 gathers the evidence first.
