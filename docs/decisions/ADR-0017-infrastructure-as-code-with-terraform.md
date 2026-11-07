# ADR-0017. Writing down how this cluster was assembled, and who owns what

**Status:** Accepted
**Decided:** 2026-11-07
**Related:** ADR-0009 (resource requests), ADR-0010 (Traefik and MetalLB), ADR-0013 (Argo CD), ADR-0014 (sealed secrets), ADR-0015 (metrics), ADR-0016 (probing and alerting)
**See also:** `docs/postmortems/2026-09-15-control-plane-restart.md`, `docs/postmortems/2026-10-26-grafana-oomkilled.md`

## In plain language

Every piece of this platform was installed by typing a command. Traefik on 11 September,
sealed secrets and Argo CD on 13 September, the monitoring stack on 15 September, the
prober on 30 September. Five components, five sessions, five commands.

The only record that those commands ever happened is a chat history and a set of
settings files that nobody had checked against reality.

**So here is the question this decision exists to answer: if the laptop died tonight,
what would tell you how to put this cluster back?**

Terraform answers it. You write down what should exist, and Terraform's job is to compare
that description against reality and report or repair the difference. It is the same idea
as a Kubernetes Deployment saying "I want three pods" rather than "start a pod, then start
another one". You describe the destination, not the steps.

## Context

### Three tools can now change this cluster

Terraform reconciles. Helm installs and upgrades. Argo CD reconciles. All three are
capable of changing the same objects.

**If two of them believe they own the same thing, they take turns undoing each other, and
both report success.** That is the worst kind of outage, because every dashboard is green
and every log line says the operation completed.

So the question was never "which tool is best". It was "where does the line go".

### Importing is not the same as installing

Terraform keeps a record of what it owns, called the state. To decide what to change it
has to answer "is this thing mine?", and reality alone cannot tell it. The state is its
memory.

**Terraform reads "absent from my memory" as "absent from the world".** There is no third
category for "exists, but not mine". So pointing a fresh configuration at infrastructure
that already exists does not produce confusion or an error. It produces a confident plan
to create a second copy.

This was demonstrated by accident on 2026-11-07. An import block was removed from the
configuration by mistake and the next plan changed from `1 to import, 1 to change` to
`1 to add`, with no warning of any kind. Helm would have refused the duplicate because
release names must be unique in a namespace. **Amazon Web Services would not have
refused**, and the result would have been two of something, with traffic split between a
copy Terraform manages and a copy it does not.

## Decision

### Terraform owns the release, not the objects

```
Terraform  →  the Helm RELEASE: which chart, which version, which settings
Helm       →  the OBJECTS that chart produces
Argo CD    →  the APPLICATIONS deployed on top, from git
```

One owner per layer. No overlap.

The alternative was to have Terraform own individual Kubernetes objects with
`kubernetes_manifest` resources. **Rejected**, because Helm already believes it owns them,
and says so in writing: every object carries `meta.helm.sh/release-name`. Two owners on
one object is the failure described above.

The line between Terraform and Argo CD falls in the same place for the same reason, one
level up. Terraform builds the stage, Argo CD puts on the show. The deciding fact is that
**Argo CD cannot install Argo CD**: something outside the cluster has to create the
cluster and place the first reconciler in it.

### Adopt what exists rather than rebuild it

Every one of the five releases was imported, not reinstalled.

Uninstalling and reinstalling would have been simpler to write and would have caused five
outages, including the certificate authority and the front door. More importantly it would
have thrown away the thing worth keeping: **the proof that the written description matches
what is actually running.**

"There is infrastructure, nobody wrote it down, bring it under control without breaking
it" is the ordinary first task of a new engineer at an existing company. Doing it here on
a cluster with no users is the cheapest possible place to learn it.

### Use `import` blocks, not the `terraform import` command

The older command writes to state immediately with no preview. If the identifier is wrong,
the mess already exists.

An `import` block lives in the configuration, which means it **appears in `terraform plan`
and can be read before anything happens**, and it is in git, so an adoption is reviewable
like any other change. The blocks are deleted once they have run, because a configuration
should describe what ought to be true rather than carry instructions that already executed.

