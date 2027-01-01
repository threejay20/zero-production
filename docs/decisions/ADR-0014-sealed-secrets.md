# ADR-0014. Sealed Secrets for storing passwords in the repository

**Status:** Accepted
**Decided:** 2026-09-13
**Related:** ADR-0011 (private certificate authority), ADR-0013 (GitOps with Argo CD)

## Context

ADR-0013 recorded the gap plainly: the repository credentials cannot live in the
repository, and until something changes, any secret this cluster needs is applied by hand
and is outside the GitOps model entirely.

**A Kubernetes Secret is not encrypted.** Its values are base64, which is an encoding that
lets binary data survive being carried around. Anyone who can read the object can read the
password. This was observed directly when the certificate authority's public certificate
was pulled out of a Secret with `kubectl` and read with no key of any kind.

Git makes the exposure permanent. A secret committed and then deleted in a later commit
remains in the history, and the only real remedy is rotating it and rewriting history.

## Decision

**Sealed Secrets**, chart 2.20.0, controller 0.40.0, in `kube-system`. Values in
`helm/sealed-secrets/values.yaml`.

The controller generates an asymmetric key pair and keeps the private half in the cluster.
`kubeseal` on the workstation fetches the public half and encrypts a Secret into a
`SealedSecret`, which is safe to publish. The controller watches for those and produces
real Secrets from them.

**The image comes from GitHub's registry, not Docker Hub.** The chart defaults to
`docker.io/bitnami/sealed-secrets-controller`. Bitnami wound down its free Docker Hub
catalogue in August 2025, moving most images to an archive that receives no updates. The
project publishes the same image to `ghcr.io/bitnami/sealed-secrets-controller`, which is
also where it signs them. Whether the Docker Hub copy is still current was not determined
from documentation, so the GitHub one was set explicitly.

**`kubeseal` was verified by checksum before use.** The published SHA-256 fingerprint was
compared against the downloaded file. **That proves integrity in transit and nothing
more**: it does not prove the project is trustworthy, and it would not help against an
attacker who could publish both the file and the checksum. The `.sig` signature files
alongside are the stronger check and were not used.

**Encrypted files end `.sealed.yaml`**, and the `.gitignore` exception is written against
that suffix. The convention carries the safety.

The controller's private key is backed up to `dev/_local-secrets/`, outside the repository.

## Alternatives rejected

| Option | Why not |
| --- | --- |
| SOPS with age or GPG | Encrypts files with a key you hold, and is widely used. Rejected because Argo CD cannot decrypt SOPS files without a plugin, which means a custom image or a sidecar, and that is a substantial complication for the same outcome |
| External Secrets Operator with HashiCorp Vault | The closest thing to the AWS pattern and the right answer at scale: secrets in a real manager with access control, audit logging and rotation. Rejected on memory, Vault alone budgeted at 200 MB against 1.9 GB of headroom. Deferred rather than dismissed |
| External Secrets Operator with a cloud provider | Requires a cloud secrets store, and there is no AWS account attached to this cluster |
| Keep applying secrets by hand | The status quo. Works, and means no secret is ever reviewed, versioned or recoverable, and nobody can say which secrets a cluster is supposed to have |
| Encrypting Secrets at rest in etcd | Solves a different problem: it protects secrets if someone steals the disk. It does nothing about getting a secret into the repository safely. Worth doing as well, not instead |

## Consequences

**Real secrets can now live in the repository.** Demonstrated end to end: a 24-character
password generated at random, never displayed, never written to disk in readable form,
encrypted through a pipe, committed, pushed, delivered by Argo CD, decrypted by the
controller, and compared back against the original in memory. It matched.

**The plaintext never touches disk.** `kubectl create secret --dry-run=client -o yaml`
builds the object without contacting the cluster, and the output is piped straight into
`kubeseal`. There is no moment where an unencrypted secret sits in a file waiting to be
committed by accident.

