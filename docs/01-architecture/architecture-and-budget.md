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

**Revised 2026-09-07 against measured values.**

The original version of this section was written before the lab existed. It assumed
three virtual machines and a workload budget of 4.85 GB. The lab as built has two
virtual machines and a measured workload capacity of 2.19 GB. The estimate was wrong
by 55 percent, and every profile built on top of it was wrong with it.

The correction is recorded at the end of this part rather than deleted, because how
the number went wrong is more useful than the number.

Every figure below is labelled **measured** or **estimated**. Measured figures carry
the date they were taken. An estimate that has never been checked against a running
system is a hypothesis, and this section previously treated hypotheses as facts.

### Host allocation

**Host memory available is a range, not a number.** It depends entirely on what is
open, and it varies by more than 4 GB. A single figure here was the original mistake.

| Condition | Available | Source |
| --- | --- | --- |
| Total physical | 16 GB | **Measured**, A0-01 |
| Full working set, browser and editor open | ~2.9 GB | **Measured** 2026-08-28 |
| Before `lab-mode.ps1`, typical | 4.59 GB | **Measured** 2026-09-10 |
| After `lab-mode.ps1`, VMs not yet started | 5.9 GB | **Measured** 2026-09-10 |
| Applications already closed, VMs not started | 7.25 GB | **Measured** 2026-09-09 |
| **`lab-mode.ps1` releases** | **1.31 GB** | **Measured** 2026-09-10 |
| With the lab running, before the nodes were grown | 3.46 GB | **Measured** 2026-09-15 |
| With the lab running, minutes after the nodes were grown | 1.38 GB | **Measured** 2026-09-15. **Not steady state.** Taken immediately after a resize and a cluster restart |
| With the lab still booting | 1.12 GB | **Measured** 2026-09-30. **Not steady state.** Taken while both machines were starting |
| **With the lab running, settled** | **1.53 GB** | **Measured** 2026-09-30. Mean 1569 MB over 24 samples across 2 minutes, range 1520 to 1605, ten minutes after boot with the desktop application open. **This is the figure to plan against** |
| VM allocation as built | 3.5 GB | zp-cp-1 2048 MB, zp-w-1 1536 MB |
| VM allocation from 2026-09-11 | 4.0 GB | Both nodes 2048 MB |
| **VM allocation now** | **5.0 GB** | Both nodes 2560 MB, grown after the 2026-09-15 incident |

#### The host safety rule, measured 2026-09-30

**The rule was reported as breached for two weeks. It was not. The breach was a
measurement artifact, and this is the correction.**

The rule says leave at least 1.5 GB available on the host with the lab running. Two
readings appeared to violate it, 1.38 GB on 2026-09-15 and 1.12 GB on 2026-09-30, and
**both were taken while the system was still converging**: the first within minutes of a
VM resize and cluster restart, the second while both machines were booting and filling
their page caches. Neither described the state the machine actually runs in.

Measured properly on 2026-09-30, ten minutes after boot, lab running, desktop application
open:

| Counter | Result over 24 samples across 2 minutes | Reading |
| --- | --- | --- |
| `\Memory\Available MBytes` | Mean **1569 MB**, range 1520 to 1605 | **1.53 GB, at or above the rule** |
| `\Memory\Page Reads/sec` | Median **0.6**, mean 2.4, 20 of 24 below 2.5 | **Indistinguishable from idle** |
| `\Paging File(_Total)\% Usage` | **12.7167952688117 unchanged for 19 consecutive samples**, and briefly falling | **Windows evicted nothing during the window** |

Paging file: 9728 MB allocated, 1242 MB in use, which is the 12.77 percent above.
`PeakUsage` of **3286 MB** is the one figure showing the machine has genuinely struggled,
almost certainly during the 2026-09-15 incident.

**The rule is therefore re-derived rather than moved, and it keeps its value: 1.5 GB, now
with a date on it.** The settled figure sits just above the line, hard page reads are
effectively zero, and the paging file is static. There is no evidence for relaxing the
threshold and no need to breach it.

**Two rules for measuring this, both learned the expensive way:**

1. **Watch the right counter.** Available memory alone cannot tell a comfortable machine
   from a thrashing one. `\Memory\Page Reads/sec` counts disk read operations issued to
   service hard page faults, which is what actually makes the machine wait.
   `\Memory\Pages Input/sec` is **not** a substitute: it also counts ordinary file-backed
   reads, so a healthy machine produces a nonzero figure and the number cannot be
   interpreted.
