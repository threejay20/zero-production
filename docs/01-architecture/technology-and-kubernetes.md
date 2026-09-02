# Technology selection and Kubernetes strategy

Nothing on this page is here because it is popular. Every row has a requirement ID behind it, and every rejected alternative has a reason that is not "it's worse".

---

## Part 1. Virtualisation and the Linux foundation

The decision that everything else sits on. It is worth getting slow and right.

| Option | Learning value | K8s realism | RAM cost | Stability on Win 11 Home | Reproducible | EKS relevance | Verdict |
| --- | --- | --- | --- | --- | --- | --- | --- |
| **WSL2 only** | Low for infrastructure | Low. Shared kernel, no real nodes, unusual networking, no systemd by default in older builds | Very low | Excellent, it is a first-class Windows feature | Poor, distro state drifts silently | Low | **Adopted, but as the workstation, not as the cluster** |
| **Docker Desktop** | Low | Low. Its Kubernetes is a single node toy | 2 GB+ before you run anything | Good | Moderate | Low | Rejected. Heavy, opaque, and it hides exactly the Linux mechanics we are here to learn |
| **Hyper-V** | High | High | Low, it is a type 1 hypervisor | **Not available on Windows 11 Home** | Good | High | Rejected on licensing grounds. Verify on the real machine |
| **VirtualBox 7** | High | High | Low | Acceptable. Coexists with the Windows Hypervisor Platform that WSL2 needs, at a performance cost | Good with Vagrant | High | **Viable fallback** |
| **VMware Workstation Pro 17** | High | High | Low | Good. Free for personal use since 2024, better WHP coexistence than VirtualBox | Good with Vagrant | High | **Recommended primary** |
| Multipass | Moderate | Moderate | Low | Uses VirtualBox on Home | Moderate | Moderate | Rejected. A thin wrapper that hides the VM lifecycle we want to learn |

**Decision (provisional, pending machine verification in assignment A0-01):**

* **WSL2 (Ubuntu 24.04)** as `zp-workstation`. This is the jump box: kubectl, helm, terraform, ansible, git, aws cli, k9s, trivy. Not a cluster.
* **VMware Workstation Pro 17** running three **Ubuntu Server 24.04 LTS** VMs as the cluster nodes.
* **Vagrant + cloud-init** for VM lifecycle, so a node is a file in Git and not a thing you clicked.

**Why real VMs and not containers-as-nodes:** because Phase 2 is about Linux, and a node that is really a container has no init system worth learning, no disk of its own, no firewall of its own, no SSH story, and it cannot be shut down in a way that teaches you what `Node NotReady` actually feels like. When we get to "the node is gone, why are the pods still Terminating for five minutes", the answer involves the node lease, the node controller, and pod eviction timeouts, and it is only convincing on a machine that genuinely stopped.

**The uncomfortable truth about Terraform here:** Terraform manages things with declarative APIs. A desktop hypervisor on Windows Home does not offer a good one. Pretending otherwise produces fragile community-provider code that teaches bad habits. So:

* **Vagrant** provisions VMs. Reproducible, committed to Git, honest about what it is.
* **Terraform** manages everything that does have a real API: the Kubernetes provider, the Helm provider, Vault, MinIO, DNS, and a genuine AWS free-tier account.
* A `terraform/aws-reference/` tree holds the real production architecture, validated and `plan`-ed in CI against AWS, applied only in short deliberate windows. The portfolio gets authentic AWS IaC; the bank account survives.

---

## Part 2. Component selection matrix

