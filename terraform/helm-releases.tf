# Helm releases owned by Terraform.
#
# Terraform owns the release. Helm owns the objects inside it. Argo CD owns
# the applications on top. One owner per layer, or they undo each other.
#
# These were all installed by hand and adopted with import blocks, which are
# deleted once they have run. cert-manager and MetalLB went in with kubectl
# apply and are not Helm releases, so they are not here.

resource "helm_release" "blackbox" {
  name       = "blackbox"
  namespace  = "monitoring"
  repository = "https://prometheus-community.github.io/helm-charts"
  chart      = "prometheus-blackbox-exporter"
  version    = "11.19.1"

  # Provider default is 0, keep every revision forever. Helm stores each one
  # in etcd. Five is deliberate.
  max_history = 5

  values = [
    file("${path.module}/../helm/prometheus-blackbox-exporter/values.yaml")
  ]
}