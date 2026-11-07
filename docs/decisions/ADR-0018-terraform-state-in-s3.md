# ADR-0018. Where the Terraform state lives

**Status:** Accepted
**Decided:** 2026-11-07
**Related:** ADR-0014 (sealed secrets), ADR-0017 (infrastructure as code with Terraform)
**See also:** `docs/postmortems/2026-10-30-untested-backup.md` is not written, but the same
reasoning about backups living with the thing they protect applies here

## In plain language

Terraform keeps a file recording what it owns. Without it, Terraform cannot tell the
difference between "this thing is mine" and "this thing belongs to someone else", so it
treats anything it does not remember as something that does not exist, and offers to
create a second one.

That file was sitting in a folder on one laptop.

It now lives in an S3 bucket in AWS, with every previous version kept.

## Context

### Three candidates, and two of them are traps

**In git, alongside the code.** Tempting, because then the record travels with the
configuration that produced it.

Wrong, for a reason this project already learned the hard way in September. **State is
stored as plain readable text**, and it holds everything Terraform reads, not just what
you asked for. A configuration that reads one field from a Kubernetes Secret puts the
whole Secret into state in the clear. **Git keeps everything forever**, so committing it
once puts that secret in the history permanently, and deleting it afterwards changes
nothing.

**In object storage inside the cluster.** Tempting, because it costs nothing and keeps
everything local.

Wrong, and the reasoning is the same shape as what Kavira was doing on day one: a nightly
`pg_dump` written to `/root/backups`, on the same disk as the database it protected.
**The moment you most need the instructions for rebuilding the cluster is the moment the
cluster is gone.** A record that dies with the thing it describes is decoration.

**In S3.** Outside the laptop, outside the cluster, independently durable, and it costs
effectively nothing.

### The chicken and the egg

**Terraform cannot create the bucket that holds its own state**, because it would need
somewhere to record having created it, and that somewhere is the bucket that does not
exist yet.

Every team meets this and the answer is always some version of the same thing: the state
bucket is created once, by hand, and treated as account foundation rather than as
infrastructure. It is an honest exception to "everything is code" and it is better to
name it than to pretend it is not there.

## Decision

State lives in **S3**, bucket `zp-terraform-state-kavira`, region `ap-southeast-1`, with
the lab's state at key `lab/terraform.tfstate`.

### Versioning is on, and that is the part that matters

S3 keeps every previous copy of the file rather than overwriting it.

For state, this is the difference between rolling back to the copy from an hour ago and
reconstructing the ownership of five releases by hand. A Terraform run that fails halfway
can leave the state inconsistent, and a mistaken `state rm` is a single command.

**This is the setting people most often skip when copying a setup from a blog post**, and
it is the one that turns a bad afternoon into a thirty-second recovery.

### Locking is done by S3, not DynamoDB

`use_lockfile = true`. Terraform writes a small lock object beside the state while it
runs and removes it afterwards, so a second run finds the lock and refuses rather than
writing over the first.

Every guide older than about a year tells you to create a DynamoDB table for this,
because until **Terraform 1.10** that was the only way. It is no longer needed. Both
approaches are worth knowing, because the DynamoDB version is in essentially every
existing codebase you will ever join.

Verified rather than assumed: the migration run left `lab/terraform.tfstate.tflock`
visible in the bucket's version listing, created and then deleted, twice.

### The key is a path, chosen now rather than later

`lab/terraform.tfstate` rather than the top of the bucket, so that development, staging
and production become `dev/`, `staging/` and `prod/` in the same bucket when they exist.
One bucket, one state per environment, separated by path. Costs nothing today and avoids
a migration later.

### The bucket is created by hand, and written down

Four commands, run once, recorded in this document so the rebuild runbook has them:

```
aws s3api create-bucket --bucket zp-terraform-state-kavira --region ap-southeast-1 \
  --create-bucket-configuration LocationConstraint=ap-southeast-1
aws s3api put-bucket-versioning --bucket zp-terraform-state-kavira \
  --versioning-configuration Status=Enabled
aws s3api get-public-access-block --bucket zp-terraform-state-kavira
aws s3api get-bucket-encryption --bucket zp-terraform-state-kavira
```

The last two check rather than set. Blocking public access and encrypting at rest are now
AWS defaults for new buckets, and **a default is something to verify rather than trust**.
Both were confirmed: all four public access settings `true`, encryption `AES256`.

### Region chosen on weak grounds, deliberately

`ap-southeast-1` because it is the nearest region to where the work is being done. State
operations are a few kilobytes a handful of times a day, so latency is irrelevant and
there was no stronger reason available.

**This is a reversible decision and was treated as one.** Moving it later is a line in the
backend configuration and one command. Compare the `local-path` storage class chosen in
September, which cannot expand, so the 4Gi metrics volume is permanent and tied to one
node forever. **Telling those two kinds of decision apart is worth more than getting
either right.**

## Consequences

### Positive

**The record survives the laptop.** Losing the machine no longer loses the record of
which five releases Terraform owns.

**A bad run is recoverable.** Versioning means a previous state is always one command
away.

**More than one person, or a pipeline, can run Terraform** without racing each other.
That is not needed today and it is the prerequisite for everything in Phase 7.

**The local copy is gone.** After the migration the folder still held a 48 KB
`terraform.tfstate.backup` containing the full pre-migration state in plain text. Deleted
once S3 was confirmed working, verified by a `terraform plan` that returned `No changes`
with no local state file present at all.

### Negative

**The encryption is weaker protection than it sounds.** AES256 at rest protects the data
against someone reading AWS's physical disks. It does nothing against anyone with
permission to read the bucket, because S3 decrypts transparently for them. **The thing
actually protecting the state is access control.** "It is encrypted at rest" is one of the
most over-trusted sentences in cloud security.

**Access is a long-lived IAM user with static keys on a laptop.** That is how everyone
starts and it is the most common finding in any cloud security review, because those keys
do not expire and laptops get stolen. Recorded here and belonging to Phase 8.

**The bucket is not in code.** By necessity. If the account were ever rebuilt from
nothing, these four commands are the manual step, which is why they are written above.

**Nothing backs up the bucket itself.** Versioning protects against overwriting and
deletion of an object. It does not protect against the bucket being deleted. Low
likelihood, and worth naming.

### Measured cost, 2026-11-07

| | |
| --- | --- |
| State object | 48 KB |
| Storage | fractions of a cent per month |
| Requests | a handful per Terraform run |
| **Expected monthly** | **under one cent** |

A 10 USD monthly budget alarm was set before the bucket was created, with notifications at
50, 80 and 100 percent. Deliberately far above the expected spend and far below anything
that matters: **at a near-zero baseline, any alert at all means something is running that
was not intended.**

## What changes when this is not one person on one laptop

**Locking stops being theoretical.** Today nothing competes for the lock. The moment a
pipeline and a human can both run Terraform, the lock is the only thing preventing two
concurrent writes from corrupting the record.

**Credentials change shape.** A pipeline should not hold static keys. In GitHub Actions
that means OpenID Connect federation, where the pipeline receives a short-lived token
instead, and the IAM user disappears entirely. That is Phase 7 work and it is the proper
fix for the negative above.

**Access to the bucket becomes a real permission boundary.** Anyone who can read it can
read every secret Terraform has ever touched, so it stops being a storage decision and
becomes an identity one.

## Revisit when

**A second environment exists.** The key layout already anticipates this, so it should be
adding paths rather than changing anything.

**Anything other than this laptop runs Terraform.** That is when the IAM user has to go.

**The state grows beyond a few hundred kilobytes.** Large state slows every plan, and the
answer is splitting it rather than tolerating it.
