# ADR-0011. A private certificate authority for lab TLS

**Status:** Accepted
**Decided:** 2026-09-11
**Related:** ADR-0010 (load balancer and ingress), ADR-0009 (probes and resource requests)

## In plain language

This is how the lab website gets a padlock in the browser.

A certificate is a file saying "this really is shiftpilot.lab", signed by somebody the
browser already trusts. The usual free source of these will not help, and the reason is
not a technicality: it only signs for real internet addresses it can go and check, and
shiftpilot.lab is a made-up name that exists only on this laptop. A signer that vouched
for names it could not check would be worth nothing.

So the cluster signs its own, and this laptop has been told to trust the cluster.
Companies do exactly this for internal systems, and Amazon sells it as a service.

Two costs, both written down. No other computer will trust these certificates unless
the same file is installed on it by hand. And once one is issued there is no way to
cancel it, which matters because the key that signs them could sign for any website in
the world, not just this one.

## Context

Ingress served plain HTTP. Traffic was unencrypted and no client had any way to verify
that the thing answering for `shiftpilot.lab` was the intended service.

The obvious answer, Let's Encrypt, is not available here, and the reason is structural
rather than a configuration problem.

Let's Encrypt will not sign a certificate until it has proved the requester controls
the name. There are two proofs. **HTTP-01** requires it to reach `http://<name>/` from
the public internet and find a file it specified. **DNS-01** requires a TXT record it
can look up in public DNS.

The lab's name is `shiftpilot.lab`. **`.lab` is not a real top-level domain**, nobody
owns it, no public DNS serves it, and the cluster is not reachable from the internet.
Both proofs are impossible.

That is Let's Encrypt working correctly. A certificate authority that signed for names
the requester could not prove they own would be worthless, and the entire trust model
depends on it refusing.

## Decision

Run a private certificate authority inside the cluster, and trust it on the machines
that need to reach the lab.

**cert-manager v1.21.1**, installed from the upstream manifest.

The chain, defined in `kubernetes/cert-manager/ca.yaml`:

```
selfsigned-bootstrap  (ClusterIssuer, selfSigned)
  └── zp-lab-root-ca  (Certificate, isCA: true, ECDSA P-256, 5 years)
        │             stored in Secret zp-lab-root-ca, cert-manager namespace
        └── zp-lab-ca (ClusterIssuer, ca)
              └── web-tls  (Certificate for shiftpilot.lab, 90 days)
```

The bootstrap issuer exists to solve a chicken-and-egg problem: signing a certificate
requires an authority, and the first authority has nothing above it, so it signs
itself.

Leaf certificates are requested by **annotation** rather than by writing Certificate
objects. `cert-manager.io/cluster-issuer: zp-lab-ca` on an Ingress, alongside a `tls`
block, is picked up by cert-manager's ingress-shim, which creates the Certificate.
Adding TLS to a new service is therefore two lines rather than a new file.

The root certificate is trusted in the Windows **CurrentUser** store, not
**LocalMachine**. It needs no administrator rights and affects one account rather than
every account on the machine.

Traefik redirects all plain HTTP to HTTPS, configured through
`ports.web.http.redirections.entryPoint` in `kubernetes/traefik/values.yaml`.

## Consequences

### Positive

Real TLS with a chain that validates cleanly in a browser, no warnings and no
exceptions.

Renewal is automatic. Leaf certificates last 90 days and cert-manager renews at 60.
A renewal process that runs every two months is one that is known to work, unlike an
annual one that fails silently at the worst moment.

Adding TLS to the next service costs an annotation.

The pattern transfers. This is what organisations run internally for services that
never face the public internet, and it is what AWS sells as AWS Private CA.

### Negative

**There is no revocation, and it cannot be added.** Public authorities publish a
Certificate Revocation List and an OCSP responder, and every real certificate carries
URLs pointing at them. This one publishes neither. If a private key leaks, there is no
way to cancel the certificate that any client will notice, and the only remedy is
removing the root from every trust store by hand.

This is observable: Windows' Schannel refuses the connection with
`CRYPT_E_NO_REVOCATION_CHECK` unless told `--ssl-no-revoke`. Chrome uses its own
verifier and does not hard-fail, which is why the browser is satisfied and curl is not.

**Every client must be told to trust the root, manually.** One laptop is fine. A
second machine, a phone, or a colleague is another manual step each, with no mechanism
to distribute or update it.

