# Platform capability tracker

Legend: `[ ]` not started, `[~]` in progress, `[x]` complete and demonstrated.
A box is ticked only when the capability has been **demonstrated in the running system**,
not when it has been configured.

Last updated: 2027-01-01, after Sprint 12.

## STARTUP
```
[x] Business requirements
[x] Technical requirements
[x] Non-functional requirements
[~] Architecture                     homelab measured and corrected, AWS network, EKS and database written as Terraform, rest still high level
[x] Technology decisions             selected, justified, ADR-0005 to ADR-0030 written
[x] Documentation strategy
[ ] Environment strategy             ADR-0003
[~] Naming conventions               in use since the first node, ADR-0004 unwritten
[ ] Tagging strategy                 ADR-0004
[x] Git strategy
[x] Repository strategy
[~] Architecture Decision Records    0001 in charter, 0005 to 0030 written, 0002 to 0004 outstanding
                                     0010 supersedes the ingress decision in 0006
```

## HOMELAB
```
[x] Machine ground truth verified    A0-01 Part A complete
[~] Linux                            install, netplan, LVM extend, swap removal, systemd, journalctl
[x] Virtualization                   VMs, clones, snapshots, raw VT-x diagnosis and fix
[x] Networking                       two adapters, static host-only, node name resolution, MetalLB layer 2
[ ] Docker                           containerd runs under K3s, never driven directly
[~] Storage                          LVM done, two PersistentVolumes in use, neither backed up
[~] DNS                              CoreDNS in cluster, /etc/hosts between nodes, no DNS server for clients
[x] TLS                              private CA, cert-manager, valid chain in the browser, HTTP redirected
[x] Firewall                         ufw on both nodes, cluster ports, forward policy verified
[x] SSH                              keys, agent, hardening, publickey-only proven
[x] Backups                          etcd snapshot at shutdown, checksum-verified off the VM, restored once 2026-12-30
```

## TERRAFORM
```
[x] Providers      [x] Resources     [x] Variables    [x] Outputs
[x] Modules        [x] State         [~] Secrets      [~] Environments
[x] Drift          [x] Import        [x] Refactoring
```
Terraform v1.17.0 owns all five Helm releases, adopted rather than rebuilt, with no pod
restarted. State lives in S3 with versioning and locking, not on the laptop. The AWS
reference architecture is four modules called by three environments, planned against a
real account and never applied: 65 resources each for development and staging, 76 for
production, 206 in total. Environments stay at in progress because nothing has ever been
promoted through them. ADR-0017 to ADR-0025.

The AWS side is now two layers. `terraform/aws/environments/` builds the network, cluster
and database. `terraform/aws/platform/` installs the load balancer controller and Karpenter
into a cluster that already exists, with its own state and its own apply, because a provider
cannot be configured from a cluster the same run is still creating. **The platform layer
is the first thing in this repository that cannot be checked with a plan**, since its data
sources read a cluster that has never been built. `terraform validate` is all it gets.

## KUBERNETES
```
[~] Fundamentals              [~] Architecture           [~] Control plane
[x] Worker nodes              [x] Pods                   [x] Deployments
[x] ReplicaSets               [x] StatefulSets           [x] DaemonSets
[ ] Jobs                      [x] Services               [~] DNS
[~] CNI                       [x] Ingress                [x] NetworkPolicies
[x] Storage                   [x] PersistentVolumes      [x] PersistentVolumeClaims
[ ] CSI                       [x] ConfigMaps             [x] Secrets
[ ] RBAC                      [ ] ServiceAccounts        [x] Pod security
[x] Helm                      [x] GitOps                 [x] Argo CD
[x] Monitoring                [ ] Logging                [ ] Tracing
[ ] HPA                       [ ] Scaling                [~] HA concepts
[~] Troubleshooting           [~] Disaster recovery      [~] Security
[x] Operators and CRDs        [x] Admission webhooks     [x] StatefulSets
```
Pod security moved to ticked on 2026-12-31: the `shiftpilot` namespace enforces the
restricted standard, raised from baseline only after a server-side dry run proved every
pod in it already complied. Storage ticked the same day for the opposite reason: the
database's volume is pinned to one node permanently by `local-path`, which was learned by
having it land on the wrong node and fixing it while the database was still empty.
Admission webhooks ticked because one refused a change of ours and the refusal was
correct. ADR-0030.

StatefulSets and ConfigMaps moved to ticked on 2027-01-02 with the message broker, which is
a StatefulSet written here rather than produced by an operator or a chart, and which takes
its settings and its plugin list from two individually mounted ConfigMap files. Mounted as
single files on purpose: the image writes generated configuration into the same directory on
every boot, and mounting a directory over it stops the broker starting. ADR-0031.

## CI/CD
```
[x] CI                        [ ] CD                     [x] GitHub Actions
[x] Container registry        [x] Image scanning         [x] GitOps deployment
[~] Rollbacks
```
Lint, a lock-file drift check and tests run on every pull request. The image is built,
scanned and published to GitHub's registry from main only, with immutable tags derived
from the commit. **CD stays empty**: nothing deploys, because the manifests do not exist
until RabbitMQ and MinIO are running. PostgreSQL has been since 2026-12-31. ADR-0029,
ADR-0030.

## SECURITY
```
[ ] IAM                       [ ] RBAC                   [~] Secrets
[x] TLS                       [~] Network security       [ ] SAST
[ ] DAST                      [x] Dependency scanning    [x] Container scanning
[ ] IaC scanning              [ ] Kubernetes security
```
Trivy scans the image on every build and fails it on high and critical findings that have
a fix, reporting those without one rather than blocking for ever. **It earned its place on
the first run**: 29 findings, 5 critical, every one in Pillow and every one already fixed
upstream behind an upper bound this repository had written itself. ADR-0029.

## OBSERVABILITY
```
[x] Prometheus                [x] Grafana                [ ] Loki
[x] Alertmanager              [ ] OpenTelemetry          [ ] Tempo
[x] Dashboards                [x] Alerts                 written as code, delivered by Argo CD
[x] Black-box probing         fault-01 drives probe_success to 0 while pods stay Ready
```

## OPERATIONS
```
[x] Backups                   [~] Disaster recovery      [x] RPO
[x] RTO                       [x] Incident response      [x] Postmortems
[~] Runbooks                  [ ] Cost optimization      [x] Capacity planning
```
A snapshot has been restored, and proven to be a restore rather than a restart.
Recovery time was thirty-one and a half minutes without a runbook and should be about
five with the one now written. The recovery point is the last shutdown, because that is
when backups are taken. Disaster recovery stays partial for one reason: the restore was
onto the machine that took the snapshot, and onto a rebuilt machine it has never been
done.

## Evidence for the ticked boxes

A tick without evidence is a claim. These are the demonstrations behind them.

