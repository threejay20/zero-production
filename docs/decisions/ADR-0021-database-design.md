# ADR-0021. The database, and the two different disasters

**Status:** Accepted
**Decided:** 2026-11-17
**Related:** ADR-0014 (sealed secrets), ADR-0018 (Terraform state is plain text), ADR-0019 (AWS network), ADR-0020 (EKS cluster)
**See also:** `docs/postmortems/2026-09-15-control-plane-restart.md`, PROGRESS.md gap 38 (no restore has ever been attempted)

## In plain language

Everything else in this platform can be thrown away and rebuilt from code. Lose a worker
and AWS starts another. Lose the whole cluster and Terraform and Argo CD put it back.

**The database cannot be rebuilt from code**, because it holds what customers did: every
clock-in, every shift, every hour worked. For ShiftPilot that is payroll.

This is PostgreSQL on RDS (Relational Database Service), which means AWS runs the machine
and we decide the size, the rules and who may connect. Written as Terraform, checked
against a real AWS account, never built.

## Context

### What we were hired into

On day one at Kavira the database ran on one server, a nightly copy was written to the
same disk, and nobody had ever tried restoring it. Every decision below is a specific
answer to one part of that.

### Two disasters, and they need different protections

This distinction decides most of the rest.

**A machine or a zone fails.** The fix is a second copy in another zone, kept identical
continuously. AWS switches over in a minute or two.

**Somebody deletes or corrupts data.** The second copy does not help at all. It is
identical by design, so it deletes the same rows a fraction of a second later. The fix is
being able to go back to a moment before the mistake, which comes from backups.

| Disaster | What saves you | Time to recover |
| --- | --- | --- |
| machine or zone fails | the second copy | a minute or two |
| data deleted or corrupted | rewind from backups | tens of minutes to hours |

Production needs both. They are not alternatives, and treating them as one is the most
common misunderstanding about databases in the cloud.

## Decision

| | Production | Staging | Development |
| --- | --- | --- | --- |
| Second copy in another zone | yes | no | no |
| Days of history kept | 35 | 2 | 2 |
| Machine size | db.t4g.medium | db.t4g.micro | db.t4g.micro |
| PostgreSQL version | 18.3 | 18.3 | 18.3 |
| Resources planned, whole environment | 43 | 32 | 32 |

### Why 35 days, and not "the maximum because more is safer"

The question is not how often mistakes happen. It is **how long a mistake can hide.**

Kavira's payroll export runs every second Sunday, and that is when wrong hours get
noticed, because that is when money moves. Bad data created the day after one run may not
surface until the next one, fourteen days later, plus however long the investigation
takes.

Seven days would already have discarded the last good moment. **35 covers two full payroll
cycles with room to investigate.**

Staging and development keep 2 days. Both hold test data, and an engineer who deletes
something reloads it.

### The honest cost of 35 days is not money

Backup storage here is a few dollars. The real cost is that **data a customer asked to
have deleted remains recoverable for 35 days afterwards.** With SOC 2 due at month 15, an
auditor will ask how long personal data survives deletion, and the answer is up to 35
days in backups.

That is not a reason to shorten it. Payroll correctness wins. It is a reason to know the
answer before being asked.

### Version 18.3, chosen differently from the Kubernetes version

Checked with `aws rds describe-db-engine-versions`, not assumed.

ADR-0020 chose Kubernetes 1.36 because the lab runs it and everything was proven against
it. **There is no PostgreSQL in the lab**, so that argument does not exist here. With no
evidence of our own, the sensible choice is AWS's default, because it is the version they
test and patch most.

### The password: AWS makes it, AWS keeps it, Terraform never sees it

`manage_master_user_password = true`. AWS generates the password, stores it in Secrets
Manager, and rotates it. The application asks for it at the moment it connects.

Two alternatives were rejected for reasons this project already established.

**Writing it in the configuration** puts it in git, and git keeps everything forever, so
one commit is permanent.

**Letting Terraform generate a random one** is the one that looks safe and is not. Nobody
types a password and nothing appears in the file, but Terraform must remember what it
generated, and the only place it remembers anything is the state. ADR-0018 records that
state is stored as plain readable text. The password would simply move from a file you can
see to one you forget to look at.

