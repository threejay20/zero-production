# Postmortem: Grafana killed repeatedly by a limit we set ourselves

**Date:** 2026-10-26
**Duration of impact:** roughly 70 minutes of Grafana being unusable, in a repeating 9 minute cycle
**Severity:** low in effect, high in what it revealed about detection
**Author:** Justin Johnson
**Status:** resolved, with follow-up actions outstanding

Written blameless, the same as the September one. The person who wrote the bad
number is the person writing this. **If the conclusion is "be more careful", the
analysis stopped too early.**

## Summary

Grafana was killed by the operating system for using more memory than its own
configured ceiling allowed. It restarted, served pages for about nine minutes,
crossed the ceiling again, and was killed again. Five times.

The ceiling was **256Mi**. Grafana had been measured at **381Mi** six weeks
earlier, and the measurement and the ceiling were written into the same file on
the same day. Nobody reconciled them.

**This was never the machine running short of memory.** zp-w-1 had roughly
650 MB spare throughout.

## Impact

`https://grafana.shiftpilot.lab` returned Traefik's `no available server`,
meaning the route existed and nothing was behind it. No dashboards, no metrics
browsing, no alert viewing.

Nothing else was affected. Prometheus kept collecting, Alertmanager kept
sending, the website kept serving. Losing Grafana loses the ability to look at
things, not the things themselves.

## Timeline, local time 2026-10-26

| Time | Event |
| --- | --- |
| 07:52 | Lab started after two weeks off. All pods restart |
| 07:53 | Grafana starts |
| ~07:55 | Operator logs in to Grafana for the first time and begins browsing |
| 08:02 | Grafana `OOMKilled`, exit code 137, after 9 minutes |
| 08:02 to ~08:50 | Cycle repeats. Restart count reaches 5 |
| ~08:50 | A packaged alert about the pod restarting arrives by email, correctly marked routine, and files itself into the `ZP Lab` folder |
| ~08:55 | Operator opens the browser, sees `no available server`, and starts looking |
| 08:58 | `kubectl describe pod` shows `Last State: Terminated, Reason: OOMKilled` |
| 09:05 | `helm upgrade` fails: the Helm repository cache in `%TEMP%` has been deleted by Windows |
| 09:06 | `helm repo update`, then upgrade succeeds |
| 09:10 | New pod, restart count back to zero, limits confirmed on all three containers |
| ~09:25 | Stable under real use. Resolved |

## Root cause

A **limit** is a ceiling written into configuration. When a container crosses
it, Linux kills that container immediately, regardless of how much memory the
machine has free. Exit code 137 is 128 plus signal 9, the kill that cannot be
refused.

Grafana's limit was set to 256Mi in `helm/kube-prometheus-stack/values.yaml`.
The same project measured Grafana at 381Mi on 2026-09-15 and recorded it in
ADR-0015 as "the worst estimate in the project so far", three times its 128MB
estimate. **The corrected measurement was written down and the limit was not
changed to match.**

**Contributing factors, in order of significance:**

1. **The limit contradicted a measurement in the same repository for six
   weeks.** Not an unknown. A known number that was never carried across.
2. **Nobody used the interface.** Idle Grafana stays under 256Mi. Browsing
   dashboards does not. The configuration survived six weeks of not being
   exercised and failed within nine minutes of being used. **Idle is not a
   test.**
3. **The two sidecar containers declared no resources at all.** Grafana's pod
   told the scheduler it needed 96Mi while using around 350Mi, so one pod was
   hiding roughly 256MB from scheduling decisions. The same figure ADR-0012
   found across seven containers in September, in a file written afterwards.
4. **A fresh start after two weeks off.** Everything restarted at once, which is
   when memory is least predictable.

## Detection, which is the real finding

**The monitoring caught it. Nobody saw.**

A packaged rule noticed the pod restarting repeatedly and sent an email. That
alert was correct, it was marked `warning` rather than `critical`, and the
routing built on 2026-09-30 duly filed it in the `ZP Lab` folder rather than the
inbox.

That severity judgement was right and is not being changed. A tool one person
uses being down is a job for the morning, not a reason to interrupt anyone.

**The failure was that nothing was watching Grafana the way the website is
watched**, and that the quiet folder had no habit attached to it.

Two gaps, both worth more than the crash:

**No probe for Grafana.** The alert that fired said "a pod is restarting", which
is a symptom. What anyone cared about was "I cannot open Grafana", and no check
in the cluster asked that about anything except `shiftpilot.lab`. One service
watched like a visitor, one not, and the unwatched one is the one that broke.
Precisely the shape of the 7 September outage, on a different service.

**A folder nobody opens is a bin with extra steps.** The routing worked. The
habit did not exist. **Correct delivery to a place nobody looks is still a
miss**, and it is the most common way monitoring fails in real organisations:
not missing the event, but filing it perfectly where no human will go.

## What went well

**The diagnosis was fast and evidence-led.** From "the page is broken" to
`Reason: OOMKilled` took about three minutes, by reading `kubectl describe` and
believing it.

**The right distinction was made immediately.** `OOMKilled` is routinely
misread as the machine running out of memory. The node was checked, found to
have 650MB spare, and the conclusion was correctly "our ceiling is too low"
rather than "buy memory". Those are opposite problems with opposite fixes.

