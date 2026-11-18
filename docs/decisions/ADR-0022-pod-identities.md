# ADR-0022. Pod identities, starting with the load balancer controller

**Status:** Accepted
**Decided:** 2026-11-18
**Related:** ADR-0020 (EKS cluster)

## Context

ADR-0020 left a gap: every pod on a worker shares that worker's AWS permissions. Granting
the workers what one pod needs grants it to all of them, including anything compromised.

The load balancer controller forces the issue. On AWS, Kubernetes does not create the load
balancer. A pod reads the Ingress and asks AWS to build one, so that pod needs real power:
create and delete load balancers, register targets, attach certificates, create security
groups.

## Decision

EKS Pod Identity, in `terraform/aws/modules/eks/pod-identity.tf`.

| Resource | Job |
| --- | --- |
| `aws_eks_addon.pod_identity` | the agent that hands credentials to pods |
| `aws_iam_policy.load_balancer_controller` | the permissions |
| `aws_iam_role.load_balancer_controller` | the badge |
| `aws_iam_role_policy_attachment.load_balancer_controller` | ties permissions to badge |
| `aws_eks_pod_identity_association.load_balancer_controller` | names which pods may wear it |

Permissions come from the controller project's published list, copied into
`policies/aws-load-balancer-controller.json` and pinned to release `v2.14.1`.

Planned per environment: production 48, staging 37, development 37. Adds nothing to the
monthly cost.

## Alternatives rejected

| Option | Why not |
| --- | --- |
| Administrative access on the role | A compromised pod empties the account |
| A shorter permission list of our own | Fails at 2am on one missing action after an upgrade, and we own it |
| IRSA | More machinery for the same result; relevant only because existing code uses it |

## Consequences

**Revoking a pod's AWS access is deleting one resource**, not rewriting a policy.
Permissions and the right to use them are separate.

**The list is bounded by tags, not by names**, because the resources do not exist yet. The
controller may only alter what it tagged itself. Four actions on listeners and rules carry
no condition and apply account-wide, so it can stop a load balancer it does not own from
serving.

**Removing an association does not leave a pod powerless.** Credentials fall through to the
worker's role. Pod Identity only helps where an association exists.

**An unattached role is still a loaded one.** Pointing a new ServiceAccount at it is a
one-line change that grants everything, so associations need the same review as the policy.

**250 lines of permissions here were written by somebody else**, and nothing checks them
when the version is bumped.

**AWS's own installation page still documents IRSA.** The request to document Pod Identity
has been open on the project's tracker since v2.7.0, so searching an error will return
answers for the wrong mechanism.

**Only this pod has an identity.** The application has none, and will need one for the
database password and for object storage.

**Never built.** A plan proves the configuration is well formed, not that a load balancer
appears.

## Revisit when

The application is designed, and needs identities of its own.

The controller is upgraded, which means replacing the JSON file and the version variable
together.
