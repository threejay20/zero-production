# Architecture, high level

Two architectures. One is the target, one is the workshop.

---

## Part 1. AWS reference production architecture

This is what ShiftPilot should look like at roughly M12: 60 K employees, 400 tenants, 900 requests per second at peak, inside an 8,000 USD per month budget.

### Diagram

```mermaid
flowchart TB
    U["Employees and managers<br/>phones and browsers"]
    R53["Route 53<br/>DNS, health checks, failover"]
    CF["CloudFront + WAF<br/>static assets, TLS, edge caching"]
    ACM["ACM<br/>certificates, auto renewal"]

    U --> R53 --> CF
    ACM -.-> CF
    ACM -.-> ALB

    subgraph VPC["VPC 10.20.0.0/16, eu-or-us region, 3 Availability Zones"]
      direction TB

      subgraph PUB["Public subnets, one per AZ, /24"]
        ALB["Application Load Balancer<br/>TLS termination, host and path routing"]
        NAT["NAT Gateway<br/>one per AZ"]
      end

      subgraph PRIV["Private application subnets, one per AZ, /20"]
        subgraph EKS["Amazon EKS, managed control plane across 3 AZs"]
          NG1["Managed node group: general<br/>On-Demand, baseline capacity"]
          NG2["Managed node group: burst<br/>Spot, absorbs shift-boundary spikes"]
          API["api pods"]
          WEB["web pods"]
          WRK["worker pods"]
        end
      end

      subgraph DATA["Private data subnets, one per AZ, /24, no route to the internet"]
        RDS[("RDS PostgreSQL<br/>Multi-AZ, synchronous standby<br/>+ read replica")]
        REDIS[("ElastiCache Redis<br/>Multi-AZ, cache and sessions")]
      end
    end

    CF --> ALB
    ALB --> EKS
    NG1 --- API
    NG2 --- WRK
    API --> RDS
    API --> REDIS
    API --> SQS["SQS<br/>payroll and notification queues<br/>+ dead letter queue"]
    SQS --> WRK
    WRK --> RDS
    API --> S3["S3<br/>clock-in photos, exports, backups<br/>versioned, lifecycle to Glacier"]
    CF --> S3

    ECR["ECR<br/>image registry, scan on push"] -.pull.-> EKS
    SM["Secrets Manager<br/>+ Parameter Store"] -.IRSA.-> EKS
    KMS["KMS<br/>customer managed keys"] -.-> RDS
    KMS -.-> S3

    subgraph OBS["Observability"]
      AMP["Managed Prometheus"]
      AMG["Managed Grafana"]
      CW["CloudWatch Logs<br/>+ OpenSearch or Loki"]
      XR["OpenTelemetry to X-Ray or Tempo"]
    end
    EKS -.-> OBS

    CT["CloudTrail + Config + GuardDuty<br/>audit, drift, threat detection"]
    VPC -.-> CT
```

### Why each layer exists

