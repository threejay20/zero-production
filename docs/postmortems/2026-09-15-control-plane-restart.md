# Postmortem: control plane restarted during monitoring install

**Date:** 2026-09-15
**Duration of impact:** approximately 35 seconds of API server unavailability
**Severity:** low in effect, high in what it revealed
**Author:** Justin Johnson
**Status:** resolved, with follow-up actions outstanding

This is the first postmortem in this project. It is written blameless, which means it
describes what the system did and does not look for who to blame. The person who ran
the command is the person writing this, so the distinction is about habit rather than
politics: **if the conclusion is "be more careful", the analysis stopped too early.**

## Summary

Installing the monitoring stack produced a burst of writes to the cluster's database.
The database became slow enough that the control plane missed a deadline for renewing
its leadership record, concluded it was no longer in charge, and shut itself down as
designed. systemd restarted it five seconds later.

The install command was in the middle of a request when this happened and failed with
a network error. **The install itself had almost entirely succeeded**; only Helm's
record of it was left incomplete.

## Impact

The Kubernetes API was unavailable for roughly 35 seconds. No workload stopped:
existing pods carried on running, because they do not depend on the API server once
scheduled. The website stayed up.

Argo CD, cert-manager and the other controllers would have failed their reconciliation
attempts during that window and retried afterwards without intervention.

Nothing was lost. The user-visible effect was one failed command.

## Timeline, all times UTC on 2026-09-15

| Time | Event |
| --- | --- |
| 07:59:33 | `helm install kps kube-prometheus-stack` started |
| 07:59 to 00:00 | Chart creates 10 custom resource definitions and several dozen objects |
| 00:00:23 | etcd logs `apply request took too long: 244ms, expected 100ms`, and a second at 452ms |
| 00:00:23 | `controllermanager.go:413 "leaderelection lost/stopped"` |
| 00:00:23 | `k3s.service: Main process exited, code=exited, status=1/FAILURE` |
| 00:00:23 | systemd records `Consumed 8min 23s CPU time, 1.5G memory peak` |
| 00:00:28 | `k3s.service: Scheduled restart job, restart counter is at 1` |
| 00:00:42 | API server begins startup sequence |
| 00:01:09 | Control plane fully available again |
| 00:01 | Helm reports failure: `wsarecv: An existing connection was forcibly closed` |

## Root cause

Kubernetes control plane components hold a **lease** in etcd asserting that they are
the active instance, and renew it every few seconds. If a renewal misses its deadline,
the component assumes another instance has taken over and **exits immediately**. Two
controllers both believing they are in charge is far more dangerous than one stopping.

The install created a large burst of writes. etcd on zp-cp-1 could not service them
fast enough, as its own logs show. The lease renewal missed its deadline. The
controller manager exited. Because K3s runs the control plane as one process, the whole
thing went with it.

**Contributing factors, in order of significance:**

1. **A single control plane node.** With three, one member losing its lease is a
   non-event: another takes over and nothing is interrupted. With one, it is an
   outage. ADR-0006 recorded this as "a quorum of one" and explicitly warned it was
   not high availability. This is what that warning means in practice.
2. **Memory pressure.** zp-cp-1 had 652 MB available before the install and systemd
   recorded a 1.5 GB peak on a 1967 MB machine. Less memory means less page cache,
   which means slower disk reads, which means slower etcd.
3. **Disk latency.** etcd is unusually sensitive to write latency. Here it is a virtual
   disk file on a laptop SSD shared with Windows and a second virtual machine.
4. **The install's write burst.** Ten custom resource definitions and several dozen
   objects in a few seconds is a heavier load than this cluster normally sees.

**"Leader election lost" almost never means what it says.** In a single-server cluster
there is nobody to lose it to. It is an I/O latency symptom wearing a distributed
systems name, and recognising that is the transferable part of this incident.

## What went well

**The evidence was all there.** systemd recorded the exit code, the restart count and
the memory peak. etcd logged its own latency warnings before failing. The kernel log
correctly showed nothing, which ruled out an out-of-memory kill.

**Recovery was automatic.** systemd restarted K3s without intervention, and every
controller in the cluster reconciled itself afterwards.

**Nothing was lost.** The workload survived, the data survived, and the reinstall
reused the existing volume.

**The diagnosis was driven by evidence rather than by guessing.** Two hypotheses were
raised and both were wrong: a kernel out-of-memory kill, and `systemd-oomd`. Both were
checked and eliminated by looking, in about two minutes each, before the real cause was
found in the systemd journal.

## What went badly

**The capacity model predicted this and was not acted on.** The budget document said
core plus tls plus gitops plus observability comes to 3.40 GB against roughly 2.6 GB of
capacity, and does not fit. The install proceeded anyway, on the reasoning that the
components would fit in remaining headroom. That reasoning was about steady state and
ignored the transient cost of installing.

