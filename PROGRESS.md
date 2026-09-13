# Master progress tracker

Legend: `[ ]` not started, `[~]` in progress, `[x]` complete and demonstrated.
A box is only ticked when I have **demonstrated** the skill, not when I have read about it.

Last updated: 2026-09-13, end of Sprint 6.

## STARTUP
```
[x] Business requirements
[x] Technical requirements
[x] Non-functional requirements
[~] Architecture                     homelab measured and corrected, AWS reference still high level
[x] Technology decisions             selected, justified, ADR-0005 to ADR-0014 written
[x] Documentation strategy
[ ] Environment strategy             ADR-0003
[~] Naming conventions               in use since the first node, ADR-0004 unwritten
[ ] Tagging strategy                 ADR-0004
[x] Git strategy
[x] Repository strategy
[~] Architecture Decision Records    0001 in charter, 0005 to 0014 written, 0002 to 0004 outstanding
                                     0010 supersedes the ingress decision in 0006
```

## HOMELAB
```
[x] Machine ground truth verified    A0-01 Part A complete
[~] Linux                            install, netplan, LVM extend, swap removal, systemd, journalctl
[x] Virtualization                   VMs, clones, snapshots, raw VT-x diagnosis and fix
[x] Networking                       two adapters, static host-only, node name resolution, MetalLB layer 2
[ ] Docker                           containerd runs under K3s, never driven directly
[~] Storage                          LVM done, no PersistentVolumes yet
[~] DNS                              CoreDNS in cluster, /etc/hosts between nodes, no DNS server for clients
[x] TLS                              private CA, cert-manager, valid chain in the browser, HTTP redirected
[x] Firewall                         ufw on both nodes, cluster ports, forward policy verified
[x] SSH                              keys, agent, hardening, publickey-only proven
[ ] Backups
```

## TERRAFORM
```
[ ] Providers      [ ] Resources     [ ] Variables    [ ] Outputs
[ ] Modules        [ ] State         [ ] Secrets      [ ] Environments
[ ] Drift          [ ] Import        [ ] Refactoring
```

## KUBERNETES
```
[~] Fundamentals              [~] Architecture           [~] Control plane
[x] Worker nodes              [x] Pods                   [x] Deployments
[x] ReplicaSets               [ ] StatefulSets           [x] DaemonSets
[ ] Jobs                      [x] Services               [~] DNS
[~] CNI                       [x] Ingress                [x] NetworkPolicies
[ ] Storage                   [ ] PersistentVolumes      [ ] PersistentVolumeClaims
[ ] CSI                       [ ] ConfigMaps             [x] Secrets
[ ] RBAC                      [ ] ServiceAccounts        [~] Pod security
[x] Helm                      [x] GitOps                 [x] Argo CD
[ ] Monitoring                [ ] Logging                [ ] Tracing
[ ] HPA                       [ ] Scaling                [~] HA concepts
[~] Troubleshooting           [ ] Disaster recovery      [ ] Security
```

## CI/CD
```
[ ] CI                        [ ] CD                     [ ] GitHub Actions
[ ] Container registry        [ ] Image scanning         [x] GitOps deployment
[~] Rollbacks
```

## SECURITY
```
[ ] IAM                       [ ] RBAC                   [x] Secrets
[x] TLS                       [~] Network security       [ ] SAST
[ ] DAST                      [ ] Dependency scanning    [ ] Container scanning
[ ] IaC scanning              [ ] Kubernetes security
```

## OBSERVABILITY
```
[ ] Prometheus                [ ] Grafana                [ ] Loki
[ ] Alertmanager              [ ] OpenTelemetry          [ ] Tempo
[ ] Dashboards                [ ] Alerts
```

## OPERATIONS
```
[ ] Backups                   [ ] Disaster recovery      [ ] RPO
[ ] RTO                       [ ] Incident response      [ ] Postmortems
[~] Runbooks                  [ ] Cost optimization      [~] Capacity planning
```

## CAREER
```
[ ] AWS interviews            [ ] Kubernetes interviews  [ ] Terraform interviews
[ ] Linux interviews          [ ] System design          [ ] Incident interviews
[ ] Architecture interviews   [ ] Behavioral interviews  [ ] Portfolio completed
```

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

## Current position

**Sprint 3 complete. Phase 2, cluster foundations.**

Running: a two-node K3s v1.36.4+k3s1 cluster on zp-cp-1 (192.168.56.11) and
zp-w-1 (192.168.56.12), both allocated 2048 MB, with embedded etcd and servicelb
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

**Next:** observability, which fits in the measured headroom and is the largest
remaining gap in operating this cluster. There is currently no way to know the cluster
is unwell except by looking at it.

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
14. Only the `kubernetes` folder is managed by Argo CD. Traefik, cert-manager, MetalLB
    and Argo CD itself were installed with Helm by hand. Their settings are in git;
    their installation is not. This is partial GitOps and should be described that way.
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
