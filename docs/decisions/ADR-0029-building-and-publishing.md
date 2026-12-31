# ADR-0029: How ShiftPilot is built, scanned and published

Date: 2026-12-31

Status: accepted

## Context

ShiftPilot was written on 2026-12-30 and had no way to become a running
container. Building locally is not available: Docker Desktop requires the
Windows hypervisor, which has to stay off so VirtualBox can run the lab nodes on
raw virtualisation rather than the slow fallback (ADR-0008). So whatever builds
the image is also the only place a mistake in the Dockerfile can be found.

The Dockerfile as written installed from version ranges, which meant two builds
a week apart could produce different images from identical source. That makes a
rollback a guess rather than a guarantee.

The repository is private, so anything published from it is private by default,
and a private image needs a credential in the cluster to pull it.

Finally, Argo CD deploys what is in git. A pipeline that produces an image
changes nothing until something changes the tag in a manifest, and that step is
where most pipelines quietly become unreproducible.

## Decision

**Dependencies are locked with pip-tools.** `requirements.in` states what was
asked for and `requirements.txt` is generated from it, pinning every package,
including transitive ones, to an exact version with a checksum. The image
installs with `--require-hashes --no-deps`, so a package replaced upstream stops
the build rather than entering the image. Development tools are locked
separately and constrained by the runtime file, so a tool cannot pull a
different version of something the application also uses.

**No upper bounds.** `requirements.in` states minimums only. This was decided
after the first scan, which is described below. A cap may be added to a specific
package after a major version has genuinely broken this application, with a
comment saying what broke.

**The published image is public.** The repository stays private; only the built
artifact is readable by anyone holding the address. No pull credential exists in
the cluster, so there is nothing to rotate and nothing to fail at three in the
morning.

**The image is scanned before it is pushed.** Trivy runs against the image on
the runner. It fails the build on high and critical findings that have a fix
available, and reports those with no fix without failing. An image that fails
never reaches the registry.

**Tags are immutable and derived from the commit.** `sha-<short>` and nothing
else. There is no moving tag, so a tag always identifies one build.

**Promotion is to development only, and is not yet built.** The step that writes
a new tag into the manifests is deferred until manifests exist, which requires
PostgreSQL, RabbitMQ and MinIO running in the cluster. Staging and production
exist only as Terraform definitions that have never been applied, so nothing in
the pipeline pretends to promote to them.

## Alternatives rejected

**uv instead of pip-tools** for locking. Faster by a wide margin, and the
resolution step is on every build. Rejected because pip-tools is what most
Python teams already run, and the time saved is seconds on a build that takes
minutes.

**pip freeze from a successful build** rather than a compiled lock file.
Rejected because it loses the distinction between what was asked for and what
came along with it, so nobody can tell later which lines are deliberate, and it
produces no checksums at all.

**A private image with a pull secret sealed into git.** This was the more
realistic choice and it would have exercised the Sealed Secrets machinery
already running. Rejected on the grounds that it adds a credential to rotate and
a failure mode where an expired token presents as pods stuck pulling, in
exchange for hiding source that is not secret. The cost accepted is real and
should be stated plainly: Python ships as source, so publishing the image
publishes the application code.

**A moving tag such as `main`, overwritten on every build.** Rejected because
the tag then stops identifying a version: two pods claiming the same image may
be running different code, and rolling back means rebuilding rather than
pointing at what ran yesterday.

**Building on a node, or running a registry in the cluster.** Both are faster to
iterate with and neither resembles production. The slow development loop that
comes with building in the pipeline is accepted as the price of having nothing
to throw away later.

**Failing the build on unfixable findings.** Rejected. A Debian base and Pillow
will always carry findings with no fix available, and a gate that is permanently
red is a gate people route around. The policy as written blocks what could have
been fixed and reports what could not.

## Consequences

The first run of the pipeline failed, correctly, and that failure is the main
evidence this record exists.

The image built. The Debian layer reported zero findings across 87 packages. The
Python layer reported 29, of which 5 were critical, every one of them in Pillow
and every one already fixed in 13.0.0. `requirements.in` said `pillow<13.0`. The
cap had been written weeks earlier out of ordinary caution about major versions,
and by the time it mattered it was the only thing standing between the
application and the fix. That is why there are no upper bounds any more.

Reading the advisories rather than just the count produced a second finding that
the scanner could not have reported. They covered TIFF, PDF, FlashPix, GIF,
APNG, metafile and font handling, none of which this product uses. But the
worker called `Image.open` without naming acceptable formats, so the decoder was
chosen by sniffing the bytes, and anyone holding an upload link could put a
crafted TIFF at a key named `.jpg`. Those advisories were reachable. The worker
now accepts JPEG only, checks the object's size before reading it, and caps how
many pixels an image may claim.

Removing the upper bounds immediately produced the risk it creates. Pillow 13
deprecates `getdata`, which the fingerprint function used, and removes it in
Pillow 14 in October 2027. Today that is a warning in the test output. Without
caps, a routine recompile after that date would have taken the removal instead.
It was changed to `get_flattened_data` the same afternoon, which is the
discipline the policy depends on: deprecation warnings get acted on while they
are still warnings.

Running the tests locally before committing produced a third finding. PyJWT
warns that a key shorter than 32 bytes is weak for HS256, and then signs with it
anyway. Nothing prevented a short signing key being sealed into a Secret and
used for a year. The minimum is now enforced in configuration, so a short key
stops the process at startup.

The existing tests were also found to be close to worthless. They fingerprinted
flat colours, where every pixel equals the average, so the result is sixty four
identical bits whatever colour is used and a broken implementation would have
passed. They use gradients now, and assert that two different pictures produce
different fingerprints.

The development loop is slow. Every change to the Dockerfile costs a push and a
wait of minutes, and that is the price of the arrangement rather than a defect
in it.

Nothing has pulled the published image yet, so public visibility is assumed
rather than proven.

## Revisit when

The cluster has somewhere to deploy to, at which point the promotion step is
written and this record gains the part it is currently missing.

A second environment exists, at which point the pull request based promotion
that was chosen and deferred actually gets built.

CI is stable enough to add a second processor architecture, which unblocks the
Graviton decision parked as gap 54 and is roughly twenty percent of the compute
bill in the production design.

The repository ever needs to publish something that genuinely is secret, at
which point the public image decision has to be reopened rather than quietly
extended.

## How this maps to the production architecture

The shape stays the same and the services change. GitHub Actions authenticates
to AWS through OpenID Connect rather than a stored key, so no long lived
credential exists for the pipeline at all. The registry is Elastic Container
Registry, with scanning available in the registry itself in addition to scanning
in the pipeline, and with immutable tags enforced by the registry rather than by
convention, which closes the gap where somebody can overwrite a tag by hand.

The promotion question does not change at all. Something still has to write a
new tag into a manifest, a person still has to approve it for production, and
the recording of what is running still lives in git. That part is the same
whether the cluster is K3s on a laptop or EKS across three availability zones.

The part that gets harder is the lock file. Here there is one architecture and
one Python version, so one compiled file describes the image exactly. Building
for both Intel and Graviton means resolving dependencies that differ by
processor architecture, and a single lock file stops being a complete
description of what is installed.