| Item | What was actually done |
| --- | --- |
| Virtualization | Built zp-cp-1 from ISO, cloned it to zp-w-1 and zp-dev with the three identity fixes, took and restored snapshots, diagnosed two guest hangs from `VBox.log` and `journalctl -b -1`, moved VirtualBox from NEM to raw VT-x. ADR-0008 |
| Firewall | ufw on both nodes with per-port rules for 6443, 10250, 8472/udp and 2379-2380, pod and service CIDRs allowed, `DEFAULT_FORWARD_POLICY=ACCEPT` verified through `allow (routed)` in `ufw status verbose` |
| SSH | ed25519 keypair, ssh-agent, `~/.ssh/config`, hardening drop-in that sorts before the cloud-init default, and password auth proven off by `Authentications that can continue: publickey` followed by `Permission denied (publickey)` |
| Worker nodes | zp-w-1 joined with a corrected token written to `k3s-agent.service.env`, restarted with `--no-block` because the unit is `Type=notify`, node label `workload=general` applied, cross-node pod traffic confirmed over the right interface |
| Pods, Deployments, ReplicaSets | `kubernetes/web-deployment.yaml` applied with two replicas, readiness probe and resource requests. Watched two ReplicaSets coexist during a stalled rollout, and recovered with `rollout undo` |
| Services | ClusterIP traced end to end: EndpointSlice contents including not-ready addresses, and the KUBE-SERVICES to KUBE-SVC to KUBE-SEP iptables chain with its sequential probability |
| NetworkPolicies | Deny-all ingress applied to `app=web`, service confirmed unreachable while both pods stayed `1/1 Running`, policy removed and service restored. Repeatable as `scripts/chaos/fault-01-network-policy.sh` |
| Machine ground truth | A0-01 Part A: edition, VT-x state, VBS state, RAM at working idle, core layout, disk, existing hypervisors, listening ports |
| DaemonSets | MetalLB's speaker, one pod per node, running on `hostNetwork: true` and therefore holding the node addresses rather than pod addresses |
| Ingress | Traefik installed from a pinned Helm chart, taking 192.168.56.21 from MetalLB. An Ingress for host `shiftpilot.lab` proven by contrast: the same address and port returns 404 with no `Host` header and the nginx page with one |
| Helm | Chart pinned to 41.5.0, values kept in `kubernetes/traefik/values.yaml`, rendered with `helm template` and read before applying. Reading it caught that the real keys are `service.spec.type` and `accessLog`, not `service.type` and `logs.access` |
| Networking | Two adapters per node with all cluster traffic on the host-only network, node name resolution via `/etc/hosts`, and MetalLB layer 2 proven by matching `arp -a` against the announcing node's MAC address |
| TLS | A private certificate authority built from a self-signed bootstrap issuer, a root CA certificate and a CA issuer, with leaf certificates requested by annotation through cert-manager's ingress-shim. Proven by contrast: `SEC_E_UNTRUSTED_ROOT` before trusting the root, `200` after, and the certificate read out of the Secret with `certutil` rather than taken on trust from the server |
| Pod security, partial | A LimitRange in four namespaces, with the before-and-after measured on the nodes: declared requests rose from 268Mi to 524Mi with no change in actual usage. Also demonstrated that admission rules are not retroactive, by applying the rule and watching seven containers keep their empty declarations until restarted |
| GitOps, Argo CD | Installed trimmed to fit, reading a private repository through a read-only deploy key scoped to that one repository. Proven in three stages: adopted existing objects with no restarts, then reported `OutOfSync` after a hand-made `kubectl scale` while deliberately having no permission to act, then reverted the same change unaided once self-healing was enabled. Pruning left off on purpose |
| Secrets | A 24-character password generated at random, never displayed, encrypted through a pipe so the plaintext never reached disk, committed, pushed, delivered by Argo CD, decrypted in-cluster and compared back against the original in memory. Also proven negatively: the same sealed file with only the namespace changed was refused with `no key could decrypt secret`, so the encryption is bound to name and namespace rather than labelled with them. `kubeseal` verified by checksum before being trusted with anything |
| Monitoring, Prometheus, Grafana | kube-prometheus-stack 91.4.0 installed with four K3s-specific monitors disabled, because K3s runs those components inside one binary and leaving them enabled produces four permanently failing targets and a wall of false alerts on day one. Retention cut to 2 days at 60 second sampling against defaults of 10 days at 30 seconds. Grafana's admin password came from a sealed secret and was never displayed. **It found a real defect within five minutes**: `up == 0` reported node-exporter on zp-cp-1 unreachable because port 9100 was never opened in the firewall. ADR-0015 |
| PersistentVolumes, PersistentVolumeClaims | A 4Gi claim on the `local-path` storage class, **proven real rather than assumed**: the Helm release was fully uninstalled and reinstalled, and the claim survived with its data, because a StatefulSet's `volumeClaimTemplates` are deliberately not deleted with it. The directory was then located on disk at `/var/lib/rancher/k3s/storage/pvc-587487ce-.../` and measured at 31 MB after forty minutes. Three properties of the storage class were read off `kubectl get storageclass` and accepted on purpose: `WaitForFirstConsumer` ties the data to one node forever, `Delete` means no recycle bin, and expansion is `false` so the size can never be increased |
| Capacity planning | The budget predicted that core plus tls plus gitops plus observability would not fit, and it was right. The prediction was discounted because the failure was expected to look like a pod stuck in `Pending` and it arrived as a control plane restart instead. Six measured corrections now recorded, including one, the per-pod overhead factor, that was deliberately **not** revised on evidence known to be too noisy to support it |
| Black-box probing | blackbox-exporter loading `https://shiftpilot.lab` once a minute over the real request path, with full certificate validation against the lab's own authority. **Proven by contrast rather than asserted:** applying the deny-all NetworkPolicy from `fault-01` drove `probe_success` to 0 while `kubectl get pods` still reported `1/1 Running` and `Ready` for both copies. A second probe on plain HTTP stayed green throughout, correctly, because Traefik produces the redirect without ever contacting the application. ADR-0016 |
| Alerts | Two rules written, one for the site being unreachable and one, using `absent()`, for the checker itself going quiet. Delivered by email through Gmail, with the password sealed, committed, decrypted in-cluster and read from a mounted file so it appears in no configuration. Proven end to end by `Watchdog` arriving, and then by `AlertmanagerFailedToSendAlerts` reporting that 47.72 percent of notifications had failed during the hour the password was empty. ADR-0016 |
| Alertmanager | Thirty rule bundles had been evaluating correctly for fifteen days with every result discarded, because nothing had been given a destination. Watchdog is deliberately routed to the inbox rather than thrown away, so that its absence rather than its arrival is the signal |
| Incident response, Postmortems | `docs/postmortems/2026-09-15-control-plane-restart.md`. Root-caused from evidence rather than guessed: two hypotheses were raised, a kernel out-of-memory kill and `systemd-oomd`, and both were eliminated by looking in about two minutes each. The real cause was found in the systemd journal. Written blameless, with a timeline, contributing factors ranked, what went badly including the capacity model that was ignored, and seven numbered actions of which two are done and five remain open |

| Backups | `Stop-LabMode` takes an etcd snapshot on the control plane, copies it off the virtual machine, and compares a SHA-256 fingerprint on both sides before keeping it. Seven copies retained. Scheduled by **event rather than by clock**, because K3s' twelve-hourly default produced four backups in seven weeks on a lab that runs in bursts, and fired at the two times of day work actually happens. Needed a narrow `/etc/sudoers.d/zp-backup` with six NOPASSWD entries, because sudo has nobody to ask for a password over ssh. **Restored from on 2026-12-30.** That same test found the snapshots had no token stored beside them, and a snapshot without its token will not restore onto any machine but the one that made it. The token is now held apart from the snapshots and its fingerprint checked at every shutdown, under a sudo rule that permits the node to be asked for a fingerprint and not for the token. ADR-0028. `scripts/backup/`, `lab-mode.ps1` |
| Disaster recovery, RTO, RPO | First restore performed 2026-12-30 on zp-cp-1. **Proven to be a restore rather than a restart**: a ConfigMap created before the snapshot came back carrying its original age, and one created after it did not come back at all. Both were made with `kubectl create` rather than committed, because Argo CD would have recreated a missing marker and could have faked either answer. The published K3s procedure failed first. Run by hand without the service's own `--node-ip` and `--advertise-address`, the reset wrote the VirtualBox NAT address `10.0.2.15` into the restored database as the etcd member's identity, and the service then refused to start, retrying every five seconds behind a `TimeoutStartSec=0` that means systemd never gives up either. Thirty-one and a half minutes end to end, of which about ninety seconds was the restore itself. `docs/runbooks/restore-etcd.md`, ADR-0028 |
| Terraform | Five Helm releases adopted into Terraform on 2026-11-07 without restarting a single container: Traefik held 14 restarts and 57 days, Argo CD's four held 55 days, Grafana 12, Prometheus 16, and the site answered 200 afterwards. Adoption doubled as an audit and **all five settings files matched what was actually deployed**, including the Grafana figures corrected on 26 October. Done with `import` blocks rather than the `terraform import` command, so each adoption appeared in a plan that could be read before anything happened. ADR-0017 |
| Drift detection | Demonstrated in the only way that counts: five independent comparisons of a written description against live infrastructure, with the deployed values printed beside the file. Zero drift found. A clean `terraform plan` afterwards is a repeatable, one-command version of the same check |

## Corrections made

