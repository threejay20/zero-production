# Technology selection and Kubernetes strategy

**Written:** 2026-08-27, during Sprint 0, before any hardware had been verified
**Corrected:** 2026-11-18. The comparison tables are unchanged. The verdicts and the status
of each component are corrected against what was built, and the divergences are listed at
the end.

Nothing here is chosen because it is popular. Every row has a requirement behind it, and
every rejected alternative has a reason that is not "it's worse".

---

## Part 1. Virtualisation and the Linux foundation

The decision everything else sits on.

| Option | Node realism | RAM cost | Stability on Win 11 Home | Reproducible | EKS relevance | Verdict |
| --- | --- | --- | --- | --- | --- | --- |
| **WSL2 only** | Low. Shared kernel, no real nodes, unusual networking | Very low | Excellent, a first-class Windows feature | Poor, distro state drifts silently | Low | Rejected as the cluster. Planned as the workstation, then **made impossible** by ADR-0008 |
| **Docker Desktop** | Low. Its Kubernetes is a single-node toy | 2 GB+ before anything runs | Good | Moderate | Low | Rejected. Heavy, opaque, and it hides the Linux mechanics this platform operates at |
| **Hyper-V** | High | Low, a type 1 hypervisor | **Not available on Windows 11 Home** | Good | High | Rejected on licensing |
| **VirtualBox 7** | High | Low | Acceptable, at a cost recorded in ADR-0008 | Good with Vagrant | High | **Built.** See ADR-0005 |
| **VMware Workstation Pro 17** | High | Low | Good. Free for personal use since 2024 | Good with Vagrant | High | Originally recommended. Rejected in ADR-0005: same conflict with the host hypervisor, and a second product to operate for no gain in capability |
| Multipass | Moderate. Uses VirtualBox on Home anyway | Low | Moderate | Moderate | Moderate | Rejected. A wrapper that hides the VM lifecycle |

**As built:** VirtualBox 7.2.6 running **two** Ubuntu Server 24.04 LTS machines, built from
an ISO and cloned. No WSL2, because ADR-0008 disabled the Windows hypervisor to stop
unexplained guest hangs and everything depending on it went too. Tooling runs natively on
Windows.

**Why full machines rather than containers acting as nodes:** a node that is really a
container has no init system, no disk of its own, no firewall of its own, no SSH story, and
it cannot be stopped in a way that produces a genuine `Node NotReady`. The answer to "the
node is gone, why are the pods still Terminating for five minutes" involves the node lease,
the node controller and pod eviction timeouts, and it is only observable on a machine that
genuinely stopped.

**Terraform and the hypervisor.** Terraform manages things with declarative APIs. A desktop
hypervisor on Windows Home does not offer a good one, and pretending otherwise produces
fragile community-provider code. So Terraform owns what has a real API: the Kubernetes and
Helm providers in `terraform/lab/`, and the AWS reference architecture in `terraform/aws/`,
which is planned against a real account and never applied. ADR-0017 records where the line
sits and why.

**Vagrant was planned for VM lifecycle and is not in use.** The nodes are a manual build
documented in `docs/runbooks/node-build.md`. A runbook is not code, and this is owed.

---

## Part 2. Component selection matrix

Status reads: **Running** in the homelab today, **Designed** as Terraform for AWS but never
applied, **Changed** by a later decision, or **Not built**.

