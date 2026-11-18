# ADR-0013. GitOps with Argo CD

**Status:** Accepted
**Decided:** 2026-09-13
**Related:** ADR-0009 (resource requests), ADR-0010 (ingress), ADR-0011 (certificates), ADR-0012 (LimitRange)

## Context

On 2026-09-07 a Deployment was patched by hand, and the correct manifest was then applied
from this repository. `kubectl apply` reported success and changed nothing, because the
patched field had never been in anything applied and so was not apply's to remove. **The
repository said one thing, the cluster did another, and every tool involved reported
success.**

That is configuration drift. It is the normal condition of any cluster people type commands
at, and it is how two environments built from the same files end up behaving differently
with nobody able to say why.

What is needed is a mechanism that continuously compares intent against reality, rather
than a discipline that asks people to be careful.

## Decision

**Argo CD**, chart 10.9.0, application v3.5.2, via Helm, values in
`helm/argocd/values.yaml`. Resources declared per ADR-0009 on all four components.

### What was disabled, and why

| Component | Setting | Reason |
| --- | --- | --- |
| Dex | `dex.enabled: false` | Single sign-on. There is one user |
| Notifications controller | `notifications.enabled: false` | Nothing to send alerts to yet |
| ApplicationSet controller | `applicationSet.replicas: 0` | Generates Applications across many clusters; there is one. **Chart 10.9.0 removed `applicationSet.enabled`, so scaling to zero is the only way not to run it.** A workaround, not a setting, and it will break silently if a future chart changes how replicas are handled |

Argo CD's web server runs plain HTTP with Traefik terminating TLS in front of it.
Terminating twice would mean a second certificate to manage for no benefit.

### How it reads the repository

The repository is private. A **read-only deploy key** was used rather than a personal
access token.

A personal access token carries the whole GitHub account's access into a pod, so a
compromised pod compromises everything that account owns. A deploy key is attached to one
repository, marked read-only, and its blast radius is read access to that one repository.
It has no passphrase, because a program in a container cannot type one. **The protection
comes from the scope, not from a passphrase.**

### What it watches

One `Application` named `zp-cluster`, watching `main`, path `kubernetes`, recursively.

**The Application manifest lives in `argocd/`, outside the watched path, and is applied by
hand.** Argo CD cannot deliver the instruction that tells it what to watch, because nothing
is watching until it has been told. The same bootstrapping shape as the self-signed
certificate in ADR-0011.

This forced a folder restructure: `kubernetes/traefik/values.yaml` moved to
`helm/traefik/values.yaml`, because **a folder a GitOps tool watches must contain only
things that can be applied to a cluster**, and a Helm values file is input to Helm rather
than a Kubernetes object.

### Sync policy

```yaml
syncPolicy:
  automated:
    selfHeal: true
    prune: false
```

**Self-heal on.** A managed object that differs from the repository is put back. The worst
case is undoing a change somebody made by hand, which is the intent.

**Prune off.** Pruning deletes objects present in the cluster and absent from the
repository, so a deleted file, a mistyped path or the wrong branch each becomes a real
deletion of a real thing. It stays off until there is a reason for it and a tested recovery
path.

Automation was introduced in two stages deliberately: first with no sync policy at all, so
Argo CD reported drift and could not act on it, and only then with self-heal once it had
been seen to observe correctly. **Automation is proven before it is trusted**, and the
reporting-only state is a legitimate place for an organisation to stop.

## Alternatives rejected

| Option | Why not |
| --- | --- |
| Flux | The other major implementation, lighter and with no built-in web interface. Rejected because the interface earned its cost immediately: seeing the diff rendered per object made the tracking-annotation behaviour obvious in minutes rather than hours. Worth revisiting for its smaller footprint |
| Keep using `kubectl apply` with discipline | The status quo, which produced a drift that survived applying the correct file over it and reported success |
| Server-side apply with field ownership | Genuinely fixes that specific failure, because the cluster then tracks which controller owns which field and reports conflicts. It does not provide continuous comparison, an audit trail, or recovery from a wiped cluster. Worth adopting alongside rather than instead |
| Argo CD managing its own installation | The "app of apps" pattern. More complete and harder to reason about. Deferred |
| Enabling prune immediately | Would complete the model: git becomes authoritative about what exists, not only what things look like. Rejected until there is a tested recovery path, because its failure mode is deletion |

## Consequences

**Drift is corrected within about a minute.** Demonstrated: `kubectl scale deployment web
--replicas=5` produced five pods, Argo CD reported `OutOfSync` while deliberately having no
permission to act, and once self-heal was enabled it returned the Deployment to two
replicas unaided.

**Rolling back becomes `git revert`**, rather than a separate recovery procedure. A
destroyed cluster can be reassembled by pointing a new one at the repository. Every change
acquires an author, a timestamp and a diff, because git already provides those and they now
apply to the running system rather than to a document about it.

**The repository credentials cannot live in the repository.** The `zp-repo` Secret was
created with `kubectl` and exists nowhere in git. **This is the first real crack in
"everything is in git"**, and it is why Sealed Secrets, SOPS and External Secrets exist.

**Argo CD will deploy a bad commit exactly as reliably as a good one.** Automation is not
judgement. The protection against a bad change is review before merge, and there is no
review step today because there is one author and no branch protection.

**Argo CD holds broad permissions over the cluster**, because applying arbitrary manifests
requires it. Combined with cert-manager's access to every Secret, **the cluster now has two
components whose compromise would be total.**

**The ApplicationSet workaround is fragile.** `replicas: 0` is not a supported way to
disable a component, and a future chart version could reintroduce the pod with no error
raised.

**The bootstrap is manual and undocumented outside this record.** A rebuild needs
`argocd/application.yaml` and the `zp-repo` Secret applied by hand before anything else
works. That runbook does not yet exist.

**Anything outside `kubernetes/` is not managed.** Traefik, cert-manager, MetalLB and Argo
CD itself were installed with Helm by hand and are not watched. Their configuration is in
git; their installation is not. **This is partial GitOps, and describing it otherwise would
be overstating it.**

| Component | Measured 2026-09-13 |
| --- | --- |
| application-controller | 134 MB |
| server | 30 MB |
| repo-server | 23 MB |
| redis | 5 MB |
| **Total** | **192 MB**, against 350 MB estimated |

Cluster capacity fell from 2295 MB to 1858 MB, a drop of 437 MB for 192 MB of pods.

## How this maps to the production architecture

Very little changes. Argo CD is the same on EKS and the pattern is common there.

What changes is what sits around it. Repository credentials come from AWS Secrets Manager
or pod identities rather than a Secret created by hand, which closes the crack above. Argo
CD commonly manages many clusters from one installation, which is what the ApplicationSet
controller disabled here exists for. And the review gate missing here is usually a pull
request with required approvals and branch protection, **which is where the judgement that
automation lacks is supposed to live.**

## Revisit when

A secrets mechanism is added, which closes the biggest gap in this decision and would let
the repository credentials themselves be managed.

Prune is wanted, which requires first having a tested way to recover from an accidental
deletion.

Branch protection and pull request review are introduced, which is the missing half of
"automation is not judgement".

A chart upgrade changes ApplicationSet handling, which would silently undo the `replicas:
0` workaround.

Memory becomes constrained again. Argo CD is the largest single component here at 192 MB
measured, and Flux would do the core job for less.

The Helm-installed components are brought under management, at which point this becomes
GitOps rather than partial GitOps.