### `max_history` is set deliberately to 5

The Helm command line defaults to keeping 10 revisions. **The Terraform provider defaults
to 0, which means keep every revision forever.** So adopting a release silently changes
this unless it is stated.

That matters here specifically. Helm stores each revision as a Secret inside etcd, and on
2026-09-15 a 405 KB release Secret was being written while etcd was already struggling,
during the incident that restarted the control plane. Unbounded history on a node with
2.5 GB of memory is a slow leak with a precedent in this project's own postmortems.

Five is enough revisions to roll back through a bad week and few enough to bound what
sits in the database. Not inherited from either default.

**The general rule this is an instance of: a `resource` block is a complete statement
about how something should be. Silence is not neutrality, silence is "use the provider's
default", and the provider's default may differ from how the thing was installed.**

### cert-manager and MetalLB are deliberately excluded

Both went in with `kubectl apply -f` against a published manifest. There is no Helm
release, so there is nothing for `helm_release` to adopt.

Bringing them in means either reinstalling them as charts, which risks an outage in the
certificate authority and the load balancer at once, or hand-labelling every object they
created so that Helm will accept ownership of things it did not make. Either is its own
job with its own risk, and doing it while learning the technique would have been the wrong
order.

**This is recorded rather than glossed over.** Terraform covers five of seven components.
Saying so is better than implying coverage that does not exist, and the gap is itself the
most useful thing in this decision: in September `kubectl apply -f` was the fast, correct
choice, and in November it is the two awkward cases. That is what technical debt looks like
when it is small enough to see clearly.

### State stays on the laptop, for now

`terraform.tfstate` sits in the working folder and is excluded from git, along with saved
plan files, because **state is stored as plain readable text with no encryption.** A
configuration that reads a Kubernetes Secret puts that secret into the state in the clear,
and `sensitive = true` only hides a value from the terminal, never from the file.

Remote state with locking is the right answer and is not done. It is recorded as a gap
rather than pretended away. Losing the file today costs a repeat of the import work, not
the infrastructure.

## Consequences

### Positive

**There is now a written record of how this cluster was assembled**, in git, versioned,
and testable with one command. `terraform plan` returning "No changes" is a claim that can
be checked, which the previous arrangement of chat history and memory could not offer.

**Adoption doubled as an audit, and the repository passed.** All five settings files
matched what was actually deployed, including the Grafana figures corrected on 26 October:
448Mi requested against a 1Gi limit, and sidecars at 80Mi and 192Mi. Plenty of teams
discover at this exact moment that they have been editing a file nobody deployed.

**Nothing restarted.** Every pod kept its age and restart count through all five
adoptions: Traefik at 14 restarts and 57 days, Argo CD's four at 55 days, Grafana at 12
restarts, Prometheus at 16. The website answered 200 at the end of it. Adoption moved
records, not running software.

**Defaults are now visible.** `max_history` was invisible before and is a stated decision
now.

### Negative

**The state file is a new critical artifact and nothing backs it up.** It lives on the
same disk as everything else. Not fatal, because it can be rebuilt by importing again, but
it is a thing that did not exist yesterday and now matters.

**Terraform inherited a dependency on this laptop's Helm cache.** The first plan failed
because Windows had deleted the repository index from `%TEMP%`, which is Helm's documented
default location on Windows and a folder the operating system may empty at will. The same
configuration on a clean machine fails the same way until `helm repo add` has been run.
**Terraform is only as reproducible as the things it shells out to.** Partly mitigated by
moving `HELM_REPOSITORY_CACHE` to `C:\Users\3Jay\.helm\cache`; the pipeline prerequisite
remains and belongs in the rebuild runbook.

**A Helm upgrade is not purely declarative.** Adopting Argo CD ran
`argocd-redis-secret-init`, a chart hook Job, even though the rendered objects were
identical. It is idempotent and did no harm, and it is why that adoption took 49 seconds
rather than 2. A chart carrying a database migration in a pre-upgrade hook would make a
"no change" adoption anything but. **Check a chart's hooks before adopting it.**

