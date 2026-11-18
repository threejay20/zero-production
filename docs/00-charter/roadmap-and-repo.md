# Roadmap, repository strategy and decision records

**Written:** 2026-08-27, during Sprint 0
**Corrected:** 2026-11-18. Parts 2 and 3 described a structure and an index that the build
diverged from. The divergences are listed at the end rather than quietly removed.

## Part 1. The roadmap

Sprints are two weeks. The "company month" column is what the business is experiencing
while the work happens, so the pressure stays realistic.

| Sprint | Phase | Company month | Deliverable | Gate before moving on |
| --- | --- | --- | --- | --- |
| **0** | **0. Requirements** | M0 | Company profile, requirements with IDs, roadmap, naming and tagging standards, Git strategy, ADR process, environment strategy | Every availability number and every rejected alternative can be defended without saying "best practice" |
| 1 | 1. Architecture | M0 | Network design, IP plan, DNS, TLS, routing, segmentation, request path from internet to container, diagrams | The whole thing can be drawn from memory with every arrow explained |
| 2 to 3 | 2. Homelab foundation | M1 | VMs, Ubuntu, SSH hardening, users, least privilege, firewall, storage, DNS, TLS, Docker, backups | A node can be destroyed and rebuilt from code in under 20 minutes |
| 4 | 3. Terraform | M1 | Module structure, state, locking, variables, outputs, drift, import, refactoring, an AWS apply | State, drift and import can be explained, and a corrupted state file has been recovered from |
| 5 | 4. Environments | M2 | dev, staging, production isolation. Config, secrets, promotion, deployment permissions | A secret cannot leak from production into dev, and it is provable |
| 6 | 5. Application | M2 | ShiftPilot containerised: frontend, API, worker, Postgres, Redis, queue, object storage, auth. Multi-stage builds, health checks, resource limits, non-root | Image under 200 MB, starts in under 10 s, runs as non-root with a read-only root filesystem |
| **7 to 12** | **6. Kubernetes** | M3 to M5 | **The largest block of the project.** Six modules, below | Six separate gates, one per module |
| 13 | 7. CI/CD | M6 | GitHub Actions, OIDC, build once and promote by digest, security gates, GitOps deploy, rollback | A pull request reaches production through the pipeline with one human approval and no manual step |
| 14 | 8. DevSecOps | M7 | SAST, dependency scanning, secret scanning, container scanning, IaC scanning, policy admission, audit logging, vulnerability SLA | A deliberately vulnerable pull request is blocked at the correct gate, and which gate and why can be stated |
| 15 | 9. Observability | M8 | Prometheus, Grafana, Alertmanager, SLOs, error budgets, burn-rate alerts, RED and USE dashboards | An injected fault pages a human in under 60 seconds with a runbook link |
| 16 | 10. Logging | M8 | Loki, structured logging, correlation IDs, retention, log-to-trace-to-metric navigation | One failed clock-in can be followed from an alert to the exact log line and the trace |
| 17 to 18 | 11. Backup and DR | M9 | Database, etcd, Kubernetes objects, object storage, Terraform state. RPO and RTO measured, not assumed. Restore drills | The database is destroyed and restored inside the DR-1 RTO of one hour, timed |
| 19 | 12. High availability | M10 | Failure domains, stateless design, replication, health checks, failover, graceful degradation, honest simulated versus real HA documentation | Which HA claims are real and which are simulated can be stated precisely, and why |
| 20 | 13. AWS cost | M11 | Cost model for the reference architecture, NAT and data-transfer traps, right-sizing, Spot, Savings Plans, three optimisation scenarios | A realistic bill is cut by 40 percent without breaking an SLO, with the accepted risk explained |
| 21 | 14. Documentation and portfolio | M12 | README, diagrams, runbooks, ADRs, postmortems, troubleshooting guides, the finished repository | A stranger can understand the platform in 15 minutes and rebuild it in a day |
| Continuous | Incidents and daily operations | throughout | Injected incidents, phase-end reviews, daily engineering tasks | Weak areas retested later |

### The Kubernetes block, expanded

Six modules, each with a build, a break, a troubleshoot and a document step.

