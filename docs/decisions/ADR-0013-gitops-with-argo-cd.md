# ADR-0013. GitOps with Argo CD

**Status:** Accepted
**Decided:** 2026-09-13
**Related:** ADR-0009 (resource requests), ADR-0010 (ingress), ADR-0011 (certificates), ADR-0012 (LimitRange)

## In plain language

Until now, the cluster only changed when somebody typed a command at it. The
repository described what should be running, and nothing checked whether that was
still true. It was not: a change made by hand two weeks ago survived applying the
correct file over the top of it, and nothing anywhere reported the difference.

This installs a program inside the cluster that reads the repository, compares it
against what is actually running, and puts back anything that has drifted. The
repository is now the only thing that decides what runs.

It can undo changes but deliberately cannot delete anything, because the setting that
allows deletion would also let a mistyped path or a deleted file wipe out something
real.

Two honest limits. The credentials it uses to read the repository cannot themselves
live in the repository, which is the first crack in "everything is in git". And it
will deploy a bad commit exactly as reliably as a good one, because it is automation,
not judgement.

## Context

On 2026-09-07 a Deployment was patched by hand, and the correct manifest was then
applied from this repository. `kubectl apply` reported success and changed nothing,
because the patched field had never been in anything applied and so was not apply's to
remove. The repository said one thing, the cluster did another, and every tool
involved reported success.

That is configuration drift. It is the normal condition of any cluster that people
type commands at, and it is how two environments built from the same files end up
behaving differently with nobody able to say why.

The requirement is a mechanism that continuously compares intent against reality,
rather than a discipline that asks people to be careful.

## Decision

Install **Argo CD**, chart 10.9.0, application v3.5.2, via Helm, with values in
`helm/argocd/values.yaml`.

### What was disabled, and why

| Component | Setting | Reason |
| --- | --- | --- |
| Dex | `dex.enabled: false` | Single sign-on. There is one user |
| Notifications controller | `notifications.enabled: false` | Sends alerts to Slack and similar. Nothing to send them to yet |
| ApplicationSet controller | `applicationSet.replicas: 0` | Generates Applications across many clusters. There is one. **Chart 10.9.0 removed `applicationSet.enabled`, so scaling to zero is the only available way not to run it.** That is a workaround, not a setting, and it will break silently if a future chart version changes how replicas are handled |

Argo CD's own web server runs plain HTTP (`configs.params."server.insecure": true`) and
Traefik terminates TLS in front of it. Terminating twice would mean a second
certificate to manage for no benefit.

Resources are declared per ADR-0009 on all four components.

### How it reads the repository

The repository is private, so credentials are required. A **read-only deploy key** was
used rather than a personal access token.

A personal access token carries the whole GitHub account's access into a pod; if that
pod is compromised, everything the account owns is compromised. A deploy key is an SSH
key attached to one repository, marked read-only, and its blast radius is read access
to that one repository.

It has no passphrase, because a program in a container cannot type one. The protection
comes from the scope, not from a passphrase.

The private key is held in a Kubernetes Secret named `zp-repo` in the `argocd`
namespace, labelled `argocd.argoproj.io/secret-type=repository`, which is how Argo CD
finds it.

### What it watches

One `Application` named `zp-cluster`, watching `main`, path `kubernetes`, recursively.

**The Application manifest lives in `argocd/`, outside the watched path, and is applied
by hand.** Argo CD cannot deliver the instruction that tells it what to watch, because
nothing is watching until it has been told. The same bootstrapping shape as the
self-signed certificate in ADR-0011 that had to sign itself.

The folder restructure was required by this: `kubernetes/traefik/values.yaml` moved to
`helm/traefik/values.yaml`, because **a folder a GitOps tool watches must contain only
things that can be applied to a cluster**, and a Helm values file is input to Helm
rather than a Kubernetes object.

### Sync policy

```yaml
syncPolicy:
  automated:
    selfHeal: true
    prune: false
```

**Self-heal on.** A managed object that differs from the repository is put back. The
worst case is undoing a change somebody made by hand, which is the intent.

**Prune off.** Pruning deletes objects that exist in the cluster and not in the
repository. A deleted file, a mistyped path or the wrong branch would each become real
deletions of real things. It stays off until there is a reason for it and a tested
recovery path.

Automation was introduced in two stages deliberately: first with no sync policy at all,
so that Argo CD reported drift and could not act on it, and only then with self-heal
once it had been seen to observe correctly. **Automation is tested before it is
trusted**, and the reporting-only state is a legitimate place for an organisation to
stop.

## Consequences

### Positive