| Layer | What it does | Why it exists here | Requirement |
| --- | --- | --- | --- |
| Route 53 | Authoritative DNS, health checks, failover records | DNS is the only lever that redirects traffic when a whole region is gone. It is the first component of any DR plan | DR-8, TR-8 |
| CloudFront + WAF | Edge cache and L7 filtering | The PWA is static; serving it from the edge cuts origin load and gives the freezer-with-one-bar user a fighting chance. WAF absorbs credential stuffing against the login endpoint | NFR-5, SEC-12 |
| ACM | Issues and auto-renews certificates | Kavira has already had two expiry outages. Certificate renewal must never be a human task | TR-8 |
| ALB | TLS termination, host and path routing, health checks | Kubernetes needs something in front of it with a stable public address that spans AZs. In EKS this is created by the AWS Load Balancer Controller from an Ingress object | AR-1 |
| Public subnets | Hold only the ALB and NAT | Nothing that holds data is ever reachable from the internet. This is the single most important line in the network design | SEC-7 |
| NAT Gateway, one per AZ | Outbound internet for private workloads | One NAT per AZ, not one shared, so an AZ failure does not take out egress for the survivors. **This is also the most commonly underestimated line item on an AWS bill**, roughly 33 USD/month each plus 0.045 USD per GB processed | AR-1, BR-5 |
| EKS managed control plane | API server, etcd, scheduler, controller manager, run by AWS across 3 AZs | We do not want to be the team that operates etcd. AWS charges 0.10 USD/hour, about 73 USD/month, and it is worth every cent | AR-1 |
| Two node groups | On-Demand baseline plus Spot burst | The traffic shape is 4 rps for 22 hours and 44 rps for 30 minutes. Paying On-Demand for peak capacity all day is burning runway. Spot handles the burst and workers; interruption is acceptable for stateless pods and retryable jobs | SR-1, SR-3, BR-5 |
| RDS PostgreSQL Multi-AZ | Managed Postgres with a synchronous standby in another AZ | TR-7. Time punches are money. Automatic failover in 60 to 120 s, automated backups, point-in-time recovery to any second in the retention window. Reproducing this ourselves is a full-time job | DR-1, TR-7 |
| Read replica | Async copy for reporting and payroll queries | The payroll export must not compete with clock-in writes for the primary's I/O | NFR-3, SR-4 |
| ElastiCache Redis | Session store, schedule cache, rate limiting | Cuts read pressure at the spike and gives us a distributed rate limiter for the login endpoint | NFR-2, SR-1 |
| SQS + DLQ | Durable work queues | The payroll export must survive a worker crash mid-run without double-paying anyone. Queue plus idempotency key plus dead letter queue | DR-1, NFR-3 |
| S3 | Photos, exports, backups | Eleven nines of durability, versioning, object lock for immutable backups, lifecycle rules to Glacier | DR-3, DR-6 |
| ECR | Private image registry with scan on push | Build once, promote by digest. Scanning at the registry catches CVEs published after the build | TR-4, SEC-9 |
| Secrets Manager, IRSA | Secrets with rotation and audit; pods assume IAM roles | No static keys in the cluster. A pod's identity is its ServiceAccount, mapped to an IAM role through OIDC | SEC-1, SEC-3 |
| KMS | Customer managed encryption keys | Encryption at rest with keys we control and can revoke, and every use is logged | SEC-4 |
| AMP, AMG, CloudWatch, OTel | Metrics, dashboards, logs, traces | We are blind today. This is the layer that turns "the site is slow" into a cause | TR-6, NFR-7 |
| CloudTrail, Config, GuardDuty | Audit trail, drift detection, threat detection | These are SOC 2 evidence generators as much as they are security tools | COMP-1, COMP-2, SEC-11 |

### What AWS manages versus what I manage

| Component | AWS operates | I operate |
| --- | --- | --- |
| EKS control plane | API server, etcd, scheduler, controller manager, their patching, their HA, their backups | Kubernetes version upgrades, add-on versions, RBAC, admission policy, everything I deploy into it |
| EKS worker nodes | The AMI, and node replacement if I use managed groups | Node group sizing, taints and labels, kubelet config, draining during upgrades, capacity planning |
| RDS | The engine, OS patching, failover, backup mechanics, replication | Schema, indexes, query performance, parameter groups, connection pooling, when to fail over |
| ElastiCache | Node replacement, patching, replication | Eviction policy, memory sizing, key design, what happens when the cache is cold |
| ALB | The load balancers themselves, their scaling, their AZ spread | Listener rules, target group health checks, the Ingress that generates it all |
| S3 | Durability, availability, scaling | Bucket policies, encryption, lifecycle, versioning, public access blocks |
| Secrets Manager | Storage, encryption, rotation infrastructure | Rotation lambdas, access policy, which secrets exist |
| Nothing | Nothing | Cost. AWS will happily let me spend 30,000 USD a month. |

The mental model: **AWS sells undifferentiated heavy lifting. It does not sell architecture, and it does not sell judgement.**

### Where real high availability actually comes from on AWS