Same shape as sealed secrets in the lab: the thing that needs the secret gets it, and the
thing that describes the system never holds it.

### Who may connect: by badge, not by address

The database sits in subnets with no route to the internet, so nothing outside can reach
it. The remaining question is who inside the network may.

The rule admits **anything wearing the EKS workers' security group**, on port 5432 only.

The alternative considered was allowing the private subnets by address range. It was
rejected on one scenario: in six months somebody adds a reporting script, a monitoring
agent or a bastion to those subnets. With an address rule **it can reach the database the
moment it boots**, because access came free with the address. With the badge rule it gets
nothing until somebody decides otherwise.

Both rules need the same maintenance, which is none. Replacement workers arrive already
wearing the badge. One admits by where you are, the other by who you are.

There is no outbound rule at all. A database answers questions and never starts a
conversation, the same reasoning as its subnets having no route out.

### Defaults stated rather than inherited

| Setting | Default | Ours | Why |
| --- | --- | --- | --- |
| `storage_encrypted` | off | on | it holds names, wages and hours |
| `deletion_protection` | off | on | AWS refuses a delete request outright |
| `skip_final_snapshot` | on | off | a last backup is taken if it is ever deleted on purpose |
| `backup_window` | AWS picks | 09:00 UTC | about 1am Pacific, the quiet hour for US customers |
| `publicly_accessible` | off | off, stated | belt and braces alongside the subnets |

The backup window is chosen because of 2026-09-15, when a scheduled snapshot in the lab
fired at 8am local time and helped cause an outage. **A schedule nobody chose runs at a
time nobody chose.**

## Consequences

### Positive

**Every part of Kavira's day-one setup has an answer.** One server becomes a managed
instance with a standby. Backups on the same disk become 35 days of recoverable history
held by AWS. A password in a shared note becomes one nobody has ever seen.

**Three modules now wire together by outputs**: the network hands over its identifier and
its database subnets, the cluster hands over its badge, and the database takes all three.
Terraform works out the build order from those lines alone.

**A validation encodes a policy, not just an API limit.** `backup_retention_days` refuses
0, which AWS would accept and which means no backups at all. The error message says so, so
the next person learns it was a decision rather than a restriction.

### Negative

**`delete_automated_backups` is left at its default of true**, which means deleting the
database deletes its 35 days of history with it. The single final snapshot survives,
because `skip_final_snapshot` is off. Stated here rather than discovered later.

**No restore has ever been tested, here or in the lab.** PROGRESS.md gap 38 has recorded
that for the lab since 30 October. The same gap now exists in the design. RPO (recovery
point objective) of about five minutes and RTO (recovery time objective) of tens of
minutes to hours are AWS's figures, not measured ones.

**Nothing watches the database.** `performance_insights_enabled` is false and no alarms
exist. For a platform whose own postmortems are mostly about missing monitoring, that is a
gap worth naming.

**The machine sizes are unmeasured.** db.t4g.medium for production is a starting point
chosen from the shape of the traffic, not from watching a real shift-change peak.

**There is no read replica**, so every report and every payroll export runs against the
same instance serving clock-ins. At 3,400 employees that is fine. At 60,000 it will not
be.

### Approximate monthly cost if ever built

| | Control plane | Workers at minimum | NAT gateways | Database | Total |
| --- | --- | --- | --- | --- | --- |
| production | 73 | 180 | 99 | ~100 | ~452 |
| staging | 73 | 60 | 33 | ~13 | ~179 |
| development | 73 | 60 | 33 | ~13 | ~179 |

About **810 USD a month** across all three before a single customer request, against a
budget of 2,500. The database roughly doubles in production because of the second copy.

## Revisit when

**A load test exists**, which replaces the machine sizes with measured ones.

**Reporting load grows**, which is when a read replica stops being optional.

**The restore is actually tested.** Until then the recovery figures above are claims.

**SOC 2 preparation starts**, which is when the 35-day window on personal data has to be
written down as a retention decision rather than a side effect.
