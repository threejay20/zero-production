# Master progress tracker

Legend: `[ ]` not started, `[~]` in progress, `[x]` complete and demonstrated.
A box is only ticked when I have **demonstrated** the skill, not when I have read about it.

Last updated: 2026-09-07, end of Sprint 1.

## STARTUP
```
[x] Business requirements
[x] Technical requirements
[x] Non-functional requirements
[~] Architecture                     homelab measured and corrected, AWS reference still high level
[x] Technology decisions             selected, justified, ADR-0005 to ADR-0009 written
[x] Documentation strategy
[ ] Environment strategy             ADR-0003
[~] Naming conventions               in use since the first node, ADR-0004 unwritten
[ ] Tagging strategy                 ADR-0004
[x] Git strategy
[x] Repository strategy
[~] Architecture Decision Records    0001 in charter, 0005 to 0009 written, 0002 to 0004 outstanding
```

## HOMELAB
```
[x] Machine ground truth verified    A0-01 Part A complete
[~] Linux                            install, netplan, LVM extend, swap removal, systemd, journalctl
[x] Virtualization                   VMs, clones, snapshots, raw VT-x diagnosis and fix
[~] Networking                       two adapters, static host-only, no name resolution between nodes
[ ] Docker                           containerd runs under K3s, never driven directly
[~] Storage                          LVM done, no PersistentVolumes yet
[~] DNS                              CoreDNS resolution demonstrated, no external DNS
[ ] TLS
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
[x] ReplicaSets               [ ] StatefulSets           [ ] DaemonSets
[ ] Jobs                      [x] Services               [~] DNS
[~] CNI                       [ ] Ingress                [x] NetworkPolicies
[ ] Storage                   [ ] PersistentVolumes      [ ] PersistentVolumeClaims
[ ] CSI                       [ ] ConfigMaps             [ ] Secrets
[ ] RBAC                      [ ] ServiceAccounts        [ ] Pod security
[ ] Helm                      [ ] GitOps                 [ ] Argo CD
[ ] Monitoring                [ ] Logging                [ ] Tracing
[ ] HPA                       [ ] Scaling                [~] HA concepts
[~] Troubleshooting           [ ] Disaster recovery      [ ] Security
```

## CI/CD
```
[ ] CI                        [ ] CD                     [ ] GitHub Actions
[ ] Container registry        [ ] Image scanning         [ ] GitOps deployment
[~] Rollbacks
```

## SECURITY
```
[ ] IAM                       [ ] RBAC                   [ ] Secrets
[ ] TLS                       [~] Network security       [ ] SAST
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

## Corrections made

| Date | Correction |
| --- | --- |
| 2026-09-04 | `docs/runbooks/node-build.md` was missing `Unattended-Upgrade::Remove-New-Unused-Dependencies`, found by verifying the document against the live nodes |
| 2026-09-07 | `docs/runbooks/node-build.md` referenced ADR-0007 and ADR-0008 before either existed. Both now written |
| 2026-09-07 | The resource budget assumed three nodes and 4.85 GB of workload capacity. The lab has two nodes and a measured 2.19 GB. The core profile was trimmed from 2.43 GB to 1.07 GB and MetalLB was added, having been omitted when servicelb was disabled |

## Current position

**Sprint 1 complete. Phase 2, cluster foundations.**

Running: a two-node K3s v1.36.4+k3s1 cluster on zp-cp-1 (192.168.56.11) and
zp-w-1 (192.168.56.12), with embedded etcd, Traefik and servicelb disabled, and a
two-replica nginx Deployment behind a ClusterIP Service.

Two runbooks written and verified section by section against the live nodes, though
neither has been executed start to finish on a blank machine. Two chaos faults
committed, both run end to end and both proven idempotent.

**Next:** MetalLB and ingress-nginx, so that `type: LoadBalancer` stops sitting
`<pending>` and traffic can reach the cluster from the host.

**Known gaps, carried forward:**

1. Nodes cannot resolve each other by name. ADR-0007 follow-up.
2. ADR-0001 lives inside `docs/00-charter/roadmap-and-repo.md` rather than in
   `docs/decisions/`. ADR-0002 was promised in prose and never written.
3. ADR-0003 and ADR-0004 outstanding, which blocks environment strategy, naming and
   tagging.
4. `lab-mode.ps1` has never been measured. The host has less free memory than the VMs
   are allocated.
5. The `base-hardened` snapshot was taken from a running VM and should be retaken from
   a cleanly powered-off one before zp-w-2 is cloned.