Not from having three of something. From three of something in **three separate physical buildings with separate power, separate cooling and separate network paths**, which is what an Availability Zone is.

| Failure | What survives it on AWS | Why |
| --- | --- | --- |
| One EC2 instance dies | Yes | ASG replaces it, other nodes in other AZs keep serving |
| One rack loses power | Yes | Different AZ, different building |
| A whole AZ goes offline | Yes | ALB stops routing there, EKS reschedules, RDS fails over to the standby, NAT in surviving AZs still works |
| A whole region goes offline | Only with DR-8 in place | Requires a second region, cross-region backups, and a Route 53 failover. Costs real money, which is why it is an M18 item |

---

## Part 2. Homelab architecture

### The hard constraints

| Constraint | Consequence |
| --- | --- |
| One physical laptop | No real HA. Ever. Full stop. |
| 16 GB RAM, of which Windows needs about 6 | Roughly 8.5 GB usable for the lab. This is the binding constraint on everything |
| Windows 11 **Home** | Hyper-V Manager and the full Hyper-V role are Pro and above. WSL2 works because it uses the Virtual Machine Platform, which Home does have. **This must be verified on the actual machine before any decision is final** |
| One NIC, one flat host network | Cannot model public and private subnets, route tables or NAT gateways the way a VPC does. We approximate with host-only networks, per-node firewalls and NetworkPolicies, and we document the gap |
| No second machine | Backups that live on the same disk are not backups. We will need an off-box target |

### Diagram

```mermaid
flowchart TB
    subgraph WIN["HP ENVY 17, Windows 11 Home, i7-1260P, 16 GB"]
      direction TB
      HOST["Windows host<br/>browser, VS Code, Teams<br/>reserved: 6.0 GB"]

      subgraph WSL["WSL2: zp-workstation, 1.5 GB"]
        TOOLS["kubectl, helm, terraform, ansible<br/>git, aws cli, k9s, trivy<br/>this is my jump box, not a cluster"]
      end

      subgraph HV["Type 2 hypervisor, host-only network 192.168.56.0/24"]
        direction TB
        N1["zp-cp-1  192.168.56.11<br/>K3s server, 2 vCPU, 2.5 GB"]
        N2["zp-w-1   192.168.56.12<br/>K3s agent, 2 vCPU, 2.0 GB"]
        N3["zp-w-2   192.168.56.13<br/>K3s agent, 2 vCPU, 2.0 GB"]
      end
    end

    TOOLS -->|kubectl over 6443| N1
    TOOLS -->|ssh| N1
    TOOLS -->|ssh| N2
    TOOLS -->|ssh| N3

    subgraph K8S["Kubernetes cluster zp-dev"]
      ING["ingress-nginx<br/>stands in for the ALB"]
      APP["ShiftPilot: web, api, worker"]
      PG[("PostgreSQL StatefulSet<br/>stands in for RDS")]
      RDS2[("Redis<br/>stands in for ElastiCache")]
      MINIO[("MinIO<br/>stands in for S3")]
      NATSQ["NATS JetStream<br/>stands in for SQS"]
      CM["cert-manager<br/>stands in for ACM"]
      VAULT["Vault<br/>stands in for Secrets Manager"]
      OBS2["Prometheus, Grafana,<br/>Loki, Alertmanager"]
    end

    N1 -.-> K8S
    N2 -.-> K8S
    N3 -.-> K8S
    ING --> APP --> PG
    APP --> RDS2
    APP --> MINIO
    APP --> NATSQ
```

### Network plan

Deliberately chosen to avoid collisions with the existing home LAN at 192.168.254.0/24.

| Network | CIDR | Purpose | AWS analogue |
| --- | --- | --- | --- |
| Home LAN | 192.168.254.0/24 | The physical house network. Off limits to the lab | The corporate office network |
| Lab node network | 192.168.56.0/24 | Host-only network, the three VMs and the Windows host | The VPC, badly approximated |
| Pod network | 10.42.0.0/16 | K3s default pod CIDR | The private application subnets |
| Service network | 10.43.0.0/16 | K3s default service CIDR | Nothing; this is a Kubernetes-only construct |
| Node IPs | 192.168.56.11 to .13 | Static, assigned at provisioning | Private IPs of EC2 instances |
| Ingress entry point | 192.168.56.11:443 | Where traffic enters the cluster | The ALB's DNS name |
| Lab DNS zone | `*.zp.lab` | Resolved by a hosts entry or dnsmasq | A Route 53 private hosted zone |