**Nothing reported the pressure beforehand.** zp-cp-1 had been running close to its
limit for days. There was no alert, no graph, and no threshold, because the monitoring
being installed did not exist yet. The system had been one busy moment from this for
some time and the first notification was the failure itself.

**Helm and the cluster disagreed afterwards.** The install largely succeeded and Helm
recorded `pending-install`, a state in which it refuses to install, upgrade or roll
back. Recovering required an uninstall and a reinstall. **A deployment tool losing
track of a deployment that actually succeeded is its own class of problem**, and it is
worse than a clean failure because the obvious next action is wrong.

## Action items

| # | Action | Status |
| --- | --- | --- |
| 1 | Grow both nodes to 2560 MB | Done 2026-09-15 |
| 2 | Open port 9100 for node-exporter on both nodes | Done 2026-09-15, unrelated defect found by the new monitoring |
| 3 | Add an alert on node memory available, so pressure is visible before it causes a failure | **Done 2026-10-26, six weeks late.** `ZpNodeMemoryLow` at 20% for 15m, `ZpNodeMemoryCritical` at 10% for 5m. Thresholds measured, not invented: normal for this cluster is 29 to 32 percent, and zp-w-1 fell to 18 percent during the install that caused this incident. **It would not have prevented this outage**, which took seconds, but it would have fired on the days beforehand |
| 4 | Add an alert on K3s restart count | **Done 2026-10-26.** `ZpControlPlaneRestarted` and `ZpControlPlaneFlapping`, watching `process_start_time_seconds{job="apiserver"}`, which stays still while the process runs and jumps when it restarts. The first is a warning because starting the lab also makes it jump and the signal cannot tell the difference; the second needs two restarts in an hour, which starting the lab cannot produce, so it interrupts |
| 5 | Record in the budget that the transient cost of installing exceeds the steady-state cost, and check headroom before large installs | Done 2026-09-15 |
| 6 | Host memory is now 1.38 GB against a 1.5 GB rule. Decide between buying memory and shrinking the lab | **Decided 2026-09-15: shrink the lab.** Buying memory is ruled out for the life of the project. Succeeding inside 16 GB is the story this work is meant to tell, and this incident is evidence for that position rather than against it. Superseded by action 8 |
| 7 | Write a runbook for recovering a Helm release stuck in `pending-install` | **Outstanding** |
| 8 | Measure whether the 1.5 GB rule is real before moving anything on account of it. The figure was stated, never derived, and available memory is the wrong thing to watch: what stalls a machine is pages being read back from disk | **Done 2026-09-30, and it overturned the conclusion.** Settled, the host sits at **1.53 GB**, hard page reads at a median of **0.6 per second**, and the paging file unchanged for nineteen consecutive samples. **The rule was never breached.** Both alarming readings, 1.38 GB here and 1.12 GB on 2026-09-30, were taken while the system was still converging. The rule keeps its value of 1.5 GB and now carries a date |
| 9 | Explain why VirtualBox does not appear among the host's ten largest memory consumers despite 5 GB of guest allocation | **Done 2026-09-30.** All eight VirtualBox processes hold 102 MB of working set between them. Guest RAM is allocated and **locked by VirtualBox's kernel driver**, so it is accounted against the kernel rather than against `VBoxHeadless.exe`. The memory is genuinely consumed, proven twice by difference: 5.63 GB available before start against 1.53 GB settled after, and 7.56 GB after `Stop-LabMode`. **Rule added to the budget: never audit host memory by summing process working sets, measure by difference** |

## Closed out 2026-10-26

Every action from this incident is now done. Items 3 and 4 took six weeks, and in the
meantime a second memory incident happened for a different reason, which is written up in
`2026-10-26-grafana-oomkilled.md`.

**That delay is the finding.** The analysis was correct on the day, the actions were the
right ones, and two of them sat unstarted while the cluster ran without the warnings they
describe. **A postmortem with open actions is a record of what you meant to do.**

## Lessons

**A capacity model that says something does not fit is a prediction, not an opinion.**
It was right. The failure arrived in an unexpected shape, as a control plane restart
rather than a pod stuck in `Pending`, which is why the prediction was discounted.

**Steady-state cost and installation cost are different numbers.** Every capacity plan
in this project measures what things use while running. Nothing measured what they cost
while arriving.

**A single control plane node turns a routine event into an outage.** Losing a lease is
normal and handled in a real cluster. Here it is a restart. The difference between
simulated and real high availability is not theoretical and this is what it looks like.

**The monitoring being installed would have predicted the failure it caused.** That is
not irony so much as the ordinary reason people install monitoring after their first
incident rather than before it.
