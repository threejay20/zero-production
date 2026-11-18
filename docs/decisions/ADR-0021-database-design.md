# ADR-0021. The database, and the two different disasters

**Status:** Accepted
**Decided:** 2026-11-17
**Related:** ADR-0014 (sealed secrets), ADR-0018 (Terraform state is plain text), ADR-0019 (AWS network), ADR-0020 (EKS cluster)
**See also:** `docs/postmortems/2026-09-15-control-plane-restart.md`, PROGRESS.md gap 38

## Context

Everything else in this platform can be thrown away and rebuilt from code. **The database
cannot**, because it holds what customers did: every clock-in, every shift, every hour
worked. For ShiftPilot that is payroll.

On day one at Kavira the database ran on one server, a nightly copy was written to the
same disk, and nobody had ever tried restoring it. Every decision below answers one part of
that.

The distinction that decides most of the rest is that there are two different disasters and
they need different protections.

| Disaster | What saves you | Time to recover |
| --- | --- | --- |
| machine or zone fails | a second copy, kept identical continuously | a minute or two |
| data deleted or corrupted | rewinding from backups | tens of minutes to hours |

The second copy does not help with the second disaster at all. It is identical by design,
so it deletes the same rows a fraction of a second later. **Production needs both, and
treating them as one is the most common misunderstanding about databases in the cloud.**

PostgreSQL on RDS, so AWS runs the machine and we decide the size, the rules and who may
connect. Written as Terraform, checked against a real AWS account, never built.

## Decision

| | Production | Staging | Development |
| --- | --- | --- | --- |
| Second copy in another zone | yes | no | no |
| Days of history kept | 35 | 2 | 2 |
| Machine size | db.t4g.medium | db.t4g.micro | db.t4g.micro |
| PostgreSQL version | 18.3 | 18.3 | 18.3 |
| Resources planned, whole environment | 43 | 32 | 32 |

**35 days, because the question is not how often mistakes happen but how long a mistake can
hide.** Kavira's payroll export runs every second Sunday, and that is when wrong hours get
noticed, because that is when money moves. Bad data created the day after one run may not
surface until the next, fourteen days later, plus the investigation. Seven days would
already have discarded the last good moment. Staging and development keep 2, because an
engineer who deletes test data reloads it.

**Version 18.3, checked with `aws rds describe-db-engine-versions`.** ADR-0020 chose
Kubernetes 1.36 because the lab runs it. There is no PostgreSQL in the lab, so that
argument does not exist here, and with no evidence of our own the sensible choice is AWS's
default, the version they test and patch most.

**AWS generates the password, stores it in Secrets Manager and rotates it**
(`manage_master_user_password = true`). The application asks for it at the moment it
connects, and Terraform never sees it.

**Access is granted by badge, not by address.** The rule admits anything wearing the EKS
workers' security group, on port 5432 only. There is no outbound rule at all, because a
database answers questions and never starts a conversation, the same reasoning as its
subnets having no route out.

Defaults stated rather than inherited:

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

## Alternatives rejected

| Option | Why not |
| --- | --- |
| The password written in the configuration | It goes into git, and git keeps everything forever |
| Terraform generates a random password | Looks safe and is not. Terraform must remember what it generated, and the only place it remembers anything is the state, which ADR-0018 records as plain text. The password moves from a file you can see to one you forget to look at |
| Allow the private subnets by address range | In six months somebody adds a reporting script or a bastion to those subnets and it reaches the database the moment it boots, because access came free with the address. Both rules need the same maintenance, which is none |
| Maximum retention everywhere | Staging and development hold test data, and backups of it buy nothing |
| `backup_retention_days` allowed to be 0 | AWS accepts 0, meaning no backups at all. The module's validation refuses it, so the error message teaches that it was a decision rather than a restriction |

## Consequences

**Every part of Kavira's day-one setup has an answer.** One server becomes a managed
instance with a standby. Backups on the same disk become 35 days held by AWS. A password in
a shared note becomes one nobody has ever seen.

**Three modules now wire together by outputs**: the network hands over its identifier and
database subnets, the cluster hands over its badge, the database takes all three. Terraform
works out build order from those lines alone.

**35 days of history has a cost that is not money.** Backup storage here is a few dollars.
The real cost is that data a customer asked to have deleted remains recoverable for 35 days
afterwards. With SOC 2 due at month 15 an auditor will ask, and the answer should be known
before it is asked. Payroll correctness still wins.

**`delete_automated_backups` is left at its default of true**, so deleting the database
deletes its 35 days of history with it. The single final snapshot survives.

**No restore has ever been tested, here or in the lab.** PROGRESS.md gap 38 has recorded
that since 30 October. The RPO of about five minutes and RTO of tens of minutes to hours
are AWS's figures, not measured ones.

**Nothing watches the database.** `performance_insights_enabled` is false and no alarms
exist, on a platform whose own postmortems are mostly about missing monitoring.

**The machine sizes are unmeasured**, chosen from the shape of the traffic rather than from
watching a real shift-change peak.

**There is no read replica**, so every report and payroll export runs against the instance
serving clock-ins. Fine at 3,400 employees, not at 60,000.

| Approximate monthly cost if ever built | Control plane | Workers at minimum | NAT | Database | Total |
| --- | --- | --- | --- | --- | --- |
| production | 73 | 180 | 99 | ~100 | ~452 |
| staging | 73 | 60 | 33 | ~13 | ~179 |
| development | 73 | 60 | 33 | ~13 | ~179 |

About 810 USD a month across all three before a single customer request, against a budget
of 2,500.

## Revisit when

A load test exists, which replaces the machine sizes with measured ones.

Reporting load grows, which is when a read replica stops being optional.

The restore is actually tested. Until then the recovery figures above are claims.

SOC 2 preparation starts, which is when the 35 day window on personal data has to be
written down as a retention decision rather than a side effect.