**Honest gap:** in AWS, the separation between public, private and data subnets is enforced by route tables that physically have no path to an internet gateway. In the homelab there is one flat host-only segment, so that separation is enforced by nftables rules on each node and by Kubernetes NetworkPolicies. It is a genuinely weaker control, because a misconfigured rule fails open where a missing route fails closed. This gap is documented, not papered over.

---

## Part 3. Homelab resource budget

The most important table in this repository. It is the reason we will not deploy things merely because they look good on a CV.

### Host allocation

| Consumer | RAM | Notes |
| --- | --- | --- |
| Windows 11 + Explorer + Defender | 3.5 GB | Measured at idle; **verify on the real machine** |
| Browser, VS Code, Teams, Slack | 2.5 GB | Realistic working set |
| Safety headroom, to avoid paging | 1.5 GB | Once Windows starts swapping, the whole lab feels broken and you will misdiagnose it as a Kubernetes problem |
| **Available for the lab** | **8.5 GB** | |
| Baseline VM allocation | 6.5 GB | 2.5 + 2.0 + 2.0 |
| **Remaining slack** | **2.0 GB** | Absorbs hypervisor overhead and temporary spikes |

CPU: the i7-1260P has 4 performance cores plus 8 efficiency cores, 16 threads total. Allocating 6 vCPU across three VMs leaves the host 10 threads. Comfortable. CPU is not our constraint; RAM is.

Disk: roughly 442 GB free.

| Consumer | Size |
| --- | --- |
| Three VM disks, thin provisioned, 40 GB cap each | ~60 GB actual |
| Container images and registry cache | 25 GB |
| Prometheus TSDB, 15 day retention | 2 GB |
| Loki, 7 day retention | 3 GB |
| PostgreSQL data plus local backups | 10 GB |
| MinIO object data | 15 GB |
| ISOs and base images | 15 GB |
| **Total** | **~130 GB**, leaving over 300 GB free |

Disk is not a constraint either. Keep at least 15 percent of C: free so Windows stays healthy.

### Inside the cluster: what fits

Of the 6.5 GB in VMs, Kubernetes itself takes a cut before any of our workloads run.

| Consumer | RAM |
| --- | --- |
| K3s server components, CoreDNS, metrics-server | 900 MB |
| kubelet + containerd, per node, x3 | 750 MB |
| **Left for our workloads** | **~4.85 GB** |

Now the shopping list:

| Component | RAM | Profile |
| --- | --- | --- |
| ingress-nginx | 150 MB | core |
| cert-manager | 100 MB | core |
| ShiftPilot api, 2 replicas | 500 MB | core |
| ShiftPilot web, 2 replicas | 200 MB | core |
| ShiftPilot worker | 200 MB | core |
| PostgreSQL | 512 MB | core |
| Redis | 128 MB | core |
| NATS JetStream | 128 MB | core |
| MinIO, single node | 512 MB | core |
| **core subtotal** | **~2.43 GB** | always on |
| Prometheus, 15 d, tuned scrape | 800 MB | observability |
| Grafana | 200 MB | observability |
| Loki, single binary, filesystem | 350 MB | observability |
| Alertmanager | 60 MB | observability |
| **observability subtotal** | **~1.41 GB** | |
| Argo CD, full stack | 700 MB | gitops |
| Vault, standalone | 200 MB | security |
| Trivy Operator | 250 MB | security |
| Kyverno | 300 MB | security |
| **security subtotal** | **~750 MB** | |

### The finding, stated plainly

core + observability + gitops + security = **2.43 + 1.41 + 0.70 + 0.75 = 5.29 GB**, against a workload budget of **4.85 GB**.