| Date | Correction |
| --- | --- |
| 2026-09-04 | `docs/runbooks/node-build.md` was missing `Unattended-Upgrade::Remove-New-Unused-Dependencies`, found by verifying the document against the live nodes |
| 2026-09-07 | `docs/runbooks/node-build.md` referenced ADR-0007 and ADR-0008 before either existed. Both now written |
| 2026-09-07 | The resource budget assumed three nodes and 4.85 GB of workload capacity. The lab has two nodes and a measured 2.19 GB. The core profile was trimmed from 2.43 GB to 1.07 GB and MetalLB was added, having been omitted when servicelb was disabled |
| 2026-09-10 | ingress-nginx was retired by the Kubernetes project in March 2026, six months before it was due to be installed here. Its successor InGate is also end of life. ADR-0006's rationale for it was obsolete and ADR-0010 supersedes that part. Found by checking the current release version before writing an install command |
| 2026-09-10 | The 2026-09-07 profile arithmetic counted only what pods report about themselves. Installing four pods that reported 72 MB cost the nodes 230 MB, so a per-pod overhead factor of roughly 40 MB is now applied to every profile total. Several combinations that previously "fit" no longer do |
| 2026-09-10 | Host memory available was recorded as a single figure. It is a range from ~2.9 GB with a full working set to 7.25 GB with applications closed, and the single figure was misleading rather than merely imprecise |
| 2026-09-11 | `lab-mode.ps1` was reported as freeing 0 GB on 2026-09-09. That run had nothing to close, so it measured nothing. A later run under conditions that exercised it released 1.31 GB |
| 2026-09-11 | The 40 MB per pod overhead factor was **not** revised upward despite a reading implying 87 MB, because the baseline it was compared against was taken with cold caches and known to be optimistic. Recorded as a deliberate decision not to fit a model to two noisy points |
| 2026-09-12 | Seven containers were declaring no resources at all, hiding 256 MB from the scheduler, about eleven percent of cluster capacity. One of them, local-path-provisioner, is part of K3s itself, so this was never only a third-party problem |
| 2026-09-12 | Every commit message in the repository was rewritten in plain language. The originals described mechanisms rather than changes, which made the history unreadable by anyone not already holding the context |
| 2026-09-13 | The per-pod memory overhead was modelled as a constant 40 MB from a single observation. Two further installations landed at 87 MB and 61 MB, so it is not a constant. Planning figure raised to 75 MB, near the top of the observed range, and a hypothesis recorded that it scales with container image size. Several profile combinations moved from "fits" to "does not fit" as a result |
| 2026-09-13 | The budget compared full planned profile totals against current remaining headroom, which double-counts the platform components already running. The two questions are now separated: what can be added today, and what the full planned platform needs |
| 2026-09-13 | A `.gitignore` exception written to allow encrypted secret files through opened the entire folder instead. `*secrets*` matched the directory name and never the filenames inside, so un-ignoring the directory un-ignored everything in it and the line meant to restrict that had no effect. Found by deliberately creating a plaintext file and testing, not by reading the rules. Nothing leaked |
| 2026-09-13 | The node-level memory measurement has a noise floor near 50 MB. Adding a 10 MB component showed capacity apparently rising by 46 MB. Recorded so the per-pod overhead figure is not "refined" using measurements that cannot resolve it |
| 2026-09-15 | Every capacity figure in this project measured what a component costs **while running**. Nothing measured what it costs **while arriving**. The monitoring install's burst of writes made the cluster database slow enough to restart the control plane, on a steady-state plan that was correct. Two rules added to the budget: check headroom immediately before a large install, and expect the transient cost to exceed the steady-state cost |
| 2026-09-15 | Grafana was budgeted at 128 MB and measured at 381 MB, three times over and the worst estimate in the project so far. It runs three containers rather than one. Three of the seven monitoring pods had never been budgeted at all, because the estimate was a list of products and the cluster schedules pods. New rule: budget by pod, not by product |
| 2026-09-15 | The firewall runbook was missing two rules that had already been added to the live nodes: MetalLB's memberlist on 7946, added 2026-09-10, and node-exporter on 9100, added today. Both were found only when something broke. The underlying pattern is now written down: anything running with `hostNetwork: true` bypasses the pod network and the machine's firewall applies to it, and **the symptom is never an error message** |
| 2026-09-15 | The node-exporter firewall defect existed on both nodes and appeared on only one. zp-w-1 looked healthy purely because Prometheus happened to be scheduled there. Fixed on both, on the principle that a rule missing everywhere is not a fault of the node that revealed it |
| 2026-09-15 | The host safety rule of 1.5 GB available was recorded as **breached** at 1.38 GB, after both nodes were grown by 512 MB in response to the incident. Recorded in the budget as a breach rather than quietly adjusting the rule. **Overturned 2026-09-30, see below** |
| 2026-09-15 | Buying memory was briefly recommended on the strength of the outage, and that recommendation was **wrong and has been withdrawn**. The reasoning was that the constraint had stopped being productive and started causing outages. The opposite is true: the incident produced a root cause found from evidence, two hypotheses eliminated by looking, and a postmortem with seven actions. A platform with slack absorbs that same event silently and leaves the capacity model wrong. Building this platform inside 16 GB is now recorded as a project-level decision rather than a preference, so that a bad afternoon cannot quietly reopen it |
| 2026-09-15 | **The host safety rule is itself an unmeasured number**, which rule 2 of the budget calls a defect. The 1.5 GB figure was stated and never derived, and available memory is the wrong thing to watch in any case: what stalls a machine is pages being read back from disk. It gets measured before any component is moved on account of it. Re-deriving a rule from evidence is allowed; moving one because it is inconvenient is not, and the difference is that one produces a number carrying a date |
| 2026-09-30 | **The host safety rule was never breached. The breach was a measurement artifact.** Measured settled, ten minutes after boot with the lab and the desktop application running: available memory mean **1569 MB** over 24 samples, hard page reads at a median of **0.6 per second**, and the paging file unchanged to the last decimal place for nineteen consecutive samples. Both alarming readings, 1.38 GB on 2026-09-15 and 1.12 GB earlier the same day, were taken while the system was still converging, one minutes after a resize and restart, the other during boot. The rule keeps its value and now carries a date. **Cost of the artifact: an argument, an emergency resize of both nodes, a postmortem action, and a project-level decision about buying hardware.** Third correction in this project for treating an unsettled reading as a fact |
| 2026-09-30 | Two measurement rules added to the budget, both learned the expensive way. **Watch the right counter:** `\Memory\Page Reads/sec` counts disk reads servicing hard page faults, which is what makes a machine wait, while `\Memory\Pages Input/sec` also counts ordinary file reads and so cannot be interpreted. **Let the system settle and discard the first sample of any rate counter**, because `Get-Counter` computes its first rate against an internal baseline and routinely inflates it |
| 2026-09-30 | **"Alertmanager has no rules" was stated for two sessions and never checked. It was wrong.** Thirty rule bundles had existed since 2026-09-15, evaluating correctly, with exactly one alert firing: `Watchdog`, which fires on purpose so that its absence proves alerting is dead. The real gap was that nothing had ever been given a destination, so fifteen days of correct evaluation went in the bin. The `AGE` column said 15d the whole time |
| 2026-09-30 | **Helm merges some settings and replaces others**, and the difference broke the first Alertmanager configuration. Name-and-value settings merge with the chart's defaults, so a hidden sub-route sending `Watchdog` to a receiver called `null` survived. Lists are replaced outright, so our `receivers` list deleted that same `null` receiver. The result referenced a receiver that no longer existed. **`helm upgrade` reported `STATUS: deployed` both times**, which means "I applied what I understood", not "I did what you meant". The Operator rejecting the config and keeping the previous working one is the system behaving correctly |
| 2026-09-30 | **A secret can exist and contain nothing.** The first sealed mail password encrypted an empty string, because the value was typed at the wrong prompt. `kubectl get secret` showed `DATA 1`, which only means one key exists and says nothing about whether it holds anything. Nothing warned until Alertmanager tried to log in and had nothing to send. Rule added: check the length of a value before sealing it |
| 2026-09-30 | **A test that passes may have travelled the wrong path.** Checking that a pod could reach Gmail on port 587 in plain text proved nothing about what Alertmanager actually does, which is switch immediately to an encrypted connection. That switch was the exact step that had already been seen to hang on port 465. The same shape as the redirect probe staying green during an outage: **a check tells you the truth about the path it travels and nothing about any other path**, observed twice in one day in unrelated places |
| 2026-10-26 | **Nothing warned before a container was killed, only after.** Every alert in the cluster watched machines, and the machine had 650MB spare while Grafana died at 97 percent of its own ceiling. The one rule that eventually spoke, about a pod restarting repeatedly, fires after the container is already dying. Two rules added watching each container against its own limit, at 75 and 90 percent. **A container near its ceiling and a node near its ceiling are different problems with different fixes**, and this project had alerts for only one of them |
| 2026-10-26 | **Every action from the 2026-09-15 postmortem is now closed, six weeks late.** Two of them, the node memory alert and the control plane restart alert, sat unstarted the entire time while the cluster ran without the warnings they describe. A second memory incident happened in the gap, for a different reason. **A postmortem with open actions is a record of what you meant to do** |
| 2026-10-26 | **A limit was set below a measurement recorded in the same file on the same day, and sat there for six weeks.** Grafana was capped at 256Mi while ADR-0015 recorded it at 381Mi. On 2026-10-26 it was killed five times in seventy minutes, every nine minutes, the moment somebody actually opened the interface. **It was never the machine running short:** zp-w-1 had 650MB spare throughout. `OOMKilled` means a container crossed a ceiling we set, which is the opposite problem to node pressure and has the opposite fix. Limit raised to 512Mi, request corrected from 96Mi to 256Mi. See `docs/postmortems/2026-10-26-grafana-oomkilled.md` |
| 2026-10-26 | **Idle is not a test.** Every Grafana measurement in this project was taken while nobody was logged in, and the configuration survived six weeks of nothing happening before failing within nine minutes of real use. New rule in the budget: measure anything with an interface while somebody is using it |
| 2026-10-26 | **One pod was hiding 256 MB from the scheduler**, the same figure ADR-0012 found across seven containers in September, in a values file written after that ADR. Grafana's two sidecar containers had declared no resources at all since installation, so the pod claimed to need 96Mi while using around 350Mi. Now declared, taking the pod's honest total to 352Mi |
| 2026-10-26 | **The alerting worked and nobody saw it.** A packaged rule caught Grafana crash-looping, marked it routine rather than urgent, and filed it correctly into the `ZP Lab` folder. The severity was right and is unchanged. **The failure was that nothing probed Grafana the way the website is probed**, so the alert described a symptom rather than the thing anyone cared about, and that **a folder nobody opens is a bin with extra steps**. Detection came from a human opening a browser. Fixed by adding a Grafana probe and putting currently-firing alerts at the top of the dashboard |
| 2026-10-26 | The Helm repository cache in `%TEMP%` was deleted by Windows again and broke `helm upgrade` **in the middle of the incident**. This was found and written down on 2026-09-30 as belonging in the rebuild runbook, and the runbook was not written. Cost a minute here; during a real rebuild it would cost considerably more. Gap 16, now with a worked example |
| 2026-09-30 | **A whole measurement method was invalidated, not just a number.** VirtualBox does not appear among the host's ten largest memory consumers, and all eight of its processes hold only 102 MB of working set between them, despite the two machines being allocated 5 GB. The memory is genuinely consumed, proven by difference twice over. Guest RAM is allocated and **locked by VirtualBox's kernel driver**, so it is accounted against the kernel and never appears in the supervising process. **Rule: audit host memory by difference, stopped versus running and settled both times, never by summing process working sets** — that method is blind to the largest consumer on the machine. A per-process sort is still the right tool for choosing which application to close, which is all `lab-mode.ps1` uses it for |