| Component | Choice | Why this one | Rejected, and why | AWS equivalent | RAM | Req |
| --- | --- | --- | --- | --- | --- | --- |
| Guest OS | Ubuntu Server 24.04 LTS | Matches the EKS-optimised AMI family, 5 years of support, largest volume of production documentation | Rocky/Alma: excellent, but the Kubernetes ecosystem's default examples assume Debian family. Alpine: musl surprises, poor for learning | Amazon Linux 2023 / EC2 | n/a | TR-1 |
| Kubernetes | **K3s** primary, **kubeadm** for one deep module, **kind** in CI | See Part 3 | See Part 3 | EKS | see Part 3 | TR-3 |
| CNI | Cilium (replacing K3s' flannel) | eBPF, real NetworkPolicy including L7, Hubble gives us flow visibility which makes NetworkPolicy debuggable instead of mystifying | Flannel: no NetworkPolicy, fails SEC-7 outright. Calico: fine and widely used, but iptables mode teaches less and Cilium is what the VPC CNI's policy story is converging toward | Amazon VPC CNI + security groups | ~250 MB | SEC-7 |
| Ingress | ingress-nginx | The most widely deployed ingress controller; its config maps closest to an ALB listener rule mental model; huge troubleshooting corpus, which matters because Phase 6 deliberately breaks it | Traefik: K3s ships it and it is good, but we want to practise removing a distro default. Gateway API: the future, and we will migrate to it later as a deliberate exercise | ALB + AWS Load Balancer Controller | 150 MB | AR-1 |
| TLS | cert-manager | The standard. ACME, internal CA, automatic renewal. Directly addresses two real expiry outages | Manual certbot: it is what caused the outages | ACM | 100 MB | TR-8 |
| Database | PostgreSQL, via CloudNativePG | Postgres because the app already uses it. CNPG because it teaches operators, and because it does streaming replication, failover and backups declaratively, which is the closest honest analogue to RDS behaviour | Bare StatefulSet: teaches PVs well but nothing about operators or failover. Bitnami chart: convenient, hides everything | RDS PostgreSQL Multi-AZ | 512 MB | TR-7, DR-1 |
| Cache | Redis | Already in the app. Small, well understood | Valkey: the licensing-clean fork and a fine choice; revisit if Redis licensing bites | ElastiCache Redis | 128 MB | NFR-2 |
| Queue | NATS JetStream | 128 MB and a single binary against RabbitMQ's ~400 MB JVM-free-but-heavy footprint. Persistence, at-least-once, dead letter equivalent. Forces us to build idempotency explicitly, which is the actual lesson | RabbitMQ: heavier, and its routing model is richer than we need. Kafka: absurd at this scale, roughly 1 GB before it does anything | SQS + SNS | 128 MB | NFR-3 |
| Object storage | MinIO | S3 API compatible, so the application code that works here works unmodified against S3 | Ceph: production-grade and completely out of budget on 16 GB. SeaweedFS: interesting, smaller community | S3 | 512 MB | DR-3 |
| Secrets | Vault, standalone | Teaches dynamic secrets, leases, policies and Kubernetes auth, which is the same conceptual shape as IRSA. Also gives us dynamic database credentials, which is the answer to SEC-6 | SOPS + age: excellent for GitOps secrets and we will use it too, but it is encryption at rest in Git, not a secret manager. External Secrets Operator: the bridge, adopted alongside Vault | Secrets Manager + IRSA | 200 MB | SEC-1, SEC-3 |
| Metrics | Prometheus + kube-prometheus-stack, tuned down | The de facto standard, and the query language is a genuine interview subject | VictoriaMetrics: lower memory and genuinely tempting on 16 GB; rejected because Prometheus is what the market asks about and AMP is Prometheus-compatible | Amazon Managed Prometheus | 800 MB | TR-6 |
| Dashboards | Grafana | Universal, and AMG is literally hosted Grafana | Nothing serious competes | Amazon Managed Grafana | 200 MB | TR-6 |
| Logs | Loki + Promtail/Alloy | Indexes labels not content, so it costs a fraction of Elasticsearch's RAM. On a 16 GB laptop, an ELK stack is not a trade-off, it is a non-starter | Elasticsearch: 2 GB minimum, would consume half the workload budget alone. CloudWatch Logs: not available locally | CloudWatch Logs / OpenSearch | 350 MB | TR-6, COMP-6 |
| Tracing | OpenTelemetry SDK now, Tempo later | Instrument the app early because retrofitting trace context is painful. Run the backend only during the tracing module | Jaeger: fine, but Tempo shares Loki's object-store design and Grafana integration | X-Ray or Managed Tempo | 300 MB, profile-gated | TR-6, NFR-1 |
| Alerting | Alertmanager | Ships with Prometheus, real routing, inhibition and silencing | PagerDuty: costs money and there is no rotation until M12 | CloudWatch Alarms + SNS | 60 MB | OPS-1 |
| GitOps | Argo CD | Chosen over Flux for two reasons that matter here: the UI makes reconciliation and drift *visible*, which is the concept being taught, and ApplicationSets model environment promotion cleanly. Flux is lighter and arguably more elegant; Argo wins on pedagogy and on market share | Flux: revisit if 700 MB proves too expensive | ArgoCD on EKS, or CodePipeline for non-K8s | 700 MB | TR-5 |
| Packaging | Helm | The industry default. Charts are a portfolio artifact and an interview subject | Kustomize: better for overlays and we will use it inside Argo where it fits. Not either/or | Helm on EKS | n/a | TR-3 |
| CI | GitHub Actions | Free for public repos, OIDC to AWS with no static keys, and it is where the portfolio lives | Self-hosted runner on the laptop: would consume the lab's RAM. GitLab CI: another platform to operate | CodeBuild / CodePipeline | 0 on the laptop | SEC-1, DEV-2 |
| Registry | GHCR now, ECR in the AWS tree | Free, integrated with Actions, supports immutable digests | Docker Hub: rate limits will bite | ECR | 0 | TR-4 |
| Image scanning | Trivy | One binary, scans images, filesystems, IaC and Kubernetes manifests. One tool covering four scan types is the right call when there is one engineer | Snyk/Grype: good, more moving parts or more money | ECR scanning / Inspector | 250 MB when the operator runs | SEC-9, SEC-10 |
| Policy | Kyverno | Policies are written as Kubernetes YAML, so the team can read them without learning Rego | OPA/Gatekeeper: more powerful, Rego is a real learning tax that buys us nothing at 19 people. Revisit at scale | Pod Security Standards + admission controllers | 300 MB | SEC-8 |
| Config management | Ansible | Configures the VMs before K3s exists: users, SSH hardening, firewall, kernel params. Agentless, idempotent | Shell scripts: not idempotent, not reviewable. Puppet/Chef: too heavy for three nodes | EC2 user data / SSM / Image Builder | 0 | TR-1, SEC-5 |
| Backups | Velero + CNPG backups to MinIO, replicated off-box | Velero is the Kubernetes-native answer and it is what a real shop uses | Manual `kubectl get -o yaml`: not a backup strategy | AWS Backup + RDS snapshots | 200 MB, profile-gated | DR-6, DR-7 |

Deliberately **not** installed, and why:

* **Service mesh (Istio, Linkerd).** 1 GB+, and at 19 people with 4 services there is nothing it solves that NetworkPolicy plus good instrumentation does not. It goes on the M18 list when mTLS between services becomes a SOC 2 conversation.
* **Elasticsearch.** Covered above. RAM.
* **Jenkins.** A server to operate, patch and secure, replacing something that is free and managed.
* **Kafka.** Wrong tool at this scale by two orders of magnitude.
* **A second hypervisor layer or nested virtualisation.** Fragile on this hardware, and the failure modes are the hypervisor's, not Kubernetes'.

---

## Part 3. Kubernetes strategy

### The distributions, honestly compared

| Distribution | What it really is | RAM for a 3 node setup | Teaches control-plane assembly | Teaches Linux node operations | Production similarity | EKS relevance |
| --- | --- | --- | --- | --- | --- | --- |
| **kubeadm** | The upstream way to bootstrap a real cluster. Separate etcd, apiserver, scheduler, controller-manager as static pods, real PKI you generate | ~4.5 GB minimum | **Yes, completely** | Yes | Highest | Moderate. EKS hides all of it, but understanding it is what lets you debug EKS |
| **K3s** | Certified conformant Kubernetes as a single ~70 MB binary. Same API, same objects, same controllers. Bundles SQLite or embedded etcd, and ships Traefik, ServiceLB and local-path by default | ~1.6 GB | No, it assembles itself | Yes, real nodes | High | High. Same API surface, same manifests, same Helm charts |
| **k3d** | K3s where each "node" is a Docker container | ~1.2 GB | No | **No.** No systemd, no real disk, no firewall | Moderate | Moderate |
| **kind** | Upstream Kubernetes, nodes as Docker containers | ~1.5 GB | Partially | No | Moderate | Moderate. Excellent in CI |
| **Minikube** | A local-development cluster with many drivers | ~2 GB | No | Barely | Low | Low |
| **MicroK8s** | Canonical's snap-packaged distribution | ~1.5 GB | No | Yes | Moderate | Low. Snap-specific behaviour is a dead end |

### The decision: three clusters, three jobs, never all at once

Choosing one distribution would mean choosing which lesson to skip. So we do not.

| Cluster | Distribution | Shape | RAM | When it runs | What it exists to teach |
| --- | --- | --- | --- | --- | --- |
| **`zp-lab`** | kubeadm on 3 Ubuntu VMs | 1 control plane + 2 workers | ~6.5 GB | One module only, then destroyed and rebuilt on demand | etcd, the PKI, static pods, `kubelet` bootstrap, certificate rotation, `kubeadm upgrade`, what a control plane actually *is*. This is the module that makes EKS make sense |
| **`zp-dev`** | K3s on 3 Ubuntu VMs | 1 server + 2 agents | ~6.5 GB | Almost every working day | Everything else: workloads, Helm, GitOps, observability, storage, security, scaling, troubleshooting |
| **`zp-ci`** | kind, on a GitHub-hosted runner | 1 node | 0 on the laptop | Every pull request | Fast, disposable validation of manifests and charts. Costs us nothing |

K3s configuration decisions, each of which is itself a lesson:

* **Disable the bundled Traefik** and install ingress-nginx ourselves. Removing a distribution's opinionated default and replacing it is a real operational skill, and it forces us to understand what the default was doing.
* **Disable ServiceLB (klipper)**, then feel the pain of `type: LoadBalancer` staying `<pending>`, then install MetalLB and understand why a bare-metal cluster needs it and why EKS does not.
* **Disable local-path-provisioner** initially so that a PVC sits `Pending` and we have to explain StorageClasses and dynamic provisioning before we fix it. Then re-enable it.
* **Replace flannel with Cilium**, because SEC-7 requires NetworkPolicy and flannel cannot do it.
* **Use embedded etcd, not SQLite**, so that etcd backup and restore is a real exercise.

Each of those four "disable" decisions deliberately breaks something that would otherwise work by magic. That is the whole point. Rule 4 says Kubernetes must not become YAML memorisation; the antidote is making the platform's defaults visible by removing them.

### Node roles

| Node | Role | Taints and labels | AWS analogue |
| --- | --- | --- | --- |
| `zp-cp-1` | K3s server, and the only control plane | `node-role.kubernetes.io/control-plane`, tainted `NoSchedule` initially, then untainted so we can use its RAM, which is itself a documented trade-off | EKS managed control plane, except AWS runs three of them in three AZs and we run one |
| `zp-w-1` | Worker, general | `workload=general` | On-Demand managed node group |
| `zp-w-2` | Worker, burst and stateful | `workload=data`, hosts Postgres and MinIO so we can practise node affinity and drain behaviour on a stateful workload | Spot node group, plus EBS-backed stateful workloads |

### What we gain and lose against a real production cluster

Gained:

* Every Kubernetes API object behaves identically. A Deployment rollout on K3s is byte-for-byte the same reconciliation as on EKS.
* Full root on the nodes, which EKS Fargate and even managed node groups discourage. We can read kubelet logs, break containerd, inspect iptables and ruin things productively.
* Free. We can destroy and rebuild the cluster twenty times, which is the fastest way to learn it.

Lost, and stated plainly:

* **No real high availability.** One control plane, one host, one disk.
* **No cloud controller manager.** `type: LoadBalancer` does not summon an ALB, node lifecycle is not tied to an ASG, and EBS volumes do not appear. MetalLB and local-path fill the gap functionally but not conceptually, and we will document that.
* **No IAM.** IRSA, the single most important EKS-specific concept, has no local equivalent. We approximate the thinking with Vault's Kubernetes auth and we call the difference out explicitly.
* **No node autoscaling.** The laptop is the laptop.
* **Scale is a toy.** 44 requests per second, not 5,000. Load tests teach the mechanism of scaling, not its limits.

The correct framing in an interview is not "I ran Kubernetes on my laptop". It is: **"I ran a three-node cluster locally to learn the control loop, the failure modes and the operational mechanics, and I designed the equivalent production platform on AWS. Here is where the two differ and why."** That answer separates a senior candidate from a certificate holder.
