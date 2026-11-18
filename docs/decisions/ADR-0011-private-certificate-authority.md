# ADR-0011. A private certificate authority for lab TLS

**Status:** Accepted
**Decided:** 2026-09-11
**Related:** ADR-0009 (probes and resource requests), ADR-0010 (load balancer and ingress)

## Context

Ingress served plain HTTP. Traffic was unencrypted and no client had any way to verify that
the thing answering for `shiftpilot.lab` was the intended service.

The obvious answer, Let's Encrypt, is unavailable here for a structural reason rather than
a configuration one.

Let's Encrypt will not sign until it has proved the requester controls the name. **HTTP-01**
requires it to reach `http://<name>/` from the public internet and find a file it
specified. **DNS-01** requires a TXT record it can look up in public DNS.

`.lab` is not a real top-level domain. Nobody owns it, no public DNS serves it, and the
cluster is not reachable from the internet. Both proofs are impossible.

**That is Let's Encrypt working correctly.** An authority that signed for names the
requester could not prove they own would be worthless, and the entire trust model depends
on it refusing.

## Decision

Run a private certificate authority inside the cluster and trust it on the machines that
need to reach the lab. **cert-manager v1.21.1**, from the upstream manifest.

The chain, in `kubernetes/cert-manager/ca.yaml`:

```
selfsigned-bootstrap  (ClusterIssuer, selfSigned)
  └── zp-lab-root-ca  (Certificate, isCA: true, ECDSA P-256, 5 years)
        │             stored in Secret zp-lab-root-ca, cert-manager namespace
        └── zp-lab-ca (ClusterIssuer, ca)
              └── web-tls  (Certificate for shiftpilot.lab, 90 days)
```

The bootstrap issuer exists to solve a chicken-and-egg problem: signing requires an
authority, and the first authority has nothing above it, so it signs itself.

Leaf certificates are requested by **annotation** rather than by writing Certificate
objects. `cert-manager.io/cluster-issuer: zp-lab-ca` on an Ingress, alongside a `tls`
block, is picked up by cert-manager's ingress-shim. Adding TLS to a new service is two
lines rather than a new file.

The root is trusted in the Windows **CurrentUser** store, not **LocalMachine**: no
administrator rights, and it affects one account rather than every account on the machine.
Traefik redirects all plain HTTP to HTTPS.

## Alternatives rejected

| Option | Why not |
| --- | --- |
| Let's Encrypt, HTTP-01 | Requires the name to be publicly resolvable and the cluster publicly reachable. Neither is true, and neither should be |
| Let's Encrypt, DNS-01, with a real domain | **This would work**, and it is the genuine upgrade path. Buy a domain, host it where cert-manager has an API, and issue for names that never resolve publicly. It removes the revocation gap and the trust-distribution problem entirely. Deferred on cost and on one more credential to manage, not on merit |
| Self-signed certificate per service, no authority | No chain, so every service must be trusted individually, and nothing renews. Strictly worse for more work |
| mkcert | Same private-CA trust model and the same weaknesses, but it lives outside Kubernetes and renews nothing |
| No TLS | The charter requires encryption in transit, and it removes any way to detect that the thing answering is the intended service |

## Consequences

**Real TLS with a chain that validates cleanly in a browser**, no warnings and no
exceptions. Adding TLS to the next service costs an annotation.

**Renewal is automatic.** Leaves last 90 days and cert-manager renews at 60. **A renewal
process that runs every two months is one that is known to work**, unlike an annual one
that fails silently at the worst moment.

**There is no revocation, and it cannot be added.** Public authorities publish a revocation
list and an OCSP responder, and every real certificate carries URLs pointing at them. This
one publishes neither. If a private key leaks there is no way to cancel the certificate
that any client will notice, and the only remedy is removing the root from every trust
store by hand.

Observable: Windows' Schannel refuses with `CRYPT_E_NO_REVOCATION_CHECK` unless told
`--ssl-no-revoke`, while Chrome uses its own verifier and does not hard-fail. **The browser
is satisfied and curl is not.**

**Every client must be told to trust the root, by hand.** One laptop is fine. A second
machine, a phone or a colleague is another manual step each, with no mechanism to
distribute or update it.

**The root private key is a Kubernetes Secret**, which is base64-encoded and **not
encrypted**. Anyone who can read Secrets in the `cert-manager` namespace can mint a
certificate for any name, including real ones like a bank or an email provider, and any
machine trusting this root would accept it. **The blast radius of that key is every machine
that trusts it, not just the lab.**

**cert-manager holds broad cluster-wide permissions.** The install created twelve
ClusterRoles and it reads and writes Secrets in every namespace, so a compromise of
cert-manager is a compromise of every secret in the cluster.

**cert-manager ships with no resource requests**, exactly like MetalLB. Two of two
third-party installs. ADR-0009 governs only manifests written here; a **LimitRange** is
what would apply it to software other people wrote, and this is the second piece of
evidence for adding one.

**The HTTP redirect is a 301**, which browsers cache aggressively and for a long time.
Serving plain HTTP on this hostname later will require clearing site data on every browser
that has visited. A 301 also permits a client to convert a POST into a GET; Traefik does
not offer 308 through this setting.

**The root is valid for five years with no rotation plan.** Long-lived roots are
conventional because replacing one means re-trusting it everywhere, which is precisely why
the absence of a plan is a debt rather than a non-issue.

| Component | Measured 2026-09-11 |
| --- | --- |
| cert-manager controller | 21 MB |
| cert-manager cainjector | 16 MB |
| cert-manager webhook | 10 MB |
| **Total** | **47 MB** |

Cluster capacity fell from 2604 MB to 2295 MB. That 309 MB drop is **not** attributable to
cert-manager alone: the 2604 MB reading was taken minutes after a reboot with cold page
caches and was known at the time to be optimistic. The two readings cannot separate
cert-manager's true cost from cache warming, so the 40 MB per pod overhead factor from
ADR-0010 is left unchanged rather than revised on weak evidence.

## How this maps to the production architecture

**The private authority disappears for anything public.** AWS Certificate Manager issues
and renews public certificates at no charge and terminates TLS at the load balancer, so no
certificate ever reaches the cluster, and there is no trust store to distribute.

**For internal names it does not disappear, it becomes a paid service.** AWS Private CA is
the managed version of what was built here, and it solves the two things this setup cannot:
it publishes revocation information, and it integrates with distribution mechanisms so
clients can be told what to trust.

**DNS stops being manual.** external-dns creates Route 53 records from Ingress hostnames,
which also makes DNS-01 validation trivial.

The model is identical at both scales: what a certificate asserts, why a signature from a
trusted party is the entire point, the difference between encryption and identity, why
revocation exists, and why a certificate authority's private key is the most dangerous
secret in the system.

## Revisit when

**A real domain is acquired.** That single change makes Let's Encrypt DNS-01 possible and
eliminates the revocation gap, the manual trust distribution and the root key risk in one
step. The highest-value follow-up in this record.

A second machine needs to reach the lab, at which point manual trust installation stops
being tenable.

The root key is suspected compromised, at which point the absence of revocation becomes the
immediate problem and every trust store must be cleaned by hand.

A LimitRange is introduced, which is the mechanism that would have applied ADR-0009 to
cert-manager and MetalLB.

Anything non-browser needs to consume these certificates, since Schannel's revocation
insistence is unlikely to be the only client that objects.