| Component | Planned choice | Status | Why, and what changed |
| --- | --- | --- | --- |
| Guest OS | Ubuntu Server 24.04 LTS | **Running** | Matches the EKS-optimised AMI family, 5 years of support, and the ecosystem's examples assume the Debian family. Rejected: Rocky and Alma, excellent but off the documentation mainstream; Alpine, musl surprises |
| Kubernetes | K3s primary, kubeadm for one module, kind in CI | **Running**, partly | K3s runs, on two nodes. The kubeadm module has not happened and is the gap ADR-0006 names. kind in CI waits on there being CI |
| CNI | Cilium, replacing K3s' flannel | **Changed** | **flannel was kept.** Cilium's 250 MB did not fit the measured 2242 MB budget. The cost is recorded in ADR-0006: K3s bundles kube-router for NetworkPolicy, which **rejects** blocked traffic where Calico and Cilium **drop** it, and that difference already produced one wrong conclusion while debugging |
| Ingress | ingress-nginx | **Changed** | **Traefik.** ingress-nginx was retired by the Kubernetes project in March 2026, with no further releases or security patches, discovered when checking its version before installing. ADR-0010. Measured at 18 MB against the 150 MB budgeted for ingress-nginx |
| TLS | cert-manager | **Running** | A private certificate authority inside the cluster, because `.lab` is not a real domain so Let's Encrypt cannot validate it. ADR-0011. Measured 47 MB against 100 budgeted |
| Database | PostgreSQL via CloudNativePG | **Designed**, differently | No database runs in the homelab. The AWS design uses RDS PostgreSQL with a Multi-AZ standby, 35 days of backups and a password AWS generates and holds. ADR-0021 |
| Cache | Redis | **Not built** | Waits on the application |
| Queue | NATS JetStream | **Not built** | Waits on the application. Chosen over RabbitMQ on footprint and over Kafka as the wrong tool by two orders of magnitude at this scale |
| Object storage | MinIO | **Not built** | And partly reversed: ADR-0018 rejected in-cluster object storage for Terraform state, because a record that dies with the thing it describes is decoration. S3 is used instead |
| Secrets | Vault, standalone | **Changed** | **Sealed Secrets.** Vault's 200 MB did not fit. Sealed Secrets encrypts to the cluster's public key so the encrypted file lives in git safely. ADR-0014, measured at 10 MB. Vault or External Secrets remains the right answer at scale and is deferred, not dismissed |
| Metrics | kube-prometheus-stack, tuned down | **Running** | Two days of retention at 60 second sampling, four K3s-specific monitors disabled. ADR-0015. Measured 356 MB against 350 budgeted |
| Dashboards | Grafana | **Running** | **The worst estimate in the project.** Budgeted 128 MB, measured 381 MB, because it runs three containers rather than one |
| Logs | Loki with Promtail or Alloy | **Not built** | Still the right call over Elasticsearch, which needs 2 GB minimum and would consume half the workload budget alone |
| Tracing | OpenTelemetry now, Tempo later | **Not built** | |
| Alerting | Alertmanager | **Running** | Two rules of our own, delivered by email, with a dead man's switch routed to the inbox rather than discarded. ADR-0016. Measured 37 MB against 60 budgeted |
| GitOps | Argo CD | **Running** | Chosen over Flux because the interface makes reconciliation and drift visible, which paid for itself immediately. ADR-0013. **Measured 192 MB against 700 budgeted**, the largest overestimate in the matrix |
| Packaging | Helm | **Running** | Values live in `helm/`, deliberately outside the path Argo CD watches, because a GitOps folder must contain only things applicable to a cluster |
| CI | GitHub Actions | **Not built** | Sprint 13 |
| Registry | GHCR now, ECR in the AWS tree | **Not built** | Waits on there being an image to push |
| Image scanning | Trivy | **Not built** | One binary covering images, filesystems, IaC and manifests remains the right call with one engineer |
| Policy | Kyverno | **Changed** | **A LimitRange instead.** Kyverno's estimated 300 MB against a 2.3 GB budget, to solve a problem a built-in feature already solves. ADR-0012 records that this closes one gap out of several, and that Kyverno supersedes it when memory allows |
| Config management | Ansible | **Not built** | The nodes were hardened by hand against `docs/runbooks/node-build.md`. Owed, alongside Vagrant |
| Backups | Velero, plus database backups to MinIO | **Changed** | etcd snapshots taken on shutdown by `lab-mode.ps1`, copied off the virtual machine and checksum-verified. **Never restored from**, which is the largest open risk in the project |

Deliberately **not** installed, and why:

**Service mesh.** 1 GB or more, and at this scale there is nothing it solves that
NetworkPolicy plus good instrumentation does not. It becomes a conversation when mTLS
between services is a SOC 2 requirement.

**Elasticsearch.** 2 GB minimum. Not a trade-off on 16 GB, a non-starter.

**Jenkins.** A server to operate, patch and secure, replacing something free and managed.

**Kafka.** The wrong tool at this scale by two orders of magnitude.

**Nested virtualisation.** Fragile on this hardware, and the failure modes belong to the
hypervisor rather than to Kubernetes.

---

## Part 3. Kubernetes strategy

### The distributions, honestly compared

| Distribution | What it really is | RAM for 3 nodes | Control-plane assembly is visible | Real Linux node operations | Production similarity | EKS relevance |
| --- | --- | --- | --- | --- | --- | --- |
| **kubeadm** | The upstream way to bootstrap a real cluster. Separate etcd, apiserver, scheduler and controller-manager as static pods, real PKI you generate | ~4.5 GB minimum | **Yes, completely** | Yes | Highest | Moderate. EKS hides all of it, and understanding it is what lets you debug EKS |
| **K3s** | Certified conformant Kubernetes as a single ~70 MB binary. Same API, same objects, same controllers. Bundles SQLite or embedded etcd, and ships Traefik, ServiceLB and local-path by default | ~1.6 GB | No, it assembles itself | Yes, real nodes | High | High. Same API surface, same manifests, same charts |
| **k3d** | K3s where each node is a Docker container | ~1.2 GB | No | **No.** No systemd, no real disk, no firewall | Moderate | Moderate |
| **kind** | Upstream Kubernetes, nodes as Docker containers | ~1.5 GB | Partially | No | Moderate | Moderate. Excellent in CI |
| **Minikube** | A local-development cluster with many drivers | ~2 GB | No | Barely | Low | Low |
| **MicroK8s** | Canonical's snap-packaged distribution | ~1.5 GB | No | Yes | Moderate | Low. Snap-specific behaviour is a dead end |

### What was planned: three clusters