2. **Let the system settle, and discard the first sample of any rate counter.**
   `Get-Counter` computes its first rate against an internal baseline, so that value is
   routinely inflated. Ten minutes of quiet before measuring, then ignore sample one.

**What the artifact cost.** An argument, an emergency resize of both nodes, a postmortem
action item, and a project-level decision about buying hardware, all driven by a number
taken at the worst possible moment. The 16 GB decision stands on its own merits, but the
urgency behind it was manufactured. **This is the third correction in this document for
treating an unsettled reading as a fact**, after the 2026-09-11 cold-cache baseline and
the `lab-mode.ps1` run that freed nothing because it had nothing to close.

#### Guest memory is invisible to per-process accounting

On 2026-09-30 the largest memory consumers on the host were `claude` at 1575 MB across 10
processes, Windows services at 1558 MB across 93, and Chrome at 1335 MB across 17.
**VirtualBox did not appear in the top ten**, despite the two machines being allocated 5 GB
between them. Measured directly, all eight VirtualBox processes together hold **102 MB** of
working set:

```
VBoxHeadless  x6    6, 8, 25, 26, 6, 8 MB working set
VBoxSDS             13 MB
VBoxSVC             10 MB
```

**The memory is real. It is just not charged to those processes.** Two independent
measurements prove it is being consumed: on 2026-09-30 the host had 5.63 GB available
before the machines started and 1.53 GB settled with them running, a swing of about
4.1 GB; on 2026-09-15 `Stop-LabMode` returned the host to 7.56 GB.

**Why.** A working set is the pageable memory Windows has assigned to a *process*. Guest
RAM is not that. VirtualBox's kernel-mode driver allocates the guest's physical memory and
**locks** it, because a guest operating system managing its own memory cannot have pages
taken out from under it. Locked driver allocations are accounted against the kernel rather
than against `VBoxHeadless.exe`, so the process visible in Task Manager is only the
supervisor. The six `VBoxHeadless` entries are the two machines, at 25 and 26 MB, plus
VirtualBox 7's hardened launcher stubs.

**Rule: never audit host memory by summing process working sets.** The method cannot see
the largest consumer on the machine. Measure by **difference** instead: available memory
settled with the lab stopped, minus available memory settled with it running. The host
allocation table above already uses that method and is correct. A process-by-process sort
remains the right tool for deciding which *application* to close, which is all
`lab-mode.ps1` uses it for, and it is the wrong tool for accounting.

Note also that the desktop application used to run these sessions accounts for roughly
1.5 GB across ten processes as measured, against the 3.6 GB recorded earlier. The lab and
a mentoring session are two different operating states, and the settled measurement above
is the one that includes both.

**Two findings fall straight out of that table.**

The lab allocates 3.5 GB, and a full desktop working set leaves ~2.9 GB. **The lab and
a full working set do not both fit.** That is what `lab-mode.ps1` exists for, and
running it is not optional housekeeping, it is a prerequisite. A host that starts
paging makes every guest look broken, and the failure gets misdiagnosed as a
Kubernetes problem.

`lab-mode.ps1` releases 1.31 GB, and only when its target applications are actually
running. A run on 2026-09-09 freed nothing at all because they were already closed.
**A measurement taken under conditions that do not exercise the thing being measured
is not a measurement**, and recording 0 GB from that run would have replaced one wrong
number with another.

With the lab running there was roughly 2.4 GB of host memory spare when this was
written, which meant growing the VMs was possible. That was deliberately deferred so
that one variable changed at a time. **It was spent on 2026-09-15**, under pressure,
after the control plane restarted mid-install. Growing them was the right fix and it
was taken as an emergency rather than as a plan, which is the less good way to spend
headroom.

CPU has not been a constraint at any point. The i7-1260P has 4 performance cores plus
8 efficiency cores, 16 threads total. RAM is the binding constraint and CPU is not
tracked here.

Disk: roughly 442 GB free, and not a constraint.

| Consumer | Size | Source |
| --- | --- | --- |
| Two VM disks, thin provisioned, 40 GB cap each | ~40 GB actual | Estimated |
| Container images and registry cache | 25 GB | Estimated |
| Prometheus TSDB, 2 day retention | ~2.2 GB | **Measured rate** 2026-09-15: 31 MB in the first 40 minutes, extrapolating to roughly **1.1 GB per day**. The volume is provisioned at 4Gi and **cannot be expanded**, which is why it was sized against the measured rate rather than the estimate |
| Loki, reduced retention | 1 GB | Estimated, not installed |
| PostgreSQL data plus local backups | 10 GB | Estimated |
| ISOs and base images | 15 GB | Estimated |
| **Total** | **~92 GB**, leaving over 350 GB free | |

