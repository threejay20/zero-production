# ADR-0017. Terraform, and who owns what

**Status:** Accepted
**Decided:** 2026-11-07
**Related:** ADR-0010 (Traefik and MetalLB), ADR-0013 (Argo CD), ADR-0014 (sealed secrets), ADR-0015 (metrics), ADR-0016 (probing and alerting)
**See also:** `docs/postmortems/2026-09-15-control-plane-restart.md`, `docs/postmortems/2026-10-26-grafana-oomkilled.md`

## Context

Five components were installed by typing commands across five sessions in September. The
only record that those commands happened is a chat history and a set of settings files
nobody had checked against reality. If the laptop died, nothing would say how to rebuild
the cluster.

Three tools can now change the same objects: Terraform reconciles, Helm installs and
upgrades, Argo CD reconciles. **If two of them believe they own the same thing they take
turns undoing each other and both report success**, which is the worst kind of outage
because every dashboard stays green. So the question was never which tool is best. It was
where the line goes.

A second fact shaped the approach. Terraform records what it owns in its state, and
**reads "absent from my memory" as "absent from the world"**. There is no third category
for "exists, but not mine". Demonstrated by accident on 2026-11-07: an import block was
removed by mistake and the next plan changed from `1 to import, 1 to change` to `1 to add`
with no warning. Helm would have refused a duplicate release name. AWS would not have.

## Decision

```
Terraform  →  the Helm RELEASE: which chart, which version, which settings
Helm       →  the OBJECTS that chart produces
Argo CD    →  the APPLICATIONS deployed on top, from git
```

One owner per layer, no overlap. The deciding fact for the upper line is that **Argo CD
cannot install Argo CD**: something outside the cluster has to place the first reconciler
in it.

All five existing releases were adopted with `import` blocks rather than reinstalled.
Blocks are deleted once they have run, because a configuration should describe what ought
to be true rather than carry instructions that already executed.

`max_history = 5`, stated rather than inherited. The Helm command line keeps 10 revisions;
**the Terraform provider defaults to 0, meaning keep every revision forever.** Helm stores
each revision as a Secret in etcd, and a 405 KB release Secret was being written during
the 2026-09-15 incident that restarted the control plane. Unbounded history on a node with
2.5 GB of memory is a slow leak with a precedent in this project's own postmortems.

State stays on the laptop for now, excluded from git, because **state is plain readable
text and `sensitive = true` hides a value from the terminal, never from the file.**

## Alternatives rejected

| Option | Why not |
| --- | --- |
| Terraform owns individual Kubernetes objects via `kubernetes_manifest` | Helm already claims them in writing, through `meta.helm.sh/release-name`. Two owners on one object is the silent fight above |
| Uninstall and reinstall rather than import | Five outages including the certificate authority and the front door, and it throws away the proof that the written description matches what runs |
| The `terraform import` command | Writes to state immediately with no preview. An `import` block appears in `terraform plan` and is reviewable in git |
| Include cert-manager and MetalLB | Both installed with `kubectl apply -f`, so there is no release to adopt. Converting them risks an outage in the certificate authority and the load balancer at once, and is its own job |

## Consequences

**Adoption doubled as an audit and the repository passed.** All five settings files matched
what was deployed, including the Grafana figures corrected on 26 October. Many teams
discover at this exact moment that they have been editing a file nobody deployed.

**Nothing restarted.** Every pod kept its age and restart count through all five
adoptions, and the site answered 200 afterwards. Adoption moved records, not software.

**Terraform covers five of seven components.** cert-manager and MetalLB are outside it.
Stated rather than glossed over, because the gap is the useful part: in September
`kubectl apply -f` was the correct fast choice, and in November it is the two awkward cases.

**The state file is a new critical artifact and nothing backs it up.** Rebuildable by
importing again, but it did not exist yesterday and now matters.

**Terraform is only as reproducible as the things it shells out to.** The first plan failed
because Windows emptied Helm's repository cache from `%TEMP%`. Mitigated by moving
`HELM_REPOSITORY_CACHE`, but a clean machine still needs `helm repo add` first, which
belongs in the rebuild runbook.

**A Helm upgrade is not purely declarative.** Adopting Argo CD ran a chart hook Job even
though the rendered objects were identical, which is why it took 49 seconds rather than 2.
A chart carrying a database migration in a pre-upgrade hook would make a "no change"
adoption anything but. **Check a chart's hooks before adopting it.**

**No variables, no modules, no environments.** One folder, five resources. Building the
skeleton before one resource works produces a well-organised empty shell.

| Measured cost, 2026-11-07 | |
| --- | --- |
| RAM | effectively zero, a command that runs and exits |
| Disk | ~100 MB binary, ~50 MB of provider plugins per folder |
| Apply time | under two minutes for all five |
| Pods disturbed | none |

## How this changes on AWS

Three differences matter more than any service mapping.

**Adoption is far more dangerous.** Helm refused a second release named `traefik`. EC2 will
happily give you a second instance, and a load balancer will happily exist twice.

**State becomes shared rather than personal.** Two concurrent runs can corrupt it, which is
what locking is for.

**Blast radius is real.** `terraform destroy` here deletes five Helm releases. Against a
production account it deletes the database.

## Revisit when

A second environment exists, which is when modules and variables earn their place.

Anything other than this laptop runs Terraform, which makes remote state and locking
mandatory.

cert-manager or MetalLB are converted to Helm releases, each its own decision with its own
outage risk.
