# ADR-0016. Checking the site like a visitor, and being told when it breaks

**Status:** Accepted
**Decided:** 2026-09-30
**Related:** ADR-0010 (Traefik and MetalLB), ADR-0011 (private certificate authority), ADR-0014 (sealed secrets), ADR-0015 (metrics)
**See also:** `docs/postmortems/2026-09-15-control-plane-restart.md`

## In plain language

Until today, everything watching this cluster worked by asking each part how it was
feeling. Each part answered honestly about itself.

That is not enough, and this project has the proof. On 7 September the website was
completely unreachable for everyone, and every single component reported itself healthy
the whole time. Both copies of the site said "I am running and ready", and they were
telling the truth. Nobody could reach them, but they were fine.

This decision adds two things.

**A visitor.** A small service that loads `https://shiftpilot.lab` once a minute, the
same way a browser does, and records whether it worked.

**A way to be told.** Alerts now arrive by email. Before today the cluster had hundreds
of rules quietly checking things and nowhere to send any of the answers.

## Context

### Two kinds of watching

**White-box** means you can see inside the thing, so you ask its parts how they are.
Everything installed before today was this.

**Black-box** means you treat the thing as sealed and simply use it like a customer.

You need both. White-box explains **why** something broke. Black-box tells you **that**
it broke. White-box alone can be unanimously green during a total outage, which is not a
theory here, it is a thing that happened.

### Why the existing health checks did not catch it

A readiness probe is the node reaching into the container directly. That route stayed
open on 7 September, so the probe answered truthfully: the container responds when the
node knocks.

A real request goes MetalLB, then Traefik, then the Ingress, then the Service, then the
pod. That route was severed.

**A check tells you the truth about the path it travels, and nothing about any other
path.** Adding more white-box checks would not have helped. Every one would have been
green.

## Decision

### The prober

Install **prometheus-blackbox-exporter**, chart 11.19.1, blackbox_exporter v0.28.0, into
the `monitoring` namespace. Values in `helm/prometheus-blackbox-exporter/values.yaml`.

It does nothing on its own. Prometheus asks it to make a request, it makes it, and
reports back. That is why it costs 9 MB.

Targets are declared as **`Probe` objects** in `kubernetes/monitoring/probes.yaml`, so
they are delivered by Argo CD and live in git. The alternative is a page of relabelling
rules in Prometheus configuration, which is a skill being retired.

### Two probes, and they do not test the same thing

| Probe | What it requests | What it asserts |
| --- | --- | --- |
| `zp-shiftpilot` | `https://shiftpilot.lab` every 60s | HTTP 200, and a valid certificate chain |
| `zp-shiftpilot-redirect` | `http://shiftpilot.lab` every 300s | HTTP 301, without following it |

**The second one stays green during an outage, and that is correct.** Traefik produces
the redirect itself without ever contacting the application. Proven on 2026-09-30:
blocking traffic to the web pods drove `probe_success` to 0 for the first probe and left
the second at 1.

That is a demonstration of the same rule as above, applied to our own new tooling: **the
redirect check passes because it never travels the part of the path that broke.** A
dashboard showing only that check, labelled "is the site up", would lie.

### Name resolution is faked, on purpose

Pods cannot resolve `shiftpilot.lab`. The name lives in `/etc/hosts` on the nodes and on
the workstation; CoreDNS returns NXDOMAIN for it, measured 2026-09-30 against
`kubernetes.default.svc.cluster.local` as a control.

So the pod is given the answer directly, with `hostAliases`. That lets the probe use the
real name, which means correct TLS server name and correct `Host` header for free.

**The honest limit:** the probe resolves that name only because we told it the answer, so
**it cannot detect a name resolution failure affecting real clients.** The probe now has
exactly the same crutch every other client in this lab has, which is gap 6.

### Certificates are validated, not skipped

The probe is given the lab's root certificate through a ConfigMap
(`kubernetes/monitoring/zp-lab-ca-configmap.yaml`) and validates the full chain.