| Module | Sprint | Content | The deliberate breakage |
| --- | --- | --- | --- |
| K1. Architecture and the control loop | 7 | etcd, PKI, apiserver, scheduler, controller manager, kubelet, kube-proxy, container runtime. Full trace of `kubectl apply -f deployment.yaml` from client to running container. Reconciliation as a model | Stop etcd. Delete a certificate. Corrupt a static pod manifest. Explain each symptom before fixing it |
| K2. Workloads | 8 | Pod, ReplicaSet, Deployment, StatefulSet, DaemonSet, Job, CronJob, Namespace, ConfigMap, Secret. Probes, resource requests and limits, QoS classes, rolling updates | CrashLoopBackOff, ImagePullBackOff, OOMKilled, a failing readiness probe, a deployment stuck at 1/3 |
| K3. Networking | 9 | The CNI contract, ClusterIP, NodePort, LoadBalancer, MetalLB, Ingress, CoreDNS, kube-proxy and its datapath, NetworkPolicy. The complete internet-to-container path | Service with no endpoints, Ingress 404 versus 502, a DNS outage, a NetworkPolicy that silently blocks the database |
| K4. Storage and state | 10 | Ephemeral storage, PV, PVC, StorageClass, dynamic provisioning, CSI, StatefulSet identity. Kill pods and prove the data survived. The trade-offs of databases in Kubernetes versus RDS | PVC stuck Pending, a volume that will not detach, a StatefulSet that will not reschedule |
| K5. Security and packaging | 11 | RBAC, ServiceAccounts, Pod Security Standards, security contexts, capabilities, read-only root filesystems, image security, admission control, audit logging. Then Helm: charts, values, templates, releases, dependencies, and reading the rendered output | RBAC permission denied that is actually a ClusterRole scope error. An admission policy that blocks a legitimate deploy |
| K6. GitOps, observability and scaling | 12 | Argo CD, desired state, drift detection, sync, rollback, environment promotion. Then metrics for nodes, pods, apiserver and etcd. Then requests and limits, HPA, VPA and Cluster Autoscaler concepts, a load test that triggers a real scale event | Argo fighting a manual change. An HPA that will not scale because metrics-server is unhealthy. A scale-up that fails because there is nowhere to put the pod |

After every module: the AWS mapping, explained as architectural difference rather than a
lookup table.

**This block was planned before the distribution was chosen.** ADR-0006 selected K3s rather
than kubeadm, and ADR-0007 kept flannel rather than moving to Cilium, both on memory
grounds. The modules above are unchanged in content; two of the tools named in the original
version of this plan are not what runs.

---

## Part 2. Repository strategy

### What was planned: two repositories

| Repository | Contains | Who writes to it |
| --- | --- | --- |
| `zero-production` | Docs, ADRs, Terraform, application source, Dockerfiles, Helm charts, workflows, runbooks | Humans, via pull request |
| `zero-production-gitops` | Rendered environment state: which chart version and which image digest is deployed where | CI, mechanically |

The reasoning, which still holds:

1. **CI writing to the repository that triggers CI is a loop** you spend a career adding
   `[skip ci]` hacks to avoid.
2. **Different access models.** Argo CD needs read access to deployment state, not to
   application source. A compromised Argo instance should not be a source-code breach.
3. **The audit trail becomes clean.** `git log` on the GitOps repository is the production
   change log, which is a SOC 2 change-management control rather than a report written
   afterwards.
4. **Promotion becomes a diff.** Staging to production is a pull request changing one image
   digest.

### What exists: one repository

The split was never made. Argo CD reads `kubernetes/` inside this repository, as recorded
in ADR-0013. With one author, no CI, and no promotion between environments, none of the
four problems above has occurred yet.

**The split becomes necessary when CI starts writing deployment state**, which is Sprint 13.
It is still owed an ADR, numbered 0002 in the backlog below.

### Actual structure

```
zero-production/
  README.md
  PROGRESS.md            platform capability tracker and known gaps
  lab-mode.ps1           start and stop the cluster, with an etcd snapshot on shutdown
  argocd/                the Argo CD Application, applied by hand and outside the watched path
  docs/
    00-charter/          company profile, requirements, roadmap and standards
    01-architecture/     AWS reference, homelab design, resource budget, technology selection
    decisions/           ADR-0005 onward
    postmortems/
    runbooks/
  helm/                  chart values, input to Helm rather than Kubernetes objects
  kubernetes/            manifests, the path Argo CD watches
  scripts/               backup and fault injection
  sprints/               phase-by-phase work records
  terraform/
    lab/                 the five Helm releases running on the homelab
    aws/                 modules and environments for the reference architecture
```

**`helm/` and `kubernetes/` are separate for a specific reason.** A folder a GitOps tool
watches must contain only things that can be applied to a cluster, and a Helm values file
is input to Helm rather than a Kubernetes object. That restructure was forced by ADR-0013.

### Git strategy

**Planned:** trunk-based with short-lived branches, Conventional Commits driving semantic
versioning, protected `main` with required review and signed commits from M6.

**Current:** one author pushing to `main` directly, with commit messages written as plain
sentences rather than `feat:` and `fix:` prefixes. There is no review step, which ADR-0013
names as the missing half of "automation is not judgement", and no branch protection.

**Secrets never enter git**, and that one is real. The mechanism is in ADR-0014, and
`.gitignore` carries a tested comment block explaining the exception pattern. If a secret
ever does land: **rotate first, then clean history.** In that order, always. History
cleaning without rotation is theatre.

---

## Part 3. Architecture Decision Records

### ADR-0001. We will record architecture decisions

**Status:** Accepted
**Date:** 2026-08-27