| 2026-10-30 | **A backup had been failing silently for six weeks and nothing said so.** `sudo k3s etcd-snapshot ls` showed a zero-byte `.part` file dated 2026-09-15, left behind when the scheduled snapshot died in the same etcd contention that restarted the control plane. It sat in the snapshots folder looking like a backup until somebody listed the directory by hand. The September postmortem now has a contributing factor it did not have before: **the scheduled snapshot was not an innocent bystander, it fired at 00:00:02 and etcd latency went from ~130 ms to 1.9 s within two seconds** |
| 2026-10-30 | **The backup worked by hand and failed over ssh, twice, for a reason that looked like nothing.** `sudo` caches your password for about fifteen minutes, so every manual test was riding on a password typed earlier. An ssh command has no terminal, so sudo had nobody to ask and gave up. Fixed with five narrow NOPASSWD entries rather than a blanket rule, on the principle that the useful question is not "how do I lock this down" but "what is the smallest permission that makes the job work" |
| 2026-11-07 | **The existence of a values file does not prove it was deployed.** `Get-ChildItem` found five, which answers "do files exist" and not "do they match the cluster". The import plans answered the real question by printing the deployed settings beside the file. All five matched, but the proof came from the import rather than from the listing. Same shape as every other check in this project that travelled the wrong path |
| 2026-11-07 | **An adoption silently became a creation.** An `import` block was removed from the Terraform configuration by mistake and the plan changed from `1 to import, 1 to change` to `1 to add`, with no warning. Terraform reads "absent from my memory" as "absent from the world" and has no category for "exists, but not mine". Helm would have refused the duplicate name; **AWS would not have**, and the result there is two of something with traffic split between them. Caught only because the plan was read before typing `yes` |
| 2026-11-07 | **Adopting a release applies the provider's defaults for everything not stated.** `max_history` defaults to 10 in the Helm command line and to **0, meaning unlimited, in the Terraform provider**, so importing would have quietly switched every release to keeping revisions forever. Helm stores each revision as a Secret in etcd, which is the database that struggled on 2026-09-15 while a 405 KB release Secret was being written. Set to 5 deliberately on all five. **Silence in a resource block is not neutrality, it is a default you did not choose** |
| 2026-11-07 | **A Helm upgrade is not purely declarative.** Adopting Argo CD ran `argocd-redis-secret-init`, a chart hook Job, despite the rendered objects being identical, and that is why it took 49 seconds rather than 2. Harmless and idempotent here. A chart with a database migration in a pre-upgrade hook would make a "no change" adoption anything but, so hooks get checked before a chart is adopted |
| 2026-11-07 | **The Helm cache in `%TEMP%` broke a command for the third time**, now `terraform plan`. Found 2026-09-30, broke `helm upgrade` mid-incident on 2026-10-26, written into that postmortem as action 7 and left open both times. The fix was one environment variable: `HELM_REPOSITORY_CACHE` now points at `C:\Users\3Jay\.helm\cache`. **An open action is a thing that comes back at the least convenient moment.** It also exposed a reproducibility hole: Terraform is only as reproducible as the things it shells out to, and this configuration needs `helm repo add` on any new machine |
| 2026-11-07 | **PowerShell split a command-line argument at a full stop.** `terraform plan -out=blackbox.tfplan` failed with "Too many command line arguments" because Terraform received `-out=blackbox` and a stray `.tfplan`; the error mentioning a working directory is what gave it away. The same flag without a dot had worked minutes earlier. **Fifth argument-mangling failure in this project.** Rule: quote the whole argument when passing it to a program that is not PowerShell |
| 2026-11-07 | **The sealed-secrets key rotated and the backup of it did not.** Two keys now exist, one 55 days old and one 12 days old, because the controller rotates roughly every thirty days and keeps the old keys to open old secrets. The September copy saved next to `Lab_info.txt` holds only the first. Everything sealed so far is still recoverable; **anything sealed from now on is not covered by that file.** Nothing is broken, and a safety net is smaller than it was believed to be. This is how backups stop working: not by failing, but by going stale while the system moves on. The etcd snapshot captures every key automatically, which is the better answer |

| 2026-11-07 | **The Helm provider answers "it does not exist" when it means "I cannot see".** With the cluster powered off, `terraform plan` refreshed all five releases, found nothing, and produced a confident plan reading `5 to add`. The state was intact the whole time and `terraform state list` proved it a second earlier. **The Kubernetes provider, in the same run, against the same unreachable cluster, errored honestly.** Two providers, one failure, two behaviours. What prevented a plan being applied was the Kubernetes data source aborting the run, and that data source was written as a throwaway plumbing test an hour earlier. **Luck, not design.** The rule: a plan is only as true as the connection it was made over, and a tool that fails loudly cannot be assumed |
| 2026-11-07 | **"Powered on" is not "ready", and the second attempt made the same wrong plan.** The virtual machines reported started, `terraform plan` was run about thirty seconds later, and the API server was still booting. Second time in one session that something was asked before it was ready. New ordering, kept as a habit: **`kubectl get nodes` must return two `Ready` lines before any Terraform command.** A cheap check that fails honestly, run before an expensive one that does not, is most of what a runbook is |