**Encryption is bound to the namespace and the name, not merely labelled with them.**
Tested by taking the sealed file, changing only the namespace, and applying it: the object
was created and the controller refused it with `no key could decrypt secret`. Someone who
copies a sealed file out of the repository cannot apply it into a namespace they control
and read the contents.

**It fails loudly.** That refusal appeared in the object's status, in a Warning event, and
in plain English. **A security control that fails silently is worse than none**, because it
leaves you believing something was delivered.

**The controller's private key is now a single point of catastrophe.** Lose it and every
sealed file in the repository is permanently unreadable. Leak it and every secret ever
committed is readable, including from history.

**The backup is on the same disk as the cluster.** `dev/_local-secrets/` is on the laptop
that runs the virtual machines, so a disk failure takes both. In a real organisation this
goes into a separate secrets manager with its own access control and audit log, and the
restore is tested. Here it is neither separate nor tested.

**There is no key rotation plan.** The controller rotates its key periodically for new
secrets, but existing sealed files are not re-encrypted and old keys are kept forever so
they can still be decrypted. The set of keys that must be protected grows, and none of it
is tracked.

**The bootstrap is unchanged.** Argo CD's repository key still cannot be sealed, because
the sealed file would live in the repository Argo CD cannot read without it. **Some secret
is always applied by hand first.** Inherent, not a shortcoming of the tool.

**Sealed files do not transfer between clusters.** Rebuilding means either restoring the
key backup first or re-sealing every secret, so the rebuild runbook that does not yet exist
has one more step that must happen in the right order.

**The `.gitignore` exception was wrong on the first attempt**, and the error is worth
recording. `*secrets*` matched the *directory name*, never the filenames inside it.
Un-ignoring the directory so git would look inside it therefore un-ignored everything in
it, and the line intended to restrict that to encrypted files had no effect. A
deliberately-created plaintext file proved it. The fix is three lines: un-ignore the
directory, re-ignore its contents, then un-ignore the specific safe files. The comment
block in `.gitignore` explains this so the next edit does not reintroduce it.

**`.gitignore` protects nothing once a file is tracked.** Adding a committed file to the
ignore rules does not untrack it and does not remove it from history.

| Component | Measured 2026-09-13 |
| --- | --- |
| sealed-secrets-controller | **10 MB** |

Node-level capacity went from 1858 MB to 1904 MB across this install, an apparent *gain* of
46 MB while adding a pod. Nothing was freed; page cache moved between the two readings by
more than the component costs. **The node-level measurement method cannot resolve a
component this small**, and its noise floor is near 50 MB. A reason not to refine the 75 MB
per-pod planning figure from small installations.

## How this maps to the production architecture

Sealed Secrets largely disappears. The usual pattern is the External Secrets Operator
reading from **AWS Secrets Manager** or **Parameter Store**, with the cluster
authenticating through a pod identity rather than holding any key at all.

That removes every negative above. There is no private key to lose, because the cluster
proves its identity instead of holding a secret. Rotation is a feature of the secrets
manager. Access is audited, per-secret and per-caller. And secrets are not bound to one
cluster, so a rebuild does not require restoring a key first.

The reasoning is the same at both scales: why a Kubernetes Secret is not a safe place to
put something on its own, why plaintext must never reach a file, why encryption scoped to a
name and namespace beats encryption that is not, and why the thing that holds the key is
the thing you protect hardest.

## Revisit when

Vault or a cloud secrets manager becomes affordable, which removes the key-custody problem
entirely and is the direction this should eventually go.

The cluster is rebuilt. The key backup must be restored before any sealed secret can be
delivered, and that ordering belongs in a rebuild runbook that does not exist.

A second cluster needs the same secrets, since sealed files do not transfer.

Key rotation is considered, at which point the growing set of retained old keys needs a
policy.

The backup location is reviewed. **Same disk as the cluster is the weakest part of this
decision.**