| Cluster | Distribution | Shape | RAM | Purpose |
| --- | --- | --- | --- | --- |
| `zp-lab` | kubeadm on 3 VMs | 1 control plane, 2 workers | ~6.5 GB | etcd, the PKI, static pods, kubelet bootstrap, certificate rotation, upgrades |
| `zp-dev` | K3s on 3 VMs | 1 server, 2 agents | ~6.5 GB | Everything else |
| `zp-ci` | kind on a hosted runner | 1 node | 0 locally | Disposable validation per pull request |

### What exists: one cluster, two nodes

`zp-dev` only, K3s v1.36.4, one server and one agent, 2560 MB each.

The three-cluster plan assumed 6.5 GB per cluster could be found. The measured figure after
the host keeps 1.5 GB for itself is about 5 GB total, for everything. `zp-lab` on kubeadm
would need 4.5 GB on its own and cannot coexist with `zp-dev`. `zp-ci` waits on CI existing.

| Node | Role | Labels | AWS analogue |
| --- | --- | --- | --- |
| `zp-cp-1` | K3s server and the only control plane | `node-role.kubernetes.io/control-plane`, untainted so its memory is usable, which is itself a trade-off | EKS managed control plane, except AWS runs three across three zones and this runs one |
| `zp-w-1` | Worker | `workload=general`, used by ADR-0015 to pin the observability stack away from etcd | Managed node group |

The planned third node, `zp-w-2` for stateful workloads, does not exist. Node affinity and
drain behaviour on a stateful workload remain unexercised.

### The four defaults that were switched off

Each removes something that would otherwise work invisibly.

| Default | Decision | Outcome |
| --- | --- | --- |
| Bundled Traefik | Disabled, then installed from the upstream chart ourselves | Pinned version, values in git, upgrades reviewable. ADR-0010 |
| ServiceLB | Disabled | `type: LoadBalancer` sat pending until MetalLB was installed, which is the defining constraint of bare metal made visible |
| SQLite datastore | Replaced with embedded etcd | Costs roughly 200 MB. Makes backup, restore and quorum real operations rather than a different product's |
| flannel | **Planned for replacement by Cilium, and kept** | The one that did not happen. NetworkPolicy works through kube-router, with the reject-versus-drop difference recorded in ADR-0006 |

`local-path-provisioner` was also planned for removal and was left in place. It runs, and
three of its properties were read off the storage class and accepted deliberately in
ADR-0015: volumes bind to one node forever, deletion is permanent, and **the size cannot be
increased**.

### What this gains and loses against a production cluster

**Gained.** Every Kubernetes API object behaves identically; a Deployment rollout here is
the same reconciliation as on EKS. Full root on the nodes, so kubelet logs, containerd and
iptables are all reachable. And it is free, so it can be destroyed and rebuilt without a
budget conversation.

**Lost, and stated plainly.**

**No real high availability.** One control plane, one host, one disk, one power supply.

**No cloud controller manager.** `type: LoadBalancer` summons nothing, node lifecycle is
not tied to a scaling group, and no volumes appear on demand. MetalLB and local-path fill
the gap functionally, not conceptually.

**No identity system.** Pod identities, the most important EKS-specific concept, have no
local equivalent. ADR-0022 designs them for AWS; nothing here approximates them.

**No node autoscaling.** The laptop is the laptop.

**Scale is a toy.** Tens of requests per second, not thousands. A load test here shows the
mechanism of scaling, not its limits.

---

## Where the plan and reality diverged

**VMware and WSL2 became VirtualBox and nothing.** VMware was rejected in ADR-0005 for
carrying the same host-hypervisor conflict while adding a product to operate. WSL2 then
became impossible rather than merely unused, because ADR-0008 disabled the Windows
hypervisor to stop unexplained guest hangs **and everything depending on that hypervisor
went with it.** A fix for one problem removed a planned component.

**Three clusters became one, and three nodes became two.** Arithmetic. 6.5 GB per cluster
against about 5 GB total for everything.

**Cilium stayed flannel and Kyverno became a LimitRange.** Both on memory, both recorded
with what the choice costs rather than presented as preferences.

**ingress-nginx became Traefik for a reason nobody planned for.** The most widely deployed
ingress controller was retired by its own maintainers between this document being written
and the install being attempted. Found by checking the current version first.

**Vault became Sealed Secrets, and MinIO became S3.** The first on memory. The second is
the more interesting one: ADR-0018 rejected in-cluster object storage for Terraform state
on the grounds that **the moment you most need the record of how to rebuild the cluster is
the moment the cluster is gone.** That is the same mistake the company was making on day
one with database backups written to the same disk as the database.

**The budget estimates were wrong in both directions and the errors were instructive.**
Argo CD was budgeted at 700 MB and measured at 192. Grafana was budgeted at 128 MB and
measured at 381, because it runs three containers rather than one. Traefik replaced a
150 MB line item at 18 MB. **The totals were roughly right and the distribution was badly
wrong**, which is the usual shape of a capacity estimate made before anything is running.