| 2026-11-10 | **Renaming things in Terraform is a demolition unless you say otherwise.** Collapsing five Helm release blocks into one `for_each` block changed every address in the state, which Terraform reads as five things to destroy and five to create: the whole platform uninstalled and reinstalled, front door included. Five `moved` blocks said "same thing, new name" instead, and the plan reported `0 to add, 0 to change, 0 to destroy` with 32 unchanged attributes on each release. Helm revisions and timestamps afterwards proved no Helm command ran. The rule underneath: Terraform makes reality match the configuration, and anything it owns that the configuration stops mentioning, it deletes |
| 2026-11-10 | **One folder move broke two unrelated things for the same reason.** Moving the lab configuration into `terraform/lab/` broke the `file()` path to the Helm settings, which was relative to the folder, and silently disabled the ignore rules, which named the folder. The second one offered about a hundred megabytes of provider binaries up for commit. Found by reading `git status` before `git add`, not by anything failing. Ignore rules are now written without a folder so they match at any depth, and were tested with `git check-ignore` |
| 2026-11-17 | **A second copy of a database protects against a broken machine and not against a mistake.** Multi-AZ keeps a standby identical to the primary continuously, which is exactly what makes it useless against a bad delete: the standby obeys the same statement a fraction of a second later, leaving two perfect copies of the wrong data. Rewinding from backups is a different mechanism with a different recovery time. Production needs both and they are not alternatives |
| 2026-11-17 | **A validation can be stricter than the API it describes, and often should be.** The backup retention rule was first written to allow 0, because that is what AWS accepts. Zero means no backups at all. The floor was raised to 1 as a deliberate platform policy, and the error message says AWS would allow 0 and this platform does not, so the next person learns a decision was made rather than assuming a restriction |
| 2026-11-13 | **Three defaults nobody chose, found by reading one plan.** The first EKS plan showed the cluster's API open to the whole internet, no private path for the workers, and a support setting that keeps an out-of-date cluster running at about six times the price. None of the three was written in the configuration. They were the provider filling in silence, the same way `max_history` became unlimited when the Helm releases were adopted. All three are now stated explicitly, and the settings that differ per environment have no default at all, so leaving one out is an error instead of a quiet choice |
| 2026-11-13 | **A plan does not check that a version exists.** `terraform plan` would have accepted any Kubernetes version string, because that is only validated when a cluster is created, which in this track is never. The version was checked by asking AWS directly with `aws eks describe-cluster-versions` before it was written down. A plan proves the configuration is well formed and proves less than it appears to |
| 2026-11-13 | **A plan with the right count and the wrong content.** The staging environment was copied from development and planned `20 to add`, exactly the expected number, while still carrying development's address range and a project tag mangled by a find-and-replace. The validation rules passed too, because the range was a perfectly valid /16. **No tool can know that a valid range belongs to another environment.** Only reading the plan against the decision table caught it. Checking the summary line is necessary and not sufficient |

| 2027-01-02 | **A pod's name is stable and the pod behind it is not.** The broker was failing a startup check whose time limit had been left at the one-second default, and the fix was pushed. Twenty minutes later the pod's own definition was read back and already carried the fix, from which it was concluded that the fix had landed and the cause lay elsewhere. It had landed, into a **replacement pod created three minutes earlier** under the same name. The conclusion drawn from reading it was wrong, and the first diagnosis had been right all along. The three fields that say whether it is still the same pod are its start time, its restart count and its `controller-revision-hash`, and none of them were checked |
| 2027-01-02 | **Five minutes is a number that means two different things, and it was read as one.** A restart every five minutes was attributed to a startup check, because thirty failures ten seconds apart is exactly five minutes. Evidence said otherwise: the previous container exited 255 with reason `Unknown`, and both pods in the namespace logged `SandboxChanged` within one second of each other, which is the node having been shut down and started again by `Stop-LabMode` and `Start-LabMode`. The same cause explains an earlier restart that morning which was also put down to probes. **The check did time out once under boot contention, and the thirty-failure budget absorbed it** — so the hypothesis was right about the mechanism, wrong about the cause, and the coincidence of the interval is what made it convincing |

## Current position

**Sprint 12 complete. The AWS reference architecture is written and planned, and the first
application is built but not yet deployed.**

Running: a two-node K3s v1.36.4+k3s1 cluster on zp-cp-1 (192.168.56.11) and
zp-w-1 (192.168.56.12), allocated 2560 MB and 3584 MB respectively, with embedded etcd and servicelb
disabled. MetalLB v0.16.1 hands out 192.168.56.20 to .30 in layer 2 mode. Traefik
v3.7.13 holds 192.168.56.21. cert-manager v1.21.1 runs a private certificate
authority. `https://shiftpilot.lab` serves a two-replica nginx Deployment over a
chain that validates cleanly, and plain HTTP is redirected.

Two runbooks written and verified section by section against the live nodes, though
neither has been executed start to finish on a blank machine. Two chaos faults
committed, both run end to end and both proven idempotent.

Argo CD watches the `kubernetes` folder of this repository and puts back anything that
drifts from it. Pruning is deliberately off. Secrets can now be encrypted on the
workstation and committed, so a real password lives in this repository safely.

Prometheus and Grafana now record what the cluster is doing, at 60 second sampling
kept for two days on a 4Gi volume that has been proven to survive the software that
created it being uninstalled. **The cluster has a memory.** It found a firewall defect
within five minutes of starting and caused an outage while being installed, both of
which are written up.

A probe now loads the site once a minute the way a visitor does, and alerts arrive by
email. **Both were proven rather than assumed:** breaking the site drove the probe to
zero while every component still reported itself healthy, and the first alert to arrive
was the monitoring reporting its own hour of failed deliveries.

Ten alert rules are now written as code and delivered by Argo CD, covering the site, the
checkers themselves, node memory, control plane restarts and every container against its
own ceiling. A twelve-panel platform health dashboard is defined as a ConfigMap rather
than clicked together, with currently-firing alerts at the top of it.

The cluster database is captured every time the lab shuts down, copied off the virtual
machine and checksum-verified on arrival. **One of those copies has now been restored**,
and proven to be a restore rather than a restart by a marker created after the snapshot
which did not come back. The same test found that none of the copies carried the key that
decrypts them, so the cluster token is now kept somewhere other than the snapshots and its
fingerprint is checked at every shutdown. Recovery took thirty-one and a half minutes
without a runbook, almost all of it spent discovering that the published procedure is
incomplete for this cluster. There is a runbook now. ADR-0028.

Terraform owns all five Helm releases. They were adopted rather than rebuilt, and nothing
restarted: every pod kept its age and restart count through all five changes and the site
answered 200 at the end. The adoption doubled as an audit of the repository against the
cluster, and the repository passed. cert-manager and MetalLB stay outside it, because they
were installed with `kubectl apply` and there is no release to take over.

Terraform state is in S3 rather than on the laptop, versioned so a bad run can be rolled
back, and locked by S3 itself. This is the project's first real AWS footprint. Expected
cost is under a cent a month, behind a 10 USD budget alarm set before anything was
created.

The lab's Terraform was restructured from five repeated blocks into one block and a table,
with every address in the state renamed and nothing destroyed.

The AWS reference architecture has its first layer. The network is one module with five
settings, called by production (10.20.0.0/16, three zones, three NAT gateways), staging
(10.30.0.0/16, two zones, one gateway) and development (10.40.0.0/16, two zones, one
gateway). ADR-0019.

On top of each network sits an EKS cluster: a control plane run by AWS on Kubernetes 1.36,
and a group of workers that are ours, between 3 and 4 in production, 1 and 2 in staging,
1 and 2 in development. The cluster's API is reachable privately by the workers and
publicly only from a listed address range. Ninety-five resources planned across the three
environments, none built, nothing spent. If switched on, the floor would be about 684 USD
a month. ADR-0020.

Each environment also has a PostgreSQL database on RDS, in the walled-off subnets built
for it. Production keeps a second copy in another zone and 35 days of recoverable history,
two full payroll cycles. Staging and development keep neither. The password is generated
and held by AWS and has never been seen by Terraform or a person. Only things wearing the
cluster's badge may connect. 107 resources planned across the three environments, none
built, nothing spent; the floor if switched on would be about 810 USD a month. ADR-0021.

Pods can now hold their own AWS permissions rather than borrowing the machine's. The load
balancer controller is the first to get them, with the permission list the controller
project publishes rather than one written here, bounded by tags so it may only alter what
it created. Revoking a pod's access is deleting one small resource, not rewriting a policy.
ADR-0022.

The subnets the controller looks for are tagged, and the controller itself is installed
from a second Terraform configuration that runs after the cluster exists. 122 resources
planned across the three environments, none built, nothing spent. **The platform layer is
the only thing here that has never been through a plan**, because its data sources read a
cluster that has never been built. ADR-0023.

The cluster can now create its own machines. Karpenter watches for pods that cannot be
placed and starts a machine that fits, in under a minute rather than the three to five an
Auto Scaling group takes to do the same thing. It may choose two, four or eight processor
machines from three instance families, and it is given two pools to build from in
production: on-demand up to 32 processors for the steady traffic, then Spot above that for
the shift-change overflow. Development gets Spot alone, deliberately, so that a node being
reclaimed is a routine event somewhere it costs nothing.

That changed the job of the node group underneath. Karpenter cannot create the machine it
is running on, so those workers stopped being where the application runs and became the
floor that holds Karpenter, CoreDNS and the load balancer controller. Production runs
three of them, one per zone, sized by how many machines can fail before the cluster can no
longer repair itself rather than by how much work they do. 206 resources planned across
the three environments, none built, nothing spent. ADR-0024, ADR-0025.

The lab produced the project's first measured before-and-after result on 2026-12-13.
Two replicas under a steady ten requests a second, both moved onto one node, then that
node drained. Twelve of six hundred requests failed, inside a window of about 1.2 seconds.
A nine-line PodDisruptionBudget was added through git, the identical drain was run again,
and none failed. The drain output shows the eviction being refused twice while a
replacement came up, which is the pause that was missing. ADR-0026.