Skipping validation is one line and would have worked immediately. It would also have
thrown away the ability to detect the failure this setup is most likely to produce: leaf
certificates last 90 days and the root has no rotation plan, which is gap 12.

**The certificate is committed to git deliberately.** A certificate authority has two
halves. The private key signs, and never leaves the cluster. The certificate is the
public half, it can only be used to *check* signatures, and its entire purpose is to be
distributed to every client that needs to verify. The same file is installed in the
Windows trust store on the workstation. Every public authority publishes its roots
openly; if certificates were secret, TLS could not function.

The discipline that matters is not refusing to commit it. It is **checking which half you
extracted**, because both live in the same Secret one character apart. Every PEM file
declares what it is on its first line, and that line gets read before the file moves.

### Two alert rules of our own

In `kubernetes/monitoring/alert-rules.yaml`, labelled `release: kps` because Prometheus
only loads rule bundles matching its `ruleSelector`, read off the live object rather than
assumed.

| Rule | Condition | Waits |
| --- | --- | --- |
| `ZpSiteDown` | `probe_success == 0` | 2m |
| `ZpSiteProbeMissing` | `absent(probe_success)` | 5m |

**The second rule is the one people forget, and it is why the first is not enough.**

`ZpSiteDown` asks "is this number zero?". If blackbox-exporter dies there is no number at
all, the question has no answer, and the rule never fires. Silence is indistinguishable
from success.

`absent()` is true precisely when the metric does not exist, so it watches for the
watcher going quiet.

The waiting periods exist because a single failed check can be a pod restarting normally.
Alerting on one failure produces messages that fix themselves, and a fortnight of those
teaches a team to ignore the inbox. **The most common way monitoring fails in practice is
not missing an outage, it is crying wolf until nobody looks.**

### Delivery by email

Alertmanager sends to Gmail over `smtp.gmail.com:587`, with `smtp_require_tls: true` so
it refuses to send rather than falling back to an unencrypted connection.

The password is a Google app password, encrypted with Sealed Secrets, committed, and
delivered by Argo CD. Alertmanager reads it via `smtp_auth_password_file` from a mounted
file, so the password appears nowhere in any configuration file. This is the second real
use of ADR-0014's mechanism.

Connectivity was measured before anything was built. Port 587 with STARTTLS works from
inside a pod. Port 465 works from the node and hangs from a pod, which is **unexplained
and recorded rather than chased**, because 465 is not needed.

### Watchdog is routed to the inbox, not discarded

`Watchdog` is a built-in alert that fires forever by design and has no condition. The
chart's default throws it away.

We send it to email instead, once a day.

**Because an empty inbox is ambiguous.** It means either nothing is wrong, or alerting is
broken and you will never find out. Watchdog removes that ambiguity: it is supposed to
arrive, so **its absence is the signal**.

This is not theoretical. The first alert delivered after email started working was
`AlertmanagerFailedToSendAlerts`, reporting that 47.72% of notifications had failed
during the hour the password was empty. Useful, and it can never be the safety net,
because **an alert saying "I cannot send alerts" can only reach you once you can send
alerts.** Had email never worked at all, that alert would have sat firing forever, unread,
exactly like the previous fifteen days.

## Consequences

### Positive

**The acceptance test passed.** Applying the deny-all NetworkPolicy from `fault-01` drove
`probe_success` to 0 while `kubectl get pods` still reported `1/1 Running` and `Ready` for
both copies. Two monitoring systems looking at the same cluster, one of them wrong, and
now the right one exists.

**Fifteen days of wasted work stopped being wasted.** Thirty rule bundles had been
evaluating correctly since 2026-09-15 and every result was discarded. The gap was never
the rules. It was that nobody had given Alertmanager anywhere to send.

**Cost was nine megabytes**, against an estimate of twenty.

**The certificate is genuinely verified**, so an expired or replaced certificate shows up
as a probe failure rather than being silently accepted.

