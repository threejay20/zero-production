# ADR-0016. Checking the site like a visitor, and being told when it breaks

**Status:** Accepted
**Decided:** 2026-09-30
**Related:** ADR-0010 (Traefik and MetalLB), ADR-0011 (private certificate authority), ADR-0014 (sealed secrets), ADR-0015 (metrics)
**See also:** `docs/postmortems/2026-09-15-control-plane-restart.md`

## Context

Everything watching this cluster before today worked by asking each part how it was. Each
part answered honestly about itself.

**That is not enough, and this platform has the proof.** On 7 September the website was
completely unreachable and every component reported itself healthy throughout. Both copies
of the site said "running and ready", and they were telling the truth. Nobody could reach
them, and they were fine.

**White-box** means you can see inside and ask the parts. **Black-box** means you treat the
thing as sealed and use it like a customer. White-box explains **why** something broke;
black-box tells you **that** it broke. White-box alone can be unanimously green during a
total outage.

The readiness probe did not catch it because a probe is the node reaching into the
container directly, and that route stayed open. A real request goes MetalLB, Traefik,
Ingress, Service, pod. That route was severed. **A check tells you the truth about the path
it travels and nothing about any other path**, so adding more white-box checks would not
have helped. Every one would have been green.

## Decision

### The prober

**prometheus-blackbox-exporter**, chart 11.19.1, blackbox_exporter v0.28.0, in the
`monitoring` namespace. It does nothing on its own: Prometheus asks it to make a request,
it makes it, and reports back. That is why it costs 9 MB.

Targets are declared as **`Probe` objects** in `kubernetes/monitoring/probes.yaml`, so they
are delivered by Argo CD and live in git. The alternative is a page of relabelling rules in
Prometheus configuration, which is the approach being retired.

### Two probes, which do not test the same thing

| Probe | What it requests | What it asserts |
| --- | --- | --- |
| `zp-shiftpilot` | `https://shiftpilot.lab` every 60s | HTTP 200, and a valid certificate chain |
| `zp-shiftpilot-redirect` | `http://shiftpilot.lab` every 300s | HTTP 301, without following it |

**The second stays green during an outage, and that is correct.** Traefik produces the
redirect itself without ever contacting the application. Proven 2026-09-30: blocking
traffic to the web pods drove `probe_success` to 0 for the first probe and left the second
at 1.

The same rule as above, now applied to our own new tooling: **the redirect check passes
because it never travels the part of the path that broke.** A dashboard showing only that
check, labelled "is the site up", would lie.

### Name resolution is faked, on purpose

Pods cannot resolve `shiftpilot.lab`. The name lives in `/etc/hosts` on the nodes and the
workstation; CoreDNS returns NXDOMAIN, measured against
`kubernetes.default.svc.cluster.local` as a control.

The pod is given the answer directly with `hostAliases`, which lets the probe use the real
name and so get the correct TLS server name and `Host` header for free.

**The honest limit:** the probe resolves that name only because we told it the answer, so
**it cannot detect a name resolution failure affecting real clients.** The probe now has
the same crutch every other client in this lab has.

### Certificates are validated, not skipped

The probe is given the lab's root certificate through a ConfigMap and validates the full
chain. Skipping validation is one line and would have worked immediately. It would also
have thrown away the ability to detect the failure this setup is most likely to produce:
leaf certificates last 90 days and the root has no rotation plan.

**The certificate is committed to git deliberately.** A certificate authority has two
halves. The private key signs and never leaves the cluster. The certificate is the public
half, can only be used to *check* signatures, and its entire purpose is distribution to
every client that needs to verify. Every public authority publishes its roots openly; if
certificates were secret, TLS could not function.

**The discipline that matters is not refusing to commit it. It is checking which half you
extracted**, because both live in the same Secret one character apart. Every PEM file
declares what it is on its first line, and that line gets read before the file moves.

### Two alert rules

In `kubernetes/monitoring/alert-rules.yaml`, labelled `release: kps` because Prometheus
only loads rule bundles matching its `ruleSelector`, read off the live object rather than
assumed.

| Rule | Condition | Waits |
| --- | --- | --- |
| `ZpSiteDown` | `probe_success == 0` | 2m |
| `ZpSiteProbeMissing` | `absent(probe_success)` | 5m |

**The second rule is the one people forget, and it is why the first is not enough.**
`ZpSiteDown` asks "is this number zero?". If blackbox-exporter dies there is no number at
all, the question has no answer, and the rule never fires. **Silence is indistinguishable
from success.** `absent()` is true precisely when the metric does not exist, so it watches
for the watcher going quiet.

The waiting periods exist because a single failed check can be a pod restarting normally.
Alerting on one failure produces messages that fix themselves, and a fortnight of those
trains a team to ignore the inbox. **The most common way monitoring fails in practice is
not missing an outage, it is crying wolf until nobody looks.**

### Delivery by email

Alertmanager sends over `smtp.gmail.com:587` with `smtp_require_tls: true`, so it refuses
to send rather than falling back to an unencrypted connection.

The password is encrypted with Sealed Secrets, committed, delivered by Argo CD, and read
via `smtp_auth_password_file` from a mounted file, so it appears in no configuration file.
Second real use of ADR-0014's mechanism.