All three things that make a pod safe to move now hold for that workload, though only
two were put there on purpose: the third turned out to come from the nginx image, which
asks Kubernetes for the graceful shutdown signal. That does not carry over to anything
written in-house, so it is recorded as a requirement every application must meet rather
than as a solved problem.

A scheduling rule followed on 2026-12-30, so the two copies are spread across machines by
declaration rather than by the scheduler's preference. Soft in the lab, because two nodes
and two replicas leave no room for the extra pod a rolling update creates, and the hard
form would wedge that update indefinitely. The production form is the same four lines
keyed on zone with the hard strength, which is what three availability zones make
affordable. What it does not do is repair a spread that has already drifted, which is
gap 60. ADR-0027.

The application now exists. ShiftPilot's API, its photo worker and its database schema were
written on 2026-12-30, and a pipeline checks, builds, scans and publishes the image. Nothing
runs it yet. ADR-0029.

Its database is running. PostgreSQL 18 is managed by the CloudNativePG operator, as one
instance on the worker node, in a namespace that enforces the restricted pod security
standard. ADR-0030.

**Next:** RabbitMQ and MinIO in the cluster, which are the last two things ShiftPilot needs
before it can be deployed, and then the manifests and the promotion step that deploy it.
After that, the restore onto a freshly built machine, which is now the largest untested part
of recovery (gap 61), and backups of the database itself (gap 74). On the AWS side, object
storage for clock-in photos, which is the second user of pod identities, and DNS and
certificates, which are the two gaps left in the request path.

**Known gaps, carried forward:**

1. ADR-0001 lives inside `docs/00-charter/roadmap-and-repo.md` rather than in
   `docs/decisions/`. ADR-0002 was promised in prose and never written.
2. ADR-0003 and ADR-0004 outstanding, which blocks environment strategy, naming and
   tagging.
3. The `base-hardened` snapshot was taken from a running VM and should be retaken from
   a cleanly powered-off one before zp-w-2 is cloned. Evidence:
   `zp-cp-1\Snapshots\*.sav` and `zp-w-1\Snapshots\*.sav`.
4. One Traefik replica is a single point of failure for every service behind it.
   ADR-0010.
5. ~~MetalLB and cert-manager carry no resource requests.~~ **Closed 2026-09-12** by
   the LimitRange in ADR-0012. Seven containers had declared nothing, including K3s'
   own local-path-provisioner, hiding 256 MB from the scheduler. Coverage is still
   manual for namespaces created later.
6. Every client that wants to reach `shiftpilot.lab` needs a manual hosts file entry
   **and a manual root certificate installation**. There is no DNS server for the lab
   and no way to distribute trust. ADR-0011.
10. The private certificate authority publishes no revocation information, so a leaked
    certificate cannot be cancelled in any way a client will notice. Windows Schannel
    refuses without `--ssl-no-revoke`. Acquiring a real domain and moving to Let's
    Encrypt DNS-01 would remove this, gap 6, and the root key risk at once. ADR-0011.
11. The root certificate authority's private key sits in a Kubernetes Secret, which is
    base64-encoded and not encrypted. It can sign for any name, including real ones,
    on any machine that trusts it.
12. The root certificate is valid for five years with no rotation plan.
13. **The repository credential Argo CD uses is not in the repository.** Partially
    closed 2026-09-13: every other secret can now be encrypted and committed, per
    ADR-0014. This one cannot, because the encrypted file would live in the repository
    Argo CD cannot read without it. That part is inherent and will remain until the
    cluster authenticates rather than holds a key.
14. Argo CD manages the `kubernetes` folder and the database operator, and not the rest of
    the platform. **Narrowed since it was written:** Traefik, Argo CD and three other Helm
    releases are now owned by Terraform (ADR-0017). cert-manager and MetalLB are still
    installed by hand, which is gap 42. This is partial GitOps and should be described
    that way.
15. Argo CD's ApplicationSet controller is disabled by scaling it to zero, because the
    chart no longer offers a switch. A future chart version could quietly restore it.
16. Rebuilding the cluster requires applying `argocd/application.yaml` and the
    `zp-repo` secret by hand before anything else works. That runbook does not exist.
17. There is no review step before a change reaches the cluster. One author, no branch
    protection, and Argo CD deploys a bad commit exactly as reliably as a good one.
18. ~~The initial Argo CD admin password has not been changed.~~ **Closed 2026-09-13.**
    Password changed and `argocd-initial-admin-secret` deleted.
19. **The Sealed Secrets private key is the single point of catastrophe.** Lose it and
    every encrypted file in this repository is permanently unreadable. It is backed up
    to `dev/_local-secrets/`, which is **on the same disk as the cluster**, and the
    restore has never been tested. ADR-0014.
20. Sealed files are encrypted to this cluster specifically and do not transfer to
    another one. A rebuild must restore the key backup before any secret can be
    delivered, which makes the missing rebuild runbook more consequential than it was.
21. There is no key rotation policy. The controller rotates for new secrets and keeps
    old keys indefinitely so existing files still decrypt, so the set of keys that must
    be protected only grows.
7. The two nodes are running different kernels, 6.8.0-139 on zp-cp-1 and 6.8.0-138 on
   zp-w-1, because unattended-upgrades lands patches on different days and
   `Automatic-Reboot` is off. Configuration drift, harmless today.
8. `lab-mode.ps1` must be dot-sourced from the repository directory before it can be
   called, which is a thing that will be got wrong under pressure. It should be a
   module or a wrapper.
9. Unexplained: on 2026-09-10 zp-cp-1 reported 17 minutes of uptime roughly 90 seconds
   after being started. The save-and-restore theory was disproven. Recorded rather
   than resolved.
22. ~~**Nothing watches this cluster from the outside.**~~ **Partly closed 2026-09-30** by
    ADR-0016. A probe now loads the site over the real request path once a minute and
    would have caught the 7 September fault. **It still runs inside the cluster**, so it
    shares fate with what it watches: if the cluster dies the probe dies with it and
    reports nothing. The honest name for it is in-cluster path probing, not black-box
    monitoring. A genuinely external probe needs somewhere outside the laptop to run.
23. ~~**Alertmanager is installed, has no rules and has nowhere to send anything.**~~
    **Closed 2026-09-30.** It had thirty rule bundles all along. It now emails. Two
    smaller gaps replace it: see 32 and 33.
32. **Email is the only alert channel and there is only one Alertmanager.** If the
    internet is down, or Gmail refuses the login, or that single pod is gone, nothing is
    delivered and nothing says so. The only protection is noticing that the daily
    `Watchdog` email has stopped arriving, which requires a human to notice an absence.
33. **The probe cannot detect a name resolution failure.** `shiftpilot.lab` does not
    resolve inside the cluster, so the pod is handed the answer directly with
    `hostAliases`. If name resolution breaks for real clients, the probe stays green.
    Same underlying cause as gap 6, and the same fix: a DNS server for the lab.
34. ~~**Nothing alerts on node memory.**~~ **Closed 2026-10-26, six weeks late.** Four
    rules added: node memory low and critical, control plane restarted and flapping.
    Every action from the 2026-09-15 postmortem is now done. The delay is itself the
    finding: the analysis was right on the day and two actions sat unstarted while the
    cluster ran without the warnings they describe.
38. ~~**Nothing warns before a container hits its own limit.**~~ **Closed 2026-10-26**,
    the day it mattered. Warning at 75 percent of a container's own ceiling, critical at
    90. Node-level alerts cannot see this: on 2026-10-26 the machine had 650MB spare
    while Grafana was being killed at 97 percent of its own limit. **A container near its
    ceiling and a node near its ceiling are different problems with different fixes.**
39. **Containers with no limit are invisible to the container-limit alerts**, because a
    container without a ceiling cannot be near one. That is `local-path-provisioner` and
    `metrics-server`, left unlimited deliberately in ADR-0012. The decision stands; the
    consequence is now written down.
35. **No limit in this repository except Grafana's has been checked against measured
    usage.** Grafana's was 256Mi against a measured 381Mi for six weeks and nobody
    noticed until it started dying. The others may be fine. Nobody has looked. Action 6
    of the 2026-10-26 postmortem.
36. **There is no habit attached to the routine alerts folder.** The routing is correct
    and a correct message sat in it unread while the service it described was down.
    Currently-firing alerts now appear at the top of the platform health dashboard, which
    helps only when the dashboard is opened, and which lives inside Grafana so it is
    unavailable exactly when Grafana is the thing that broke. Action 8 of the 2026-10-26
    postmortem.
37. **Detection still depends on a person looking.** Every failure found in this project
    so far was found by a human opening something, including the one where the alerting
    fired correctly. That is the gap between having monitoring and being monitored.