Keep at least 15 percent of C: free so Windows stays healthy.

### Inside the cluster: measured capacity

Taken 2026-09-13, with MetalLB, Traefik, cert-manager and Argo CD installed alongside
the two `web` nginx pods.

| Node | Allocated | Kernel sees | Used | **Available** |
| --- | --- | --- | --- | --- |
| zp-cp-1 | 2048 MB | 1967 MB | 1288 MB | **679 MB** |
| zp-w-1 | 2048 MB | 1967 MB | 788 MB | **1179 MB** |
| **Headroom remaining** | | | | **1858 MB, 1.81 GB** |

History, same measurement each time:

| Date | zp-cp-1 | zp-w-1 | Total | What changed |
| --- | --- | --- | --- | --- |
| 2026-09-07 | 1168 MB | 1074 MB | 2242 MB | K3s plus two nginx pods |
| 2026-09-10 | 1026 MB | 986 MB | 2012 MB | MetalLB and Traefik added |
| 2026-09-11, after boot | 1101 MB | 1503 MB | 2604 MB | zp-w-1 grown by 512 MB. Cold caches, optimistic |
| 2026-09-11, settled | 820 MB | 1475 MB | 2295 MB | cert-manager added, caches warm |
| 2026-09-13 | 679 MB | 1179 MB | 1858 MB | Argo CD added |
| 2026-09-13, later | 670 MB | 1234 MB | 1904 MB | Sealed Secrets added. Capacity apparently **rose** by 46 MB while gaining a pod |
| 2026-09-15, before | 652 MB | 1211 MB | 1863 MB | Baseline before the monitoring install |
| 2026-09-15, mid-incident | 491 MB | 363 MB | 854 MB | Monitoring installed, nodes still at 2048 MB. zp-w-1 down to 363 MB |
| 2026-09-15, after growing both nodes to 2560 MB | 819 MB | 946 MB | 1765 MB | Monitoring running. Each node gained 512 MB and the cluster gained 911 MB of headroom |

**Read the mid-incident row before reading anything else in this table.** zp-w-1 at
363 MB available is the number that matters. The monitoring stack landed almost entirely
on that node by design, and it took it from comfortable to nearly out. The control plane
restart that happened during this install is written up in
`docs/postmortems/2026-09-15-control-plane-restart.md`.

**That last row is the noise floor made visible.** Sealed Secrets measures 10 MB and the
node-level figure moved 46 MB in the wrong direction, because page cache shifted between
the two readings by more than the component costs. This method cannot resolve anything
much under 50 MB, which is a reason to treat the per-pod overhead figure as a planning
convention rather than something to refine with small installations.

**A distinction this document previously blurred.** The figure above is *headroom
remaining given what is installed today*, not total cluster capacity. The profile
tables further down plan for a future state that includes PostgreSQL and the ShiftPilot
application, neither of which exists yet. Comparing a full profile total against
current headroom double-counts the platform components already running and produces a
verdict that is too pessimistic.

What is actually running today: K3s, MetalLB, Traefik, cert-manager, Argo CD, and two
nginx pods. Everything else in the profile tables is planned.

**zp-cp-1 is the tighter node at 679 MB** and has been since the worker was grown. It
carries etcd, the API server, CoreDNS and metrics-server before any workload lands on
it. Anything large scheduled next should be expected to land on zp-w-1, and if it does
not, that is worth investigating rather than accepting.

**That expectation was then acted on rather than left to chance.** Prometheus, Grafana
and Alertmanager were pinned to zp-w-1 with a node selector when monitoring was
installed on 2026-09-15, rather than trusting the scheduler to make the same judgement.
See ADR-0015.

**The 230 MB difference is larger than the pods that caused it.** `kubectl top pod`
reports 54 MB for MetalLB's three pods and 18 MB for Traefik, 72 MB in total. The
nodes lost 230 MB, roughly three times that.

The gap is per-pod overhead the pod metric does not include: container runtime
bookkeeping, network namespaces, and page cache holding the container images. **Budget
from node-level measurements, never from the sum of pod usage**, or capacity runs out
well before the spreadsheet says it should.

Two more notes on reading that table.