Drift is corrected within about a minute. Demonstrated: `kubectl scale deployment web
--replicas=5` produced five pods, Argo CD reported `OutOfSync` while doing nothing, and
after self-heal was enabled it returned the Deployment to two replicas unaided.

The repository is now the only thing that decides what runs in the `kubernetes` path.
Changing the cluster means changing a file and pushing it.

Rolling back becomes `git revert`, which is a thing already understood, rather than a
separate recovery procedure.

A destroyed cluster can be reassembled by pointing a new one at the repository.

Every change to the cluster acquires an author, a timestamp and a diff, because git
already provides those and they now apply to the running system rather than to a
document about it.

### Negative

**The repository credentials cannot live in the repository.** The `zp-repo` Secret was
created with `kubectl` and exists nowhere in git. This is the first real crack in
"everything is in git", and it is why Sealed Secrets, SOPS and External Secrets exist.
Until one of those is added, any secret this cluster needs is applied by hand and is
outside the GitOps model entirely.

**Argo CD will deploy a bad commit exactly as reliably as a good one.** Automation is
not judgement. The protection against a bad change is review before merge, and there is
currently no review step because there is one author and no branch protection.

**Argo CD holds broad permissions over the cluster**, because applying arbitrary
manifests requires it. Combined with cert-manager's access to every Secret, the
cluster now has two components whose compromise would be total.

**The ApplicationSet workaround is fragile.** `replicas: 0` is not a supported way to
disable a component, and a future chart version could reintroduce the pod without any
error being raised.

**The bootstrap is manual and undocumented outside this record.** If the cluster is
rebuilt, `argocd/application.yaml` and the `zp-repo` Secret must both be applied by
hand before anything else works. That is a runbook that does not yet exist.

**Anything outside `kubernetes/` is not managed.** Traefik, cert-manager, MetalLB and
Argo CD itself were all installed with Helm by hand and are not watched. Their
configuration is in git; their installation is not. The cluster is therefore
partially GitOps-managed, and describing it as GitOps without that qualifier would be
overstating it.

### Measured cost

| Component | Measured 2026-09-13 |
| --- | --- |
| application-controller | 134 MB |
| server | 30 MB |
| repo-server | 23 MB |
| redis | 5 MB |
| **Total** | **192 MB**, against 350 MB estimated |

Cluster workload capacity fell from 2295 MB to 1858 MB, a drop of 437 MB for 192 MB of
pods.

## Alternatives considered

| Option | Why rejected |
| --- | --- |
| Flux | The other major GitOps implementation, lighter and with no built-in web interface. Rejected because the web interface is a genuine teaching aid here: seeing the diff rendered per object is what made the tracking-annotation behaviour obvious in minutes rather than hours. Flux is worth revisiting for its smaller footprint |
| Keep using `kubectl apply` with discipline | The status quo, which produced an undetected drift that survived applying the correct file over it |
| Server-side apply with field ownership | Genuinely fixes the specific `kubectl apply` failure, because the cluster then tracks which controller owns which field and reports conflicts. It does not provide continuous comparison, an audit trail, or recovery from a wiped cluster. Worth adopting alongside rather than instead |
| Argo CD managing its own installation | The "app of apps" pattern, where Argo CD watches a repository that includes Argo CD. More complete and harder to reason about while learning. Deferred |
| Enabling prune immediately | Would complete the model: git becomes authoritative about what exists, not only about what things look like. Rejected until there is a tested recovery path, because its failure mode is deletion |

## How this changes on AWS

Very little, which is the point. Argo CD is the same on EKS, and the pattern is
common there.

What changes is what sits around it. Repository credentials come from AWS Secrets
Manager or IAM Roles for Service Accounts rather than a Secret created by hand, which
closes the crack described above. Argo CD commonly manages many clusters from one
installation, which is what the ApplicationSet controller disabled here exists for.
And the review gate that is missing here is usually a pull request with required
approvals and branch protection, which is where the judgement that automation lacks is
supposed to live.

## Revisit when

1. **A secrets mechanism is added** (Sealed Secrets, SOPS or External Secrets), which
   closes the biggest gap in this decision and would let the repository credentials
   themselves be managed.
2. **Prune is wanted**, which requires first having a tested way to recover from an
   accidental deletion.
3. **Branch protection and pull request review are introduced**, which is the missing
   half of "automation is not judgement".
4. **A chart upgrade changes ApplicationSet handling**, which would silently undo the
   `replicas: 0` workaround.
5. **Memory becomes constrained again.** Argo CD is the largest single component here
   at 192 MB measured, and Flux would do the core job for less.
6. **The Helm-installed components are brought under management**, at which point this
   becomes GitOps rather than partial GitOps.