**Context.** One person holds the reasoning behind this platform. When a second engineer
joins, or when somebody asks in month 14 why a component was chosen, or when a future
version of this team wants to reverse a decision, the reasoning has to exist outside one
head. Code shows *what*. Only a written record shows *why*, and *what was rejected*.

Undocumented decisions get re-litigated every six months, and rejected alternatives get
proposed again by people who do not know they were already considered.

**Decision.** Every decision that is expensive to reverse, affects more than one component,
or rejects a credible alternative gets a record in `docs/decisions/`, numbered
sequentially, never deleted. Superseded records are marked superseded and left in place,
because the history of a decision is part of the decision.

**Consequences.** Onboarding becomes reading rather than interrogation, and SOC 2
change-management evidence largely writes itself. The cost is work, at exactly the moment
building would be preferable. Mitigated by keeping records short: one screen, Context,
Decision, Alternatives rejected, Consequences, Revisit when.

**Requirements addressed:** BR-6, COMP-2, OPS-5

*This record lives in this document rather than in `docs/decisions/`, which is an
inconsistency with its own rule and is tracked as a gap.*

### The records as written

| ADR | Subject | Status |
| --- | --- | --- |
| 0001 | Record architecture decisions | In this document, not yet in `docs/decisions/` |
| 0002 | Two repositories, split platform and GitOps state | Not written. The split was not made; see Part 2 |
| 0003 | Environment strategy and isolation model | Not written |
| 0004 | Naming and tagging standards | Not written. Conventions are in use since the first node |
| 0005 | Virtualisation platform: VirtualBox with full Ubuntu guests | Accepted |
| 0006 | Kubernetes distribution: K3s with embedded etcd | Accepted |
| 0007 | Node network design: two adapters, static host-only addressing | Accepted |
| 0008 | Disabling Windows virtualisation-based security | Accepted |
| 0009 | Readiness probes and resource requests, no CPU limits | Accepted |
| 0010 | MetalLB and Traefik for external access | Accepted. Supersedes the ingress choice in 0006 |
| 0011 | A private certificate authority for lab TLS | Accepted |
| 0012 | Enforcing resource requests with a LimitRange | Accepted |
| 0013 | GitOps with Argo CD | Accepted |
| 0014 | Sealed Secrets for storing passwords in the repository | Accepted |
| 0015 | Metrics with Prometheus and Grafana | Accepted |
| 0016 | Black-box probing and alerting | Accepted |
| 0017 | Terraform, and who owns what | Accepted |
| 0018 | Terraform state in S3 | Accepted |
| 0019 | The AWS network | Accepted |
| 0020 | EKS: what we rent and what we still run | Accepted |
| 0021 | The database, and the two different disasters | Accepted |
| 0022 | Pod identities, starting with the load balancer controller | Accepted |

### Template

```markdown
# ADR-NNNN. <short title>

**Status:** Proposed | Accepted | Superseded by ADR-NNNN
**Decided:** YYYY-MM-DD
**Related:** <other records>

## Context
What forces are at play. What constraint or pain made this a decision rather than a
default. What happens if nothing is done.

## Decision
What is being done, stated as a decision and not as a discussion.

## Alternatives rejected
| Option | Why not |

## Consequences
What becomes easier. What becomes harder. What is now committed to.

## Revisit when
What would have to be true to reopen this.
```

---

## Where the plan and reality diverged

Four differences, each traceable to a decision rather than to drift.

**Planned VMware Workstation and WSL2 as the workstation. Built VirtualBox, no WSL2.**
VirtualBox was chosen in ADR-0005 because VMware carried the same conflict with the host
hypervisor while adding a second product to operate. WSL2 then became impossible rather
than merely unused: ADR-0008 disabled the Windows hypervisor to stop unexplained guest
hangs, **and everything depending on that hypervisor went with it.** A fix for one problem
removed a planned component, which is the clearest example in this project of decisions
having consequences outside their own subject.

**Planned kubeadm and Cilium. Built K3s and flannel.** Both on memory, both in ADR-0006 and
ADR-0007, and both recorded with what the choice costs: K3s hides the bootstrapping work
that kubeadm would have made explicit, and flannel means NetworkPolicy behaves differently
here than it would on a cluster running Calico or Cilium. That second difference has
already produced one wrong conclusion while debugging.

**Planned Vagrant for VM lifecycle. Built from an ISO and cloned.** Vagrant remains the
right answer for reproducibility and is still owed. The nodes today are a manual build
documented in `docs/runbooks/node-build.md`, which is a runbook rather than code.

**Planned two repositories. Built one.** Covered in Part 2. The reasoning for the split
still holds and none of its problems have arrived yet, because there is no CI.

The ADR backlog in the original version of this document predicted subjects for 0006 to
0012 that bear no relation to what was written. That is not a failure of planning so much
as evidence of what a day-one plan is worth: **the numbering survived and the subjects did
not**, because the order in which problems actually arrive is decided by the work rather
than by the plan.
