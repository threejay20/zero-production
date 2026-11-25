# What Karpenter is allowed to build. Two Kubernetes objects, shipped as a
# local Helm chart rather than created directly by Terraform. Chart.yaml in
# the chart folder explains why. See ADR-0024.
#
# This release has to come after the Karpenter release, because that is what
# teaches the cluster what a NodePool and an EC2NodeClass are. Nothing here
# references the controller, so the caller states that order with depends_on.
resource "helm_release" "this" {
  name      = "karpenter-capacity"
  chart     = "${path.module}/chart"
  namespace = "kube-system"

  # ADR-0017: the provider default is 0, meaning keep every revision forever.
  max_history = 5

  values = [yamlencode({
    clusterName      = var.cluster_name
    environment      = var.environment
    nodeClassName    = "default"
    nodeRoleName     = var.node_role_name
    amiId            = var.node_ami_id
    consolidateAfter = var.consolidate_after
    expireAfter      = var.expire_after

    # Renamed on the way through. Terraform's convention is underscores and
    # Helm's is camel case, and the chart reads these keys literally, so a
    # mismatch here would render a NodePool with empty fields rather than fail.
    nodePools = [for p in var.node_pools : {
      name         = p.name
      weight       = p.weight
      capacityType = p.capacity_type
      cpuLimit     = p.cpu_limit
    }]
  })]
}