**The root private key is a Kubernetes Secret**, which is base64-encoded and **not
encrypted**. Anyone who can read Secrets in the `cert-manager` namespace can mint a
certificate for any name, including real ones like a bank or an email provider, and
any machine trusting this root would accept it. The blast radius of that key is every
machine that trusts it, not just the lab.

**cert-manager holds broad cluster-wide permissions.** The install created twelve
ClusterRoles, and it reads and writes Secrets in every namespace. A compromise of
cert-manager is a compromise of every secret in the cluster.

**cert-manager ships with no resource requests**, exactly like MetalLB. Two of two
third-party installs. Policy written in ADR-0009 governs only the manifests we write
ourselves; a **LimitRange** is what would apply it to software other people wrote, and
this is now the second piece of evidence for adding one.

**The HTTP redirect is a 301**, which browsers cache aggressively and for a long time.
Serving anything over plain HTTP on this hostname later will require clearing site
data on every browser that has visited. A 301 also permits a client to convert a POST
into a GET; Traefik does not offer 308 through this setting.

**The root is valid for five years and there is no rotation plan.** Long-lived roots
are conventional because replacing one means re-trusting it everywhere, which is
precisely why the absence of a plan is a debt rather than a non-issue.

### Measured cost

| Component | Measured 2026-09-11 |
| --- | --- |
| cert-manager controller | 21 MB |
| cert-manager cainjector | 16 MB |
| cert-manager webhook | 10 MB |
| **Total** | **47 MB** |

Cluster workload capacity fell from 2604 MB to 2295 MB. That 309 MB drop is **not**
attributable to cert-manager alone: the 2604 MB reading was taken minutes after a
reboot with cold page caches and was known at the time to be optimistic. The two
readings cannot separate cert-manager's true cost from normal cache warming, so the
40 MB per pod overhead factor from ADR-0010 is left unchanged rather than revised on
weak evidence.

## Alternatives considered

| Option | Why rejected |
| --- | --- |
| Let's Encrypt, HTTP-01 | Requires the name to be publicly resolvable and the cluster publicly reachable. Neither is true, and neither should be |
| Let's Encrypt, DNS-01, with a real domain | **This would work**, and it is the genuine upgrade path. Buy a domain, host it at a provider with an API cert-manager supports, and issue certificates for names that never need to resolve publicly. It removes the revocation gap and the trust-distribution problem entirely. Deferred on cost and on the extra credential to manage, not on merit |
| Self-signed certificate per service, no authority | No chain, so every service must be individually trusted, and nothing renews. Strictly worse than a private CA for more work |
| mkcert | A developer tool that does exactly this on a workstation. Same private-CA trust model and the same weaknesses, but it lives outside Kubernetes and does not renew anything |
| No TLS | The charter requires encryption in transit. Also removes any way to detect that the thing answering is the intended service |

## How this changes on AWS

**The private authority disappears for anything public.** AWS Certificate Manager
issues and renews public certificates at no charge and terminates TLS at the load
balancer, so no certificate ever reaches the cluster. There is no trust store to
distribute, because ACM's certificates chain to authorities every client already
trusts.

**For internal names it does not disappear, it becomes a paid service.** AWS Private
CA is the managed version of what was built here, and it solves the two things this
setup cannot: it publishes revocation information, and it integrates with
distribution mechanisms so clients can be told what to trust.

**DNS stops being manual.** external-dns creates Route 53 records from Ingress
hostnames, which also makes DNS-01 validation trivial.

What transfers is the whole conceptual model: what a certificate asserts, why a
signature from a trusted party is the entire point, the difference between encryption
and identity, why revocation exists, and why a certificate authority's private key is
the most dangerous secret in the system.

## Revisit when

1. **A real domain is acquired.** That single change makes Let's Encrypt DNS-01
   possible and eliminates the revocation gap, the manual trust distribution, and the
   root key risk in one step. It is the highest-value follow-up in this record.
2. **A second machine needs to reach the lab.** Manual trust installation stops being
   tenable quickly.
3. **The root key is suspected compromised**, at which point the absence of revocation
   becomes the immediate problem and every trust store must be cleaned by hand.
4. **A LimitRange is introduced**, which is the mechanism that would have applied
   ADR-0009 to cert-manager and MetalLB.
5. **Anything non-browser needs to consume these certificates**, since Schannel's
   revocation insistence is unlikely to be the only client that objects.