24. **The metrics volume cannot be expanded.** `local-path` reports
    `allowVolumeExpansion: false`, so the 4Gi is permanent. At a measured 1.1 GB per day
    with two day retention there is margin, but a change to the scrape interval or the
    number of targets eats it quickly, and recovering means recreating the volume and
    losing the history.
25. **The metrics volume is tied to zp-w-1 forever.** `WaitForFirstConsumer` binds it to
    the node the pod first landed on, the reclaim policy is `Delete`, and there is no
    backup. Losing that node loses the data with no way to move it.
26. **Grafana has no storage.** Dashboards drawn by hand in the interface are lost on
    restart. Accepted on purpose, and the reason dashboards belong in git as code.
27. ~~**The host safety rule is breached**, at 1.38 GB available against a stated
    1.5 GB.~~ **Closed 2026-09-30.** It was never breached. Measured settled, the host sits
    at 1.53 GB with hard page reads at a median of 0.6 per second and the paging file
    static. Both alarming readings were taken while the system was still converging. The
    rule keeps its value and now carries a date. What remains true is that there is no
    headroom left to give, so the profile switch in gap 30 is still the lever.
31. ~~**VirtualBox does not appear among the host's ten largest memory consumers**, despite
    5 GB of guest allocation.~~ **Closed 2026-09-30.** All eight VirtualBox processes hold
    102 MB between them. Guest memory is allocated and locked by VirtualBox's kernel
    driver, so it is charged to the kernel rather than to `VBoxHeadless.exe`. The rule that
    follows is in the budget: audit host memory by difference, never by summing process
    working sets.
30. **The profile switch is a document, not a mechanism.** The budget has said since
    2026-09-07 that profiles are enabled and disabled by a documented command rather
    than by hand-deleting namespaces. There is no such command. Now that shrinking the
    lab is the only lever left, this is the thing that has to exist next.
28. **A Helm release stuck in `pending-install` has no runbook.** It happened on
    2026-09-15, it refuses to install, upgrade or roll back, and the obvious next action
    is the wrong one. Recovery was an uninstall and reinstall. Postmortem action 7.
29. **Single control plane node.** ADR-0006 called it a quorum of one and warned it was
    not high availability. On 2026-09-15 that warning became a 35 second outage from an
    event that a real cluster handles as a failover. This is the clearest example in the
    project of the difference between simulated and real high availability.
38. ~~**No restore has ever been attempted, and this is the largest open risk here.**~~
    **Closed 2026-12-30.** A snapshot was restored on zp-cp-1 and proven to be a restore
    rather than a restart. It took thirty-one and a half minutes and produced the runbook.
    What replaces it is narrower: the restore onto a rebuilt machine, gap 61. ADR-0028.
39. ~~**The Terraform state file is on one disk with no backup.**~~ **Closed 2026-11-07,
    same day it was opened.** State now lives in S3 at
    `zp-terraform-state-kavira/lab/terraform.tfstate` with versioning on, so every
    previous copy is kept, and locking handled by S3 itself rather than a DynamoDB table.
    The 48 KB local backup left behind by the migration was deleted once a plan returned
    `No changes` with no local state present. ADR-0018. What remains is that access is a
    long-lived IAM user with static keys on the laptop, which belongs to Phase 8.
45. **Nothing protects against the Helm provider's "unreachable equals empty" answer.**
    When it cannot reach the cluster it reports every release as absent and plans to
    create them. Today a Kubernetes data source in the same configuration errored
    honestly and aborted the plan, which was luck rather than design. The habit that
    follows is to run `kubectl get nodes` before `terraform plan`, and it is a habit
    rather than a control.
40. **Terraform depends on this laptop's Helm repository cache.** The configuration is
    version-pinned and in git, and it still fails on any machine where `helm repo add`
    has not been run. A pipeline would need that step before Terraform ever runs. Belongs
    in the rebuild runbook alongside gap 16.
41. **The sealed-secrets key backup is stale.** Two keys exist, 55 and 12 days old, and
    the September copy saved beside `Lab_info.txt` holds only the first. Everything
    sealed so far is still recoverable; anything sealed from now on is not covered by
    that file. The etcd snapshot captures both automatically, which makes gap 61 more
    urgent rather than less.
42. **cert-manager and MetalLB are outside Terraform.** They went in with
    `kubectl apply -f` and have no Helm release to adopt. Bringing them in means
    reinstalling them as charts, which risks an outage in the certificate authority and
    the load balancer at once, or hand-labelling every object so Helm accepts ownership.
    Two of seven components, stated rather than implied. ADR-0017.
43. **K3s still takes its own snapshot every twelve hours**, at 00:00 and 12:00 UTC,
    which is 08:00 and 20:00 local and therefore the middle of the working day. It now
    adds nothing, because the shutdown backup covers it, and it has already contributed
    to one outage. Turning it off is a change to how K3s starts and deserves its own
    moment.
44. **Every backup is on the same physical disk as everything it protects.** The etcd
    snapshots, the repository, the virtual machines and the key file all live on one
    SSD. Encryption has been deferred until a copy actually leaves the laptop, on the
    grounds that encrypting a file that never moves protects against nothing that is not
    already lost.
46. **The platform layer cannot be verified by a plan.** Everything else under
    `terraform/aws/` was checked against a real account. This one fails at
    `data.aws_eks_cluster`, because it reads a cluster that has never existed, so
    `terraform validate` is the only check available. Validate reads grammar and knows
    nothing about whether the values are right. **Two levels of confidence now exist in
    this repository and they must not be described as one.** ADR-0023.
47. **A subnet tag is a dependency Terraform cannot see.** The load balancer controller
    finds its subnets by reading `kubernetes.io/role/elb` at runtime. Remove that tag and
    `terraform plan` reports no changes while load balancers silently stop being created.
    `depends_on` cannot express it and neither can anything else. ADR-0023.
48. **Three things must move together when the controller is upgraded**: the Helm chart
    version, the vendored IAM policy JSON pinned to v2.14.1, and
    `load_balancer_controller_version` in the eks module. Nothing enforces it, and a
    mismatch appears as one API call failing at an unpredictable moment. ADR-0022,
    ADR-0023.
49. **The two AWS layers have an order and nothing enforces it.** Applying
    `terraform/aws/platform/` before `terraform/aws/environments/` fails at the data
    source, which is at least loud. Nothing records the order except ADR-0023 and this
    line.

50. **No application written here will shut down cleanly unless somebody makes it.**
    Narrowed twice on 2026-12-13. Three mechanisms make a pod safe to move, and for the
    lab's `web` workload all three now hold: readiness probes from ADR-0009, a disruption
    budget from ADR-0026 measured at 12 failures in 600 without it and 0 with it, and
    graceful shutdown. **Only two of those were deliberate.** The third came from the
    nginx image declaring `STOPSIGNAL SIGQUIT`, which has been true all along and which
    nobody here had checked. It does not generalise: a signal means only what the program
    catching it decides, and an image that runs its command through a shell never
    delivers the signal to the application at all. So this is now a standing requirement
    on every application rather than a missing platform feature. ShiftPilot's worker was
    written on 2026-12-30 to catch the signal and finish the message in hand, and that has
    never been exercised in the cluster because nothing deploys it yet. ADR-0025's five
    minute consolidation delay stays until a real application satisfies the rule.
    ADR-0009, ADR-0025, ADR-0026.
58. **The load test cannot see the failure that is left.** The lab workload answers in
    about a millisecond, so at ten requests a second a pod is mid-request roughly one
    percent of the time and almost nothing is ever caught in flight. A real API call
    writing to a database would be caught perhaps a third of the time. Until the generator
    can produce slow requests, a clean result proves the no-endpoints window closed and
    nothing more. **A test that cannot produce a failure is not evidence the failure is
    absent.** ADR-0026.
59. **A connection arriving mid-eviction is still unaccounted for.** Answered the
    original form of this gap on 2026-12-13: the nginx image does declare
    `STOPSIGNAL SIGQUIT`, so requests already in progress are finished rather than cut
    off. What remains is the narrower race, where kube-proxy is still routing to a pod
    that has already closed its listen socket. The usual answer is a pre-stop delay. No
    such failure was seen in run 3, but roughly ten requests passed through that window,
    which is too small a sample to conclude anything either way. ADR-0026.
60. **Nothing repairs a spread once it has drifted.** A topology spread constraint was
    added on 2026-12-30 and is consulted only while a pod is being placed, which is what
    the `IgnoredDuringExecution` in its family name means. Observed directly: both `web`
    pods were forced onto one node, both nodes were made schedulable again, and they
    stayed there. So the state that produced the twelve failures in ADR-0026 is still
    reachable, and the budget rather than the spread rule is what protects the service.
    The component that would fix this is a descheduler, which evicts pods so they are
    placed again, which is itself a voluntary disruption and therefore governed by that
    same budget. Not installed, and not obviously wise on two nodes. ADR-0026, ADR-0027.