**Allocated is not what the kernel sees.** Firmware and the kernel itself reserve
memory before userspace exists, which is why 2048 MB of allocation presents as
1967 MB. Roughly 4 percent evaporates and it is not recoverable.

**Available, not free.** `free -m` reports both. Free is memory sitting completely
idle. Available includes memory currently holding disk cache, which the kernel
returns instantly on demand. On a healthy Linux system free is always small, because
unused RAM is wasted RAM. Budgeting against free rather than available understates
capacity by roughly a gigabyte on this cluster.

### The constraint that is not addition: bin packing

1.96 GB is not a pool. It is 1026 MB on one node and 986 MB on another, and no pod
can span the two. The scheduler places a pod on **a node**, not in a cluster.

So the largest single workload this cluster can accept is a little under **1.0 GB**,
and in practice less, because heavy workloads should not be placed on the control
plane node. The original core profile put PostgreSQL at 512 MB and MinIO at 512 MB,
which together consume an entire node and leave nothing for the application that
needs them.

This is why capacity planning is not arithmetic, and it is a common production
surprise: a cluster with 10 GB free spread across ten nodes cannot schedule one 2 GB
pod. Cluster autoscaling exists in large part to solve this.

### The per-pod overhead factor

A pod costs the node more than `kubectl top pod` reports for it. The extra is container
runtime bookkeeping, network namespaces, and page cache holding the container image.

Three measurements, each taken as the difference in node-level available memory across
one installation:

| Install | Date | Pods | Reported by `kubectl top` | Node capacity lost | Implied overhead per pod |
| --- | --- | --- | --- | --- | --- |
| MetalLB and Traefik | 2026-09-10 | 4 | 72 MB | 230 MB | ~40 MB |
| cert-manager | 2026-09-11 | 3 | 47 MB | 309 MB | ~87 MB |
| Argo CD | 2026-09-13 | 4 | 192 MB | 437 MB | ~61 MB |

**This was modelled as a constant and it is not one.** The original 40 MB figure was
taken from a single observation, and two further observations landed at 87 and 61. A
spread of 40 to 87 is too wide to be noise around a fixed value.

**Working hypothesis: the overhead scales with container image size**, because page
cache holding the image is part of it, and Argo CD and cert-manager ship substantially
larger images than nginx-alpine. This has not been tested by measuring image sizes
against the figures, and should be.

**Planning figure: 75 MB per pod**, near the top of the observed range rather than the
middle. Underestimating this produces a plan that fits on paper and not on the cluster,
which has already happened once in this document. Overestimating it costs some unused
headroom, which is the cheaper error.

A note on the 2026-09-11 reading, which is the least trustworthy of the three: the
baseline it was measured against was taken minutes after a reboot with cold page
caches and was recorded as optimistic at the time. It is kept in the table because
discarding inconvenient measurements is how models stay wrong.

### Revised profiles, fitted to 1.96 GB

Figures marked measured come from `kubectl top pod` on this cluster. The rest are
estimated targets, to be enforced as Kubernetes `requests` and corrected with a
measurement the first time the component runs.

**core**, the daily driver:

| Component | Pods | RAM | Note |
| --- | --- | --- | --- |
| Traefik | 1 | 64 MB reserved | **Measured 18 MB idle** 2026-09-10. Budgeted at its request, since idle is not load. Replaces ingress-nginx, which was estimated at 150 MB and is retired. See ADR-0010 |
| MetalLB, controller plus speaker DaemonSet | 3 | 54 MB | **Measured** 2026-09-10: 16 MB controller, 19 MB per speaker. Estimated at 60 MB, so the estimate was good |
| ShiftPilot web, 2 replicas | 2 | 200 MB | Two replicas retained: rolling updates, PodDisruptionBudgets and pod rescheduling cannot be demonstrated on one |
| ShiftPilot api, 2 replicas | 2 | 300 MB | Reduced from 500 MB |
| PostgreSQL, single instance | 1 | 384 MB | Reduced from 512 MB |
| Component subtotal | 9 | 1002 MB | |
| Per-pod overhead, 9 x 40 MB | | 360 MB | |
| **core subtotal** | | **~1.36 GB** | |

**secrets**, installed 2026-09-13:

| Component | Pods | RAM | Note |
| --- | --- | --- | --- |
| Sealed Secrets controller | 1 | 10 MB | **Measured** 2026-09-13, and below the noise floor of the node-level method. See ADR-0014 |
| Per-pod overhead, 1 x 75 MB | | 75 MB | |
| **secrets subtotal** | 1 | **85 MB** | |

