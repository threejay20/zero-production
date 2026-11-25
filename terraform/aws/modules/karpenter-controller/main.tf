# The Karpenter controller. The AWS side of Karpenter, its permissions, its
# interruption queue and its discovery tags, is in modules/karpenter, applied
# with the environment. This is the half that runs inside the cluster, so it
# lives in the platform layer with the load balancer controller and for the
# same reason. See ADR-0023 and ADR-0024.
#
# The chart is held in an OCI registry rather than a classic Helm repository.
# The provider's form for that is the registry URL in repository and the bare
# chart name in chart. public.ecr.aws serves this chart anonymously, so no
# credentials appear here.
resource "helm_release" "this" {
  name       = "karpenter"
  repository = "oci://public.ecr.aws/karpenter"
  chart      = "karpenter"
  version    = var.chart_version
  namespace  = "kube-system"

  # ADR-0017: the provider default is 0, meaning keep every revision forever.
  max_history = 5

  values = [templatefile("${path.module}/values.yaml.tftpl", {
    cluster_name       = var.cluster_name
    interruption_queue = var.interruption_queue_name
  })]
}