51. **The node group is not tainted.** Nothing stops application pods being scheduled onto
    the three machines reserved for platform components, so a busy deployment can fill the
    floor that Karpenter itself has to stand on. The Karpenter chart already tolerates
    `CriticalAddonsOnly`; nothing applies it. ADR-0024.
52. **The node group's machine type was sized for a job it no longer has.** `t3.large` was
    chosen when those workers carried the application. They now hold three small
    controllers. The size has not been revisited and is being paid for three times over in
    production. ADR-0020, ADR-0024.
53. **Two values cross a state boundary as strings.** The platform layer builds the
    interruption queue name and the node role name from the cluster name, because the
    module that created them is in the other Terraform state and cannot be referenced.
    Rename either one at the source and nothing fails loudly: Karpenter starts with
    interruption handling silently disabled, or cannot launch a node at all. A remote state
    backend turns both into references. ADR-0018, ADR-0025.
54. **Graviton is left on the table until CI builds for both architectures.** CI has existed
    since 2026-12-31 and builds for one. Karpenter is restricted to Intel and
    AMD machines because nothing builds container images for two processor architectures.
    That is roughly twenty percent of the compute bill, deferred as a requirement on the
    CI work rather than forgotten. ADR-0025.
55. **Karpenter holds a permission for a feature that is switched off.** The zonal shift
    permission list was transcribed from the published template, which includes it, while
    `settings.enableZonalShift` stays false because zonal shift is not enabled on the
    cluster. An unused grant, kept deliberately so the six lists still match their source.
    ADR-0024, ADR-0025.
56. **Two things must move together when Karpenter is upgraded**, the same shape as gap 48:
    the Helm chart version and the six permission lists transcribed from the CloudFormation
    published with that version. Nothing enforces it. Also unexplained and worth checking
    at a first real install: the 1.15.3 chart ships a controller image tagged 1.14.1.
    ADR-0024.
57. **Every capacity number in the NodePools is reasoned, not measured.** The 32 and 256
    processor limits in production, the 8 and 32 in staging, the 16 in development, and the
    two-to-eight machine size are all starting positions argued from the company profile.
    The first load test is the first time any of them can be checked, and it is the same
    status as ADR-0020's original maximum of nine. ADR-0025.
61. **The restore has only ever been done onto the machine that took the snapshot.** That
    machine already holds the cluster token, so the test cannot fail the way a real rebuild
    would. Restoring onto a freshly built machine additionally needs `--token`, and the node
    objects inside the snapshot describe machines that no longer exist and have to be deleted
    by hand. Until that is done the rebuild case is a prediction, not a capability. ADR-0028.
62. **The recovery point is whenever the lab was last switched off.** Backups are taken at
    shutdown on purpose, because the twelve-hourly timer they replaced produced four usable
    backups in seven weeks and took the control plane down once. The price is that a session
    ending in a disaster rather than a shutdown loses everything done in it. ADR-0028.
63. **Every reset leaves behind the state it replaced and nothing removes it.** A restore
    moves the current database to `etcd-old-<timestamp>` and copies the certificate directory
    to `tls-<timestamp>` on the control plane. Each etcd copy is roughly the size of the
    database. They are the only record of what a restore overwrote, so they should outlive
    the restore and not much longer, and nothing prunes them.
64. **The pipeline publishes and nothing deploys.** An image reaches the registry and stops
    there. The step that writes a new tag into a manifest cannot be written until manifests
    exist, and manifests cannot be written until RabbitMQ and MinIO are running in the
    cluster. PostgreSQL has been since 2026-12-31. ADR-0029, ADR-0030.
65. **Nothing has ever pulled the published image.** It is public, which was chosen so the
    cluster would need no credential, but that is an assumption until something with no
    GitHub login successfully pulls it. The honest test is `crictl pull` on a node, because
    that is the exact runtime that will do it for real. ADR-0029.
66. **The published image is public, so the application source is public.** The repository
    stays private, but Python ships as source and anyone holding the address can read
    everything in the image. No credentials are in there and the `.dockerignore` excludes
    anything that could carry one. This is a decision with a cost, not an oversight, and it
    has to be reopened the day this image needs to contain something genuinely secret.
    ADR-0029.
67. **Third party actions are referenced by branch rather than pinned.** The scanner is
    pulled from a moving branch, so what runs in the pipeline can change without this
    repository changing. Pinning actions to a commit is the supply chain argument applied to
    the thing that enforces supply chain policy. ADR-0029.
68. **The tests never touch a database, a broker or a bucket.** They run in seconds on a
    bare runner, which is what makes them worth running on every pull request, and it means
    nothing has ever exercised a real query, a real publish or a real upload. Integration
    tests belong after a deployment exists and are not written.
69. **Only the runtime lock file is checked for drift.** The pipeline recompiles
    `requirements.txt` and fails on a difference, so a forgotten recompile is caught. The
    development tool lock file has no such check, so it can quietly fall out of step with
    the intent file beside it.
70. **Installing an operator costs about double what its pod requests, and the difference
    is invisible.** Measured 2026-12-31: available memory went from 1713 MB to 1067 MB for
    an operator requesting 100 MB and a database requesting 256. On K3s the API server,
    scheduler, controller manager and etcd are one process, so the custom resource
    definitions, the extra objects and the watch traffic all land somewhere that is not a
    pod and does not appear in `kubectl top`. Every capacity estimate in this repository
    built from pod requests alone is wrong in the same direction. ADR-0030.
71. **The database cannot be drained off its node.** CloudNativePG creates a disruption
    budget with `minAvailable: 1`, and at one instance that is zero allowed disruptions:
    the same wedge measured in ADR-0026, arriving by default from somebody else's
    software. Node maintenance currently needs the budget deleted, a second instance
    added, or a drain with eviction disabled, which for a database means killing it.
    ADR-0030.
72. **The operator failed its own startup probe on first install.** Exit 143 after six
    failures of a thirty second budget, because the API server was busy ingesting the
    eleven custom resource definitions the same manifest had just installed. It recovered
    on the second attempt and the upstream manifest was deliberately not patched. On a
    busier node this could flap rather than recover. ADR-0030.
73. **Production RDS is pinned four patch releases behind the pre-production cluster.**
    `engine_version = "18.3"` in `terraform/aws`, against 18.7 running in the lab. Minor
    PostgreSQL releases are bug and security fixes, so production being behind its own
    test environment is the wrong way round, and a pinned minor that nobody revisits is
    how it happens.
74. **Backups of the database do not exist.** Scheduled backups to object storage need the
    Barman Cloud plugin as a separate component with its own memory cost, and MinIO is not
    deployed yet. Until then the only copy of any data in that database is the one volume
    on zp-w-1, on a storage class with no recycle bin. ADR-0030.
75. **Prometheus now collects from anything that publishes a PodMonitor.** The selector was
    widened on 2026-12-31 because the database's own monitor was being silently ignored.
    That fixes the class of problem and removes a deliberate gate, so on a cluster where
    more series is not free, nothing now stops a future component adding load to
    Prometheus without anybody approving it. ADR-0030.
76. **The broker's root filesystem is writable.** Every other container added recently runs
    with a read-only root filesystem. RabbitMQ's image generates configuration into
    `/etc/rabbitmq` on every start, which is why the image leaves that directory
    world-writable, so a read-only root would stop it booting. The fix is writable mounts
    over `/etc/rabbitmq` and `/tmp`, which is worth doing now that the broker is known to
    work. ADR-0031.
77. **Nothing says what to kill last.** The broker and database reservations were cut to what
    they were measured using, which frees reservable space and makes both of them earlier
    candidates for eviction when a node comes under memory pressure, because Kubernetes
    evicts pods using more than they reserved. A broker holding undelivered messages and a
    database with one copy are the two worst things on this cluster to evict. No
    PriorityClass exists to say so. ADR-0032.
78. **Argo CD reporting Synced does not mean the change has happened.** On 2027-01-02 Argo CD
    applied a changed StatefulSet in five seconds, by its own timestamps, and the pod built
    from it was not replaced for twenty-three minutes. The suspected cause is that a
    StatefulSet will not tear down a pod to update it while that pod is unhealthy, and the
    old pod was failing its startup check. That is a suspicion and not a finding. Until it is
    understood, the delay between a fix being delivered and a fix existing is unknown, which
    matters for any incident whose remedy is a push. ADR-0031.
