# CloudNativePG operator

`operator.yaml` is the upstream release artifact for CloudNativePG 1.31.0,
committed here unchanged.

| | |
| --- | --- |
| Version | 1.31.0 |
| Released | 2026-12-10 |
| Source | `https://raw.githubusercontent.com/cloudnative-pg/cloudnative-pg/release-1.31/releases/cnpg-1.31.0.yaml` |
| SHA-256 | `8c21ba315125dc9b32f7c7e91dd25afd417b13865d5d4b1fd924b3387a404520` |
| Size | 1341200 bytes, 35 objects |
| Namespace | `cnpg-system` |
| Operator image | `ghcr.io/cloudnative-pg/cloudnative-pg:1.31.0` |

## Why 1.31 and not 1.30

1.31 lists Kubernetes 1.37, 1.36 and 1.35 as supported. This cluster is K3s
v1.36.4. The 1.30 line does not include 1.36, so installing it would have meant
running an unsupported combination from the first day, which is the sort of
thing nobody notices until something behaves oddly and the first question is
whether the versions were ever meant to work together.

## Why the file is committed rather than installed by a command

The project's standing rule is that nothing is typed into a node that is not
also captured in the repository. A `kubectl apply` of a remote URL satisfies
neither half: it is not recorded, and what the URL serves can change without
this repository changing.

Committing the file pins it by content. The fingerprint above is checkable, and
an upgrade is a diff somebody reads rather than a URL somebody edits.

The alternative was a Helm chart managed by Terraform, which is how every other
platform component here is installed since ADR-0017. It was not used because the
documentation does not publish a Helm repository address, and an address guessed
from a naming convention is exactly the sort of supply chain assumption this
project is supposed to avoid making.

## What it installs

11 custom resource definitions, 16 cluster roles, 1 cluster role binding,
1 namespace, 1 service account, 1 config map, 1 service, 1 deployment, and
2 webhook configurations.

The operator deployment is a single replica requesting 100 millicores and
100 MB, with a 200 MB limit. It runs as a non-root user, numeric id 10001, with
a read-only root filesystem and all Linux capabilities dropped.

## Updating it

```
curl -sS -o operator.yaml \
  https://raw.githubusercontent.com/cloudnative-pg/cloudnative-pg/release-1.NN/releases/cnpg-1.NN.P.yaml
sha256sum operator.yaml
```

Update the table above, read the diff, and check the release notes for the new
minor version's supported Kubernetes range before committing. Upgrading the
operator is not the same as upgrading PostgreSQL: the databases it manages keep
running, and their version is set in their own manifest.
