# ADR-0018. Where the Terraform state lives

**Status:** Accepted
**Decided:** 2026-11-07
**Related:** ADR-0014 (sealed secrets), ADR-0017 (Terraform and who owns what)

## Context

Terraform's state is the only thing that tells it which infrastructure is already its own.
Without it, anything it does not remember is treated as something that does not exist, and
it offers to create a second one. That file was sitting in a folder on one laptop.

Two properties of state decide everything below. **It is stored as plain readable text**,
and it holds everything Terraform reads rather than only what you asked for, so a
configuration that reads one field of a Kubernetes Secret puts the whole Secret into state
in the clear.

There is also a bootstrapping problem. **Terraform cannot create the bucket that holds its
own state**, because it would need somewhere to record having created it. Every team meets
this, and the answer is always the same: the bucket is created once by hand and treated as
account foundation. An honest exception to "everything is code", better named than
pretended away.

## Decision

State lives in S3, bucket `zp-terraform-state-kavira`, region `ap-southeast-1`, with the
lab at key `lab/terraform.tfstate`.

**Versioning is on**, which is the part that matters. A run that fails halfway can leave
state inconsistent, and a mistaken `state rm` is one command. Versioning is the difference
between rolling back to an hour ago and reconstructing the ownership of five releases by
hand. It is also the setting most often skipped when copying a setup from a blog post.

**Locking is done by S3 itself**, `use_lockfile = true`, not by a DynamoDB table. Until
Terraform 1.10 the table was the only way, so every older guide and essentially every
existing codebase uses it. Verified rather than assumed: the migration left
`lab/terraform.tfstate.tflock` visible in the version listing, created and deleted, twice.

**The key is a path**, so development, staging and production become `dev/`, `staging/` and
`prod/` in the same bucket. Costs nothing today, avoids a migration later.

The four commands that created the bucket, recorded so the rebuild runbook has them:

```
aws s3api create-bucket --bucket zp-terraform-state-kavira --region ap-southeast-1 \
  --create-bucket-configuration LocationConstraint=ap-southeast-1
aws s3api put-bucket-versioning --bucket zp-terraform-state-kavira \
  --versioning-configuration Status=Enabled
aws s3api get-public-access-block --bucket zp-terraform-state-kavira
aws s3api get-bucket-encryption --bucket zp-terraform-state-kavira
```

The last two check rather than set. Blocking public access and encrypting at rest are now
defaults for new buckets, and **a default is something to verify rather than trust**. Both
confirmed: all four public access settings true, encryption AES256.

`ap-southeast-1` was chosen on weak grounds, deliberately. State operations are a few
kilobytes a handful of times a day, so latency is irrelevant and no stronger reason
existed. **This is a reversible decision and was treated as one**, unlike the `local-path`
storage class chosen in September, which cannot expand and ties the 4Gi metrics volume to
one node permanently. Telling those two kinds of decision apart is worth more than getting
either right.

## Alternatives rejected

| Option | Why not |
| --- | --- |
| In git, alongside the configuration | State is plain text and git keeps everything forever, so one commit puts a secret in the history permanently. Deleting it afterwards changes nothing |
| Object storage inside the cluster | The same shape as Kavira's nightly `pg_dump` written to the same disk as the database. The moment you most need the record of how to rebuild the cluster is the moment the cluster is gone |
| DynamoDB for locking | No longer required from Terraform 1.10. Worth knowing because existing codebases are full of it |

## Consequences

**The record survives the laptop**, and a bad run is one command from recovery.

**More than one person or a pipeline can run Terraform** without racing. Not needed today,
and the prerequisite for everything in Phase 7.

**The local copy is gone.** After migration the folder still held a 48 KB
`terraform.tfstate.backup` in plain text. Deleted once S3 was confirmed working, verified
by a plan returning "No changes" with no local state file present.

**The encryption is weaker protection than it sounds.** AES256 at rest protects against
someone reading AWS's physical disks. It does nothing against anyone with permission to
read the bucket, because S3 decrypts transparently for them. **The thing actually
protecting the state is access control.**

**Access is a long-lived IAM user with static keys on a laptop.** The most common finding
in any cloud security review, because those keys do not expire and laptops get stolen.
Belongs to Phase 8, and the proper fix is OpenID Connect federation in the pipeline.

**The bucket is not in code**, by necessity, which is why the four commands are written
above.

**Nothing backs up the bucket itself.** Versioning protects an object against overwriting
and deletion. It does not protect against the bucket being deleted.

| Measured cost, 2026-11-07 | |
| --- | --- |
| State object | 48 KB |
| Expected monthly | under one cent |

A 10 USD budget alarm was set before the bucket was created, with notifications at 50, 80
and 100 percent. Far above expected spend and far below anything that matters, because
**at a near-zero baseline any alert at all means something unintended is running.**

## Revisit when

A second environment exists. The key layout already anticipates it, so this should be
adding paths rather than changing anything.

Anything other than this laptop runs Terraform, which is when the IAM user has to go.

The state grows beyond a few hundred kilobytes, which slows every plan and is answered by
splitting it rather than tolerating it.