**tls**, installed 2026-09-11:

| Component | Pods | RAM | Note |
| --- | --- | --- | --- |
| cert-manager, controller plus cainjector plus webhook | 3 | 47 MB | **Measured** 2026-09-11: 21, 16 and 10 MB. Estimated at 100 MB, so the estimate was generous. Ships with no resource requests, like MetalLB. See ADR-0011 |
| Per-pod overhead, 3 x 40 MB | | 120 MB | |
| **tls subtotal** | 3 | **167 MB** | |

**observability**, metrics installed 2026-09-15:

| Component | Pods | RAM | Note |
| --- | --- | --- | --- |
| Prometheus, 2 day retention, 60 second sampling, four K3s monitors disabled | 1 | 356 MB | **Measured** 2026-09-15. Estimated at 350 MB, so the estimate was almost exact |
| Grafana | 1 | 381 MB | **Measured** 2026-09-15. Estimated at 128 MB. **Three times over, the worst estimate in the project so far.** It runs three containers rather than one: Grafana plus two sidecars that load dashboards and datasources. The estimate counted only the first |
| kube-state-metrics | 1 | 59 MB | **Measured** 2026-09-15. Never separately budgeted |
| Alertmanager | 1 | 37 MB | **Measured** 2026-09-15. Estimated at 60 MB |
| Prometheus Operator | 1 | 20 MB | **Measured** 2026-09-15. Never separately budgeted |
| node-exporter, DaemonSet, one per node | 2 | 32 MB | **Measured** 2026-09-15: 17 MB and 15 MB. Never separately budgeted |
| blackbox-exporter | 1 | 9 MB | **Measured** 2026-09-30. Estimated at 20 MB. It holds no data and does nothing between requests. See ADR-0016 |
| Component subtotal | 8 | **962 MB** | Estimated at 740 MB including Loki |
| Per-pod overhead, 8 x 75 MB | | 600 MB | |
| **observability subtotal** | 8 | **~1.53 GB** | |

**Re-measured 2026-09-30, and one figure moved for a reason worth recording.**

| Component | 2026-09-15 | 2026-09-30 | Note |
| --- | --- | --- | --- |
| Prometheus | 356 MB | **437 MB** | **Grew 81 MB in fifteen days as stored data accumulated.** A metrics database is not a fixed cost: it gets more expensive the longer it runs, until retention starts discarding data as fast as it arrives |
| Grafana | 381 MB | 391 MB | |
| kube-state-metrics | 59 MB | 28 MB | Halved. Unexplained, and not chased |
| Operator | 20 MB | 30 MB | |
| Alertmanager | 37 MB | 38 MB | |
| node-exporter, per node | 17 and 15 MB | 14 and 15 MB | |

**The rule from the Prometheus row: a component measured once has been measured once.**
Every other figure in this document is a single reading taken shortly after installation,
which is exactly when a data-storing component is at its cheapest.

#### Grafana, re-measured under actual use, 2026-10-26

**Every reading before this one was taken while nobody was using Grafana**, and that
turned out to matter more than any of them.

| Reading | Grafana pod | Taken while |
| --- | --- | --- |
| Estimated | 128 MB | Nothing running |
| 2026-09-15 | 381 MB | Installed, idle, nobody logged in |
| 2026-09-30 | 391 MB | Idle |
| 2026-10-26, pod total | 421 MB | Someone logged in and browsing |
| 2026-10-26, grafana container alone, after use | **496 MB** | **97% of the 512Mi ceiling set earlier the same day** |
| 2026-10-26, grafana container alone, freshly started | 303 MB | Nobody logged in yet |

The limit in `helm/kube-prometheus-stack/values.yaml` was **256Mi**, written into the same
file on the same day the 381 MB measurement was recorded in ADR-0015. **The measurement
was taken and never carried into the configuration beside it.**

On 2026-10-26 that cost 70 minutes of Grafana being killed every nine minutes. It survived
six weeks only because the interface was never opened. See
`docs/postmortems/2026-10-26-grafana-oomkilled.md`.

**Corrected figures:**

| Container | Request was | First fix | **Request now** | Limit was | First fix | **Limit now** |
| --- | --- | --- | --- | --- | --- | --- |
| grafana | 96Mi | 256Mi | **448Mi** | 256Mi | 512Mi | **1Gi** |
| grafana-sc-dashboard | none | 48Mi | **80Mi** | none | 128Mi | **192Mi** |
| grafana-sc-datasources | none | 48Mi | **80Mi** | none | 128Mi | **192Mi** |
| **Pod total declared** | **96Mi** | 352Mi | **608Mi** | | | |