**No variables, no modules, no environments.** The configuration is one folder with five
resources. The structure in the project brief, with `modules/` and three `environments/`,
is the destination and not the starting point; building the skeleton before one resource
works produces a well-organised empty shell.

### Measured cost, 2026-11-07

| | |
| --- | --- |
| RAM while running | effectively zero, a command that runs for seconds and exits |
| RAM while idle | none, there is no service |
| Disk | ~100 MB for the binary, ~50 MB of provider plugins per working folder |
| Apply time | 2s for the three small releases, 49s for Argo CD (hook Job), the whole set under two minutes |
| Pods disturbed | none |

The cheapest major component in the project. Worth stating plainly, because by this point
the instinct is to brace for another 300 MB.

## Three things that cost time, worth keeping

**The Helm cache in `%TEMP%` broke a command for the third time.** It was found on
30 September, broke `helm upgrade` during the Grafana incident on 26 October, and broke
`terraform plan` today. It was written into the October postmortem as action 7 and left
open both times. **An open action is a thing that comes back at the least convenient
moment**, and the fix was one environment variable all along.

**PowerShell split an argument at a full stop.** `terraform plan -out=blackbox.tfplan`
failed with "Too many command line arguments", because PowerShell handed Terraform
`-out=blackbox` and a stray `.tfplan`. The same flag without a dot had worked minutes
earlier. Fifth argument-mangling failure in this project. **Quote the whole argument when
passing it to a program that is not PowerShell.**

**A deleted import block turned an adoption into a creation, silently.** Covered above.
The reason it was caught is that the plan was read, and the reason it was read is the habit
of checking the destroy count and the action symbols before typing anything. **Reading the
plan is not a formality, it is the only moment where a wrong idea is still cheap.**

## How this changes on AWS

In the homelab, Terraform owns five Helm releases and the cluster already exists. **On AWS
the balance inverts: most of what Terraform owns would be things with no `kubectl` or
`helm` equivalent at all.**

| Homelab | AWS |
| --- | --- |
| Cluster exists, built by hand from an ISO | `aws_eks_cluster`, with the control plane itself a Terraform resource |
| Nodes are VirtualBox machines | `aws_eks_node_group` or `aws_autoscaling_group` on EC2 |
| Host-only network on 192.168.56.0/24 | `aws_vpc`, subnets per availability zone, route tables, internet gateway, NAT |
| MetalLB hands out 192.168.56.21 | `aws_lb` through the AWS Load Balancer Controller |
| Private certificate authority | `aws_acm_certificate`, validated through Route 53 |
| Sealed secrets | `aws_secretsmanager_secret`, read by pods through IAM roles for service accounts |
| Local-path volume on one node | `aws_ebs_volume` through the EBS CSI driver, or EFS for shared access |
| No identity system | `aws_iam_role`, `aws_iam_policy`, and the trust relationships between them |
| State on the laptop | S3 bucket with versioning, locking through DynamoDB or S3 native locking |

Three differences are worth more than the table.

**Adoption is far more dangerous.** Helm refused to create a second release called
`traefik`. EC2 will happily give you a second instance, and a load balancer will happily
exist twice. The failure mode that was harmless today is expensive there.

**State becomes shared, not personal.** The moment a second person or a pipeline runs
Terraform, two runs can write the state at once and corrupt it. That is what locking is
for, and it is the reason remote state is not optional in a team.

**Blast radius is real.** `terraform destroy` against a lab deletes five Helm releases.
Against a production account it deletes the database. This is why the destroy count is
read first and why pipelines apply a saved plan rather than a fresh one.

## Revisit when

**A second environment exists.** Copying this folder for staging is the moment modules and
variables earn their place, and not before.

**Anything other than this laptop runs Terraform.** That is when remote state and locking
become mandatory rather than advisable.

**cert-manager or MetalLB are converted to Helm releases.** Their adoption is a separate
decision with its own outage risk.

**A chart with a meaningful hook is adopted.** Today's hook was harmless. The next one may
not be, and the check belongs in the procedure before it bites.