### Negative

**The probe shares fate with the thing it watches.** It runs inside the cluster. If the
cluster dies, the probe dies with it and reports nothing, and silence is not evidence of
health. **A monitor that shares a failure domain with its target cannot report the failure
that matters most.** This is why the honest description is *in-cluster path probing*, not
*black-box monitoring*, in the same way that two virtual machines on one laptop are not
high availability.

**It cannot detect a name resolution failure for real clients**, as described above.

**Email is the only channel**, and it depends on the internet working and on Gmail
accepting the login. There is no second route.

**There is one Alertmanager.** The notifier is a single point of failure, which is the
same shape as the single Traefik replica in gap 4.

**One email a day forever.** That is the price of the Watchdog dead man's switch and it
is a real cost: a sender that mails you daily with nothing wrong is a sender you
eventually stop opening.

**Nothing yet alerts on node memory**, which is action 3 of the 2026-09-15 postmortem and
remains outstanding.

### Measured cost, 2026-09-30

| Component | Measured 2026-09-15 | Measured 2026-09-30 | Note |
| --- | --- | --- | --- |
| Prometheus | 356 MB | **437 MB** | Grew as stored data accumulated. A metrics database costs more the longer it runs |
| Grafana | 381 MB | 391 MB | |
| Alertmanager | 37 MB | 38 MB | |
| Operator | 20 MB | 30 MB | |
| kube-state-metrics | 59 MB | 28 MB | Halved, unexplained |
| node-exporter, per node | 17 and 15 MB | 14 and 15 MB | |
| **blackbox-exporter** | not installed | **9 MB** | Estimated 20 MB |
| **Total** | ~885 MB | **~962 MB** | |

## Two things that cost time, worth keeping

**Helm merges some settings and replaces others.** Settings written as name-and-value
pairs are merged with the chart's defaults, and the chart's entries you did not mention
survive. Settings written as lists are replaced outright.

Our first Alertmanager configuration set `route` (merged, so a hidden chart sub-route
sending Watchdog to a receiver called `null` survived) and `receivers` (replaced, so the
`null` receiver ceased to exist). The result referenced a receiver that no longer existed
and the Operator rejected it.

**`helm upgrade` reported `STATUS: deployed` both times.** That means "I applied what I
understood", not "I did what you meant".

**The Operator refusing it was the system working.** It validated the configuration,
found the contradiction, rejected the whole thing, and left the previous working
configuration running rather than leaving the cluster with no alerting at all.

**A secret can exist and contain nothing.** The first sealed password encrypted an empty
string, because the value was typed at the wrong prompt. `kubectl get secret` showed
`DATA 1`, which only means one key exists and says nothing about whether it has a value.
Nothing warned about it until Alertmanager tried to log in and had nothing to send.

The fix is a one second check before sealing anything: confirm the length of the value.

## How this changes on AWS

**Route 53 health checks** and **CloudWatch Synthetics** run from Amazon's own network,
outside the account and outside the failure domain. That is a genuinely external probe,
and it is genuinely external precisely because it cannot be taken out by the thing it is
watching. It removes the largest limitation accepted here.

**Amazon SES** or **SNS** replaces Gmail, with a delivery path that is part of the
platform rather than a personal account and an app password.

**Secrets Manager** replaces Sealed Secrets, with rotation built in.

**The `hostAliases` crutch disappears entirely**, because a real domain in Route 53
resolves for everyone, which also closes gap 6 and gap 11 at the same time.

## Revisit when

1. **A DNS server exists for the lab**, at which point `hostAliases` comes out and the
   probe starts testing name resolution like a real client.
2. **There is more than one site to probe**, which is a line in the target list rather
   than a redesign.
3. **Alert fatigue appears**, at which point the daily Watchdog email is the first thing
   to reconsider, and the honest alternative is an external service that watches for its
   absence instead.
4. **Node memory alerting is added**, postmortem action 3, which is the last open item
   from the 2026-09-15 incident.