**There are two fixes in that table, on the same day, for the same reason.** The first
was sized from a pod total of 421Mi measured at rest, and put the container at 97% of its
new ceiling within the hour of real use. The second was sized from 496Mi observed under
use, with the ceiling set to roughly double it.

**A generous limit costs no memory**, because a limit is a ceiling rather than a
reservation. It costs only the early warning of a runaway, which is the cheaper of the two
mistakes available here.

**That pod was hiding 256 MB from the scheduler**, which is the same figure ADR-0012 found
across seven containers in September, concentrated in one pod, in a file written after
that ADR.

**Two rules follow, and they are about method rather than numbers:**

1. **Measure under use, not at rest.** A component measured while idle has been measured
   doing nothing. For anything with an interface, the number that matters is the one taken
   while somebody is using it.
2. **A measurement and a limit in the same repository get reconciled the moment the
   measurement is taken.** Recording the correct figure in a decision record while leaving
   the wrong figure in the configuration is worse than not measuring at all, because it
   looks like diligence.

**Outstanding:** every other limit in this repository is still a number nobody has checked
against measured usage. Grafana may not be the only one. That is action 6 of the 2026-10-26
postmortem.
| Loki, single binary, filesystem, 2 day | 1 | 200 MB | **Not installed.** Logs are a separate decision and are not in the figure above |

**Reasonable in aggregate, badly wrong in distribution.** The total came in 145 MB over
an estimate that did not include three of the seven pods, which looks like luck and
mostly is. Grafana being three times its estimate was cancelled out by Alertmanager
being under and by two components that were never counted at all.

The rule: **budget by pod, not by product name.** Three of the seven
things running here were invisible to the estimate because the estimate was a list of
products and the cluster schedules pods. A quick `kubectl get pods -n <namespace>` after
any install, compared against what was budgeted, catches this in seconds.

### The cost of installing is not the cost of running

Every figure in this document measures what a component uses **while running**. Nothing
measured what it costs **while arriving**, and on 2026-09-15 that omission caused the
project's first outage.

The monitoring install created ten custom resource definitions and several dozen objects
in a few seconds. That burst of writes made etcd slow enough that the control plane
missed a lease renewal and restarted itself. The steady-state arithmetic was correct and
the install still failed.

**Rule that follows: check headroom immediately before a large install, not only when
planning one**, and expect the transient cost to exceed the steady-state cost. On a
single control plane node there is nothing to absorb it.

**gitops**, installed 2026-09-13:

| Component | Pods | RAM | Note |
| --- | --- | --- | --- |
| Argo CD with dex, notifications and ApplicationSet disabled | 4 | 192 MB | **Measured** 2026-09-13: controller 134 MB, server 30 MB, repo-server 23 MB, redis 5 MB. Estimated at 350 MB, so the estimate was nearly double. The controller is the whole story; redis is negligible. See ADR-0013 |
| Per-pod overhead, 4 x 75 MB | | 300 MB | |
| **gitops subtotal** | 4 | **492 MB** | |

**Deferred until the memory constraint changes.** These are not cancelled. They are
out of budget, and each is named so the omission is visible rather than forgotten.

| Component | RAM | Why it can wait |
| --- | --- | --- |
| Redis | 128 MB | Nothing in the next four phases depends on a cache |
| NATS JetStream | 128 MB | No workload currently produces or consumes messages |
| ShiftPilot worker | 200 MB | Exists to consume the queue above |
| MinIO | 512 MB | Object storage is only needed once Loki or backups move off the filesystem |
| Vault | 200 MB | Kubernetes Secrets plus SOPS covers the secrets modules at this scale |
| Trivy Operator | 250 MB | Image scanning can run in CI instead of in-cluster |
| Kyverno | 300 MB | Admission policy can be demonstrated on a temporarily trimmed cluster |

### What fits, stated plainly

Two different questions get asked of this section and they have different answers.

### What can be added right now

Measured headroom on 2026-09-15, with the platform, monitoring and two nginx pods
running on nodes now allocated 2560 MB each: **1765 MB**, of which 946 MB is on zp-w-1
and 819 MB on zp-cp-1.

