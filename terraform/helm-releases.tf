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

resource "helm_release" "sealed_secrets" {
  name       = "sealed-secrets"
  namespace  = "kube-system"
  repository = "https://bitnami.github.io/sealed-secrets"
  chart      = "sealed-secrets"
  version    = "2.20.0"

  max_history = 5

  values = [
    file("${path.module}/../helm/sealed-secrets/values.yaml")
  ]
}

resource "helm_release" "kps" {
  name       = "kps"
  namespace  = "monitoring"
  repository = "https://prometheus-community.github.io/helm-charts"
  chart      = "kube-prometheus-stack"
  version    = "91.4.0"

  max_history = 5

  # Much larger than the others. The default 300 seconds is tight if anything
  # does need to restart.
  timeout = 600

  values = [
    file("${path.module}/../helm/kube-prometheus-stack/values.yaml")
  ]
}

resource "helm_release" "argocd" {
  name       = "argocd"
  namespace  = "argocd"
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argo-cd"
  version    = "10.9.0"

  max_history = 5

  values = [
    file("${path.module}/../helm/argocd/values.yaml")
  ]
}

resource "helm_release" "traefik" {
  name       = "traefik"
  namespace  = "traefik"
  repository = "https://traefik.github.io/charts"
  chart      = "traefik"
  version    = "41.5.0"

  max_history = 5

  values = [
    file("${path.module}/../helm/traefik/values.yaml")
  ]
}