**The fix was verified rather than assumed.** The new limits were read back off
all three containers before anything was called fixed, which also confirmed the
sidecar settings had landed under a key the chart actually uses.

**The alerting did its job.** The rule existed, fired, and delivered. That is
the first time this platform reported a failure nobody had staged.

## What went badly

**A measurement and a contradicting limit sat in one file for six weeks.** The
project's own rule says an estimate is replaced with a measurement the first time
a component runs. The measurement was taken, recorded in an ADR, and never
carried into the configuration beside it.

**The undocumented rebuild prerequisite bit during the incident.** `helm upgrade`
failed because Windows had deleted the Helm repository cache from `%TEMP%`. This
exact problem was found and written down on 2026-09-30 as belonging in the
rebuild runbook, and the runbook was not written. It cost a minute here. During
a real rebuild it would cost considerably more.

**Detection came from a human opening a browser.** Everything else worked.

**The first fix repeated the mistake it was fixing.** The limit was raised to 512Mi,
sized from a pod total of 421Mi measured at rest. Under actual use the grafana container
alone reached **496Mi within the hour**, 97% of the supposedly generous new ceiling. This
postmortem already listed "idle is not a test" among its lessons when that sizing was
done.

It was caught by the limits sweep that this incident prompted, not by anything noticing.
Corrected the same day to a 448Mi request and a 1Gi limit, sized from observed use.

Two smaller things fell out of the same sweep. The sidecar requests were set to 48Mi and
measured at 71 and 73, understated by half. And the sweep disproved its own hypothesis:
Argo CD was predicted to be the next likely problem, on the grounds that it has an
interface that gets used and had only ever been measured at rest. It is at 29% of its
limit and entirely fine.

## Action items

| # | Action | Status |
| --- | --- | --- |
| 1 | Raise Grafana's limit and request | **Done twice 2026-10-26.** First to 256Mi/512Mi, sized from an idle reading, which put it at 97% under use within the hour. Then to 448Mi/1Gi, sized from observed use |
| 2 | Declare resources for the two Grafana sidecars, which had none | **Done twice 2026-10-26.** 48Mi/128Mi guessed, then 80Mi/192Mi after measuring 71 and 73 |
| 3 | Add a probe for Grafana, targeting `/api/health` rather than the front page, which answers 302 | Done 2026-10-26 |
| 4 | Add alert rules for Grafana being unreachable and for its check going silent, both `warning` | Done 2026-10-26 |
| 5 | Put currently-firing alerts at the top of the platform health dashboard, so the quiet folder is not the only route | Done 2026-10-26 |
| 6 | **Check every other limit in the repository against measured usage.** Grafana may not be the only one | **Done 2026-10-26.** Grafana at 97%, sidecar requests understated by half, everything else under 30% of its ceiling. The two kube-system components with no limit are deliberate, per ADR-0012 |
| 9 | **Decide whether Grafana is leaking.** It started at 303Mi and reached 496Mi after browsing, without coming back down | **Done 2026-10-26. Not a leak.** 303Mi at start, 319Mi after forty idle minutes. 16Mi of drift in forty minutes is ordinary. The climb to 496Mi was browsing, and the sizing is right |
| 10 | **Alert on a container approaching its own limit.** This incident had no such alert, which is why nothing warned before the kill | **Done 2026-10-26.** Two rules added, warning at 75% and critical at 90%, measured against a cluster whose busiest container sits at 47%. Note they cannot see containers with no limit at all, which is two kube-system components left unlimited on purpose per ADR-0012 |
| 7 | Write the rebuild runbook, including `helm repo add` and `helm repo update` as prerequisites | **Outstanding.** Gap 16, now with a worked example |
| 8 | Decide what actually makes the `ZP Lab` folder get opened, or accept that routine alerts are read after the fact | **Outstanding** |

## Lessons

**`OOMKilled` means your ceiling, not the machine's floor.** It is read the
wrong way round constantly, and reading it wrong sends people to buy memory they
do not need. Check the node before concluding anything.

**A measurement and a limit in the same file must be reconciled the moment the
measurement is taken.** Recording the right number in a document while leaving
the wrong number in the configuration is worse than not measuring, because it
creates the appearance of diligence.

**Idle is not a test.** A configuration that survives six weeks of nothing
happening has proved nothing. The first real use is the first test.

**Requests that understate reality hide capacity from the scheduler.** 96Mi
declared against 350Mi used is not a rounding error, it is a quarter of a gigabyte
that Kubernetes cannot see when deciding where things fit.

**Correct delivery to a place nobody looks is still a miss.** The alerting did
not fail. The habit around it did not exist. Fixing that is not a matter of
making alerts louder, which is how inboxes get ignored, but of putting what is
wrong somewhere a person already goes.

**Writing a lesson down does not install it.** This document listed "idle is not
a test" among its lessons, and the fix written alongside it was sized from an
idle reading, within the hour, by the person writing the lesson. The sweep
caught it; nothing else would have. **A lesson only takes effect at the point
where a number is chosen**, which means the useful output of a postmortem is a
check somebody runs, not a sentence somebody agrees with.

**A ceiling should be sized from the peak you have seen, not the average.** Both
wrong numbers were defensible against the reading in front of them. Neither
reading was taken while the thing was working hard.