| Candidate | Components | Pods | Overhead at 75 MB | Total | Verdict |
| --- | --- | --- | --- | --- | --- |
| security, full | 750 MB | 3 | 225 MB | 975 MB | **Fits in aggregate, does not fit on a node.** 975 MB against 946 MB on zp-w-1, and the control plane node should not take it |
| Loki, single binary | 200 MB | 1 | 75 MB | 275 MB | **Fits**, leaving ~1490 MB |
| Black-box probing, blackbox-exporter | 30 MB | 1 | 75 MB | 105 MB | **Fits.** This is the next piece of work and it is cheap |
| ShiftPilot api plus PostgreSQL | 684 MB | 3 | 225 MB | 909 MB | **Fits by 37 MB on zp-w-1.** Too close to attempt without freeing something first |

**The verdict changed shape rather than getting worse.** Before monitoring there was
1858 MB and the security profile fitted. There is now 1765 MB and it does not, because
the remaining headroom is split more evenly across two nodes and no single node has room
for it. Total capacity went up; what can actually be scheduled went down.

Placement has to be checked as well as the total, and this is the first time in this
document that the placement check has changed an answer rather than merely confirmed
one.

### What the full planned platform needs

This is the future state, including PostgreSQL and the ShiftPilot application, neither
of which is built. It is planned against the cluster's total workload capacity rather
than today's remaining headroom.

| Profile combination | Components | Pods | Overhead at 75 MB | Total |
| --- | --- | --- | --- | --- |
| core | 1002 MB | 9 | 675 MB | 1.64 GB |
| core + tls | 1049 MB | 12 | 900 MB | 1.90 GB |
| core + tls + gitops | 1241 MB | 16 | 1200 MB | 2.38 GB |
| core + tls + gitops + secrets | 1251 MB | 17 | 1275 MB | 2.47 GB |
| core + tls + gitops + secrets + observability | 2136 MB | 24 | 1800 MB | **3.85 GB** |

Against roughly 3.5 GB of total capacity after growing both nodes, the full platform
plus GitOps and secrets fits with about 1 GB to spare, and adding observability to it
still does not fit. Growing the nodes bought 911 MB; measuring observability honestly
spent 450 MB of that on the same row. **The gap closed by roughly half and it did not
close.**

**Raising the overhead figure from 40 MB to 75 MB moved several of these from "fits" to
"does not fit".** That is the second time a correction to this document has made the
outlook worse, and both times the correction was right. A capacity model that only ever
improves when you measure it is not being measured.

**Ways out, in order of preference:**

1. ~~**Grow the VMs again.**~~ **Spent 2026-09-15.** Both nodes went from 2048 MB to
   2560 MB after the control plane restart. The settled measurement on 2026-09-30 puts the
   host at 1.53 GB against a 1.5 GB rule, so the rule is **not** breached, but there is
   nothing left to give either. The option is closed because it is exhausted, not because
   it was overdrawn.
2. **Run profiles one at a time**, which is what the profile mechanism is for and which
   is the honest way to live inside the constraint. This is now the only option that
   costs nothing, and the security profile is the first thing it applies to.
3. ~~**Buy RAM.**~~ **Ruled out 2026-09-15, deliberately and for the life of this
   project.**

   This was briefly recommended on the strength of the control plane restart, reasoning
   that the constraint had stopped being productive and started causing outages. **That
   reasoning was wrong, and the outage is the evidence against it rather than for it.**
   The incident produced a root cause found from evidence, two hypotheses eliminated by
   looking, and a postmortem with seven actions. **A platform with slack absorbs that
   same event silently and leaves the capacity model wrong.**

   The decision stands: this platform is built inside 16 GB. Every component in this
   document carries a measured cost because there was never room to guess, and that
   discipline is the output rather than a side effect of the limit. Recorded as a
   decision rather than left as a preference, so the next uncomfortable afternoon does
   not quietly reopen it.

   **What would legitimately reopen it:** the constraint blocking a capability the
   platform genuinely needs. Not being able to run two profiles at once is
   inconvenience. Not being able to run a StatefulSet database at all would be the other
   thing.

**The host safety rule**, stated so it is not re-derived every time: leave at least
1.5 GB available on the host with the virtual machines running. Below that Windows
starts paging, every guest feels broken, and the fault gets misdiagnosed one layer too
high. Do not size right up against the rule either, because the inputs it is derived
from vary by gigabytes.

The security profile at 750 MB cannot coexist with observability on this hardware.
DevSecOps modules run with observability stopped, or after a memory upgrade.

**Everything cannot run at once, and now the numbers say so honestly.** In AWS this
same conversation ends with "add a node for 60 USD a month". Here it ends with
"decide what matters today", which is the more instructive answer and the reason the
constraint is being kept rather than bought away immediately.