Connectivity was measured before anything was built. Port 587 with STARTTLS works from
inside a pod. Port 465 works from the node and hangs from a pod, **unexplained and recorded
rather than chased**, because 465 is not needed.

### Watchdog is routed to the inbox, not discarded

`Watchdog` is a built-in alert that fires forever by design and has no condition. The
chart's default throws it away. We send it to email once a day instead.

**Because an empty inbox is ambiguous.** It means either nothing is wrong, or alerting is
broken and you will never find out. Watchdog removes the ambiguity: it is supposed to
arrive, so **its absence is the signal**.

Not theoretical. The first alert delivered after email started working was
`AlertmanagerFailedToSendAlerts`, reporting that 47.72% of notifications had failed during
the hour the password was empty. Useful, and it can never be the safety net, because **an
alert saying "I cannot send alerts" can only reach you once you can send alerts.** Had
email never worked, it would have sat firing forever, unread, exactly like the previous
fifteen days.

## Alternatives rejected

| Option | Why not |
| --- | --- |
| Skip certificate validation on the probe | One line and works immediately. Throws away detection of the failure this setup is most likely to produce |
| Probe only the HTTPS endpoint | Would have been correct, and the redirect probe was added anyway because it demonstrates what a probe does and does not cover |
| More white-box checks instead | Every one would have been green on 7 September. The problem was the path, not the components |
| Discard Watchdog, as the chart does | Leaves an empty inbox ambiguous between "nothing wrong" and "alerting is broken" |
| Alert on a single failed check | Produces messages that fix themselves, which is how an inbox becomes ignored |

## Consequences

**The acceptance test passed.** Applying the deny-all NetworkPolicy from `fault-01` drove
`probe_success` to 0 while `kubectl get pods` still reported `1/1 Running` and `Ready` for
both copies. Two monitoring systems looking at the same cluster, one of them wrong, and now
the right one exists.

**Fifteen days of wasted work stopped being wasted.** Thirty rule bundles had been
evaluating correctly since 2026-09-15 and every result was discarded. **The gap was never
the rules. It was that nobody had given Alertmanager anywhere to send.**

**The probe shares fate with the thing it watches.** It runs inside the cluster, so if the
cluster dies the probe dies with it and reports nothing, and silence is not evidence of
health. **A monitor that shares a failure domain with its target cannot report the failure
that matters most.** The honest description is *in-cluster path probing*, not *black-box
monitoring*, in the same way that two virtual machines on one laptop are not high
availability.

**It cannot detect a name resolution failure for real clients**, because of `hostAliases`.

**Email is the only channel**, depending on the internet working and on Gmail accepting the
login. There is no second route, and there is one Alertmanager, which is the same shape of
single point of failure as the single Traefik replica.

**One email a day forever** is the price of the Watchdog dead man's switch, and a real
cost: a sender that mails you daily with nothing wrong is a sender you eventually stop
opening.

**Nothing yet alerts on node memory**, which is action 3 of the 2026-09-15 postmortem and
remains outstanding.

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

## Two failures worth recording

**Helm merges some settings and replaces others.** Settings written as name-and-value pairs
are merged with the chart's defaults, so entries you did not mention survive. Settings
written as lists are replaced outright.

The first Alertmanager configuration set `route` (merged, so a hidden chart sub-route
sending Watchdog to a receiver called `null` survived) and `receivers` (replaced, so the
`null` receiver ceased to exist). The result referenced a receiver that no longer existed
and the Operator rejected it. **`helm upgrade` reported `STATUS: deployed` both times**,
which means "I applied what I understood", not "I did what you meant".

**The Operator refusing it was the system working.** It validated the configuration, found
the contradiction, rejected the whole thing, and left the previous working configuration
running rather than leaving the cluster with no alerting at all.

**A secret can exist and contain nothing.** The first sealed password encrypted an empty
string, because the value was typed at the wrong prompt. `kubectl get secret` showed
`DATA 1`, which only means one key exists and says nothing about whether it has a value.
Nothing warned until Alertmanager tried to log in. The fix is a one second check before
sealing anything: confirm the length of the value.

## How this maps to the production architecture

**Route 53 health checks** and **CloudWatch Synthetics** run from Amazon's own network,
outside the account and outside the failure domain. That is a genuinely external probe,
and genuinely external precisely because it cannot be taken out by the thing it is
watching. It removes the largest limitation accepted here.

**Amazon SES** or **SNS** replaces Gmail, with a delivery path that is part of the platform
rather than a personal account and an app password. **Secrets Manager** replaces Sealed
Secrets, with rotation built in.

**The `hostAliases` crutch disappears entirely**, because a real domain in Route 53
resolves for everyone.

## Revisit when

A DNS server exists for the lab, at which point `hostAliases` comes out and the probe
starts testing name resolution like a real client.

There is more than one site to probe, which is a line in the target list rather than a
redesign.

Alert fatigue appears, at which point the daily Watchdog email is the first thing to
reconsider, and the honest alternative is an external service that watches for its absence
instead.

Node memory alerting is added, postmortem action 3, the last open item from the 2026-09-15
incident.
