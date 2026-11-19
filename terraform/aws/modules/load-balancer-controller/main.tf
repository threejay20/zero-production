# The controller that turns an Ingress into a real AWS load balancer. AWS does
# not ship it as a managed addon, so it is a Helm chart we install and own.
#
# No service account annotation appears here. Under IRSA the role identifier
# goes on the service account inside the cluster; under pod identity the binding
# lives in AWS, so the cluster side only has to use the agreed name. See
# ADR-0022.
resource "helm_release" "this" {
  name       = "aws-load-balancer-controller"
  repository = "https://aws.github.io/eks-charts"
  chart      = "aws-load-balancer-controller"
  version    = var.chart_version
  namespace  = "kube-system"

  # ADR-0017: the provider default is 0, meaning keep every revision forever.
  max_history = 5

  values = [templatefile("${path.module}/values.yaml.tftpl", {
    cluster_name = var.cluster_name
    region       = var.region
    vpc_id       = var.vpc_id
  })]
}