**Everything cannot run at once.** That is not a failure of planning, it is the result of planning. So we adopt profiles:

| Profile combination | Total | Verdict |
| --- | --- | --- |
| core only | 2.43 GB | comfortable, this is the daily driver |
| core + observability | 3.84 GB | fits with 1.0 GB headroom, the normal working state |
| core + observability + gitops | 4.54 GB | fits, tight. Fine for GitOps modules |
| core + gitops + security | 3.88 GB | fits. Fine for DevSecOps modules |
| core + observability + gitops + security | 5.29 GB | **does not fit.** Requires either raising a VM's RAM into the 2 GB slack, or shutting something down |

This is exactly the capacity-planning conversation a real platform engineer has about a real cluster, only with smaller numbers. In AWS the same conversation happens with the same reasoning and the answer is "add a node for 60 USD a month". Here the answer is "decide what matters today". The second answer teaches more.

Rules that follow from this:

1. Every component gets explicit `requests` and `limits`. Not optional. Without requests the scheduler cannot protect us, and we will spend evenings debugging OOMKills that were really capacity errors.
2. Profiles are enabled and disabled by a documented command, not by hand-deleting namespaces.
3. Before anything new is deployed, this table gets updated first. If it does not fit, something must be justified out.
4. The kubeadm learning cluster (see the Kubernetes strategy) never runs at the same time as `zp-dev`.

---

## Part 4. AWS versus Homelab, and the HA honesty table

| Concern | AWS production | Homelab | Is the homelab version real? |
| --- | --- | --- | --- |
| Compute | EC2 across 3 AZs | 3 VMs on one laptop | **Simulated.** Same Kubernetes behaviour, no physical redundancy |
| Control plane | EKS, managed, 3 AZ, AWS's problem | K3s server on one VM | **Simulated.** Losing zp-cp-1 loses the cluster |
| Load balancing | ALB, multi-AZ, its own scaling | ingress-nginx on a node | **Partially real.** L7 routing is genuine. Cross-AZ distribution is not |
| Database HA | RDS Multi-AZ, synchronous standby, automatic failover | Postgres StatefulSet, one replica | **Simulated.** We can practise failover with an operator, but both copies are on one disk |
| Object storage | S3, 11 nines durability | MinIO, one node | **Simulated.** API compatible, durability is one disk |
| Secrets | Secrets Manager + IRSA | Vault + Kubernetes auth | **Real mechanism, simulated scale.** The auth flow genuinely teaches IRSA thinking |
| Autoscaling pods | HPA on EKS | HPA on K3s | **Real.** Identical controller, identical behaviour |
| Autoscaling nodes | Cluster Autoscaler adds EC2 | Nothing. The laptop is the laptop | **Not possible.** Concept taught, never demonstrated |
| Failure domains | 3 AZs, separate buildings and power | 3 VMs, one motherboard | **Not possible** |
| Network isolation | Route tables with no internet path | nftables and NetworkPolicy | **Weaker.** Fails open on misconfiguration instead of failing closed |
| Backups off-site | S3 cross-region, object lock | External drive or a free-tier S3 bucket | **Partially real,** and we will actually do it |
| DNS failover | Route 53 health checks | Nothing | **Not possible** |

### The sentence that goes in the portfolio README

> This platform runs three Kubernetes nodes on a single laptop. It demonstrates scheduling, replication, pod rescheduling on node failure, load balancing, rolling updates and recovery, all of which behave identically to a production cluster. It does **not** provide high availability, because every node shares one motherboard, one disk, one power supply and one network interface. Real high availability requires physically independent failure domains, which on AWS means workloads spread across three Availability Zones, an RDS Multi-AZ deployment with a synchronous standby in a different building, one NAT Gateway per zone, and a load balancer that stops routing to a zone that has stopped answering. The AWS design in `docs/01-architecture/` shows exactly that, and the difference between the two is the point of this repository, not an omission from it.

Anyone who has actually run production will read that paragraph and trust the rest of the repository more, not less.