### What changed and why

The original figures assumed three nodes. Two were built. Nobody re-derived the
budget after the shape of the system changed, so the workload figure stayed at
4.85 GB for six days while the true figure was 2.19 GB.

The defect was found by running one text search and two `free -m` commands. The check
cost about a minute. It had not been done because nothing prompted it.

The rule that follows: **when the shape of a system changes, every estimate made
about its previous shape is invalid until re-derived.** Not "probably still roughly
right". Invalid.

Rules that follow from this section:

1. Every component gets explicit `requests` and `limits`. Without requests the
   scheduler cannot protect the cluster, and evenings get spent debugging OOMKills
   that were really capacity errors. See ADR-0009.
2. Every figure in this section is labelled measured or estimated, and measured
   figures carry a date. An unlabelled number is a defect.
3. An estimated figure is replaced with a measured one the first time the component
   actually runs, using `kubectl top pod`.
4. Profiles are enabled and disabled by a documented command, not by hand-deleting
   namespaces.
5. Before anything new is deployed, this table is updated first. If it does not fit,
   something is justified out and moved to the deferred table, not quietly dropped.
6. Placement is checked as well as total. A profile that fits in aggregate but not on
   any single node does not fit.
7. `lab-mode.ps1` runs before the lab starts. The host does not have room for both.
8. **Headroom is checked immediately before a large install, not only when planning
   one.** The transient cost of installing exceeds the steady-state cost of running, and
   on a single control plane node there is nothing to absorb the difference. Added
   2026-09-15 after the cost of learning this the other way.
9. **Budget by pod, not by product.** Count what `kubectl get pods` shows after the
   install, not what the product's name suggests. Grafana is three containers and the
   monitoring stack is seven pods, of which three were never budgeted at all.

---

## Part 4. AWS versus Homelab, and the HA honesty table

| Concern | AWS production | Homelab | Is the homelab version real? |
| --- | --- | --- | --- |
| Compute | EC2 across 3 AZs | 2 VMs on one laptop | **Simulated.** Same Kubernetes behaviour, no physical redundancy |
| Control plane | EKS, managed, 3 AZ, AWS's problem | K3s server on one VM | **Simulated.** Losing zp-cp-1 loses the cluster |
| Load balancing | ALB, multi-AZ, its own scaling | ingress-nginx on a node | **Partially real.** L7 routing is genuine. Cross-AZ distribution is not |
| Database HA | RDS Multi-AZ, synchronous standby, automatic failover | Postgres StatefulSet, one replica | **Simulated.** We can practise failover with an operator, but both copies are on one disk |
| Object storage | S3, 11 nines durability | MinIO, one node | **Simulated.** API compatible, durability is one disk |
| Secrets | Secrets Manager + IRSA | Vault + Kubernetes auth | **Real mechanism, simulated scale.** The auth flow is the same shape as a pod identity |
| Autoscaling pods | HPA on EKS | HPA on K3s | **Real.** Identical controller, identical behaviour |
| Autoscaling nodes | Cluster Autoscaler adds EC2 | Nothing. The laptop is the laptop | **Not possible.** Concept taught, never demonstrated |
| Failure domains | 3 AZs, separate buildings and power | 2 VMs, one motherboard | **Not possible** |
| Network isolation | Route tables with no internet path | nftables and NetworkPolicy | **Weaker.** Fails open on misconfiguration instead of failing closed |
| Backups off-site | S3 cross-region, object lock | External drive or a free-tier S3 bucket | **Partially real,** and we will actually do it |
| DNS failover | Route 53 health checks | Nothing | **Not possible** |

### The sentence that goes in the portfolio README

> This platform runs three Kubernetes nodes on a single laptop. It demonstrates scheduling, replication, pod rescheduling on node failure, load balancing, rolling updates and recovery, all of which behave identically to a production cluster. It does **not** provide high availability, because every node shares one motherboard, one disk, one power supply and one network interface. Real high availability requires physically independent failure domains, which on AWS means workloads spread across three Availability Zones, an RDS Multi-AZ deployment with a synchronous standby in a different building, one NAT Gateway per zone, and a load balancer that stops routing to a zone that has stopped answering. The AWS design in `docs/01-architecture/` shows exactly that, and the difference between the two is the point of this repository, not an omission from it.

Anyone who has actually run production will read that paragraph and trust the rest of the repository more, not less.
