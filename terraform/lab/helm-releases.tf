# Helm releases owned by Terraform.
#
# Terraform owns the release. Helm owns the objects inside it. Argo CD owns
# the applications on top. One owner per layer, or they undo each other.
#
# These were all installed by hand and adopted with import blocks. cert-manager
# and MetalLB went in with kubectl apply and are not Helm releases, so they are
# not here. See ADR-0017.

locals {
  # One row per release. Everything that DIFFERS lives here. Everything they
  # SHARE lives in the single resource below.
  #
  # values_dir is written out rather than derived from the chart name, because
  # four of the five match and argocd does not. A rule with an exception hidden
  # inside an expression is worse than five plain values.
  releases = {
    blackbox = {
      namespace  = "monitoring"
      repository = "https://prometheus-community.github.io/helm-charts"
      chart      = "prometheus-blackbox-exporter"
      version    = "11.19.1"
      values_dir = "prometheus-blackbox-exporter"
      timeout    = 300
    }

    "sealed-secrets" = {
      namespace  = "kube-system"
      repository = "https://bitnami.github.io/sealed-secrets"
      chart      = "sealed-secrets"
      version    = "2.20.0"
      values_dir = "sealed-secrets"
      timeout    = 300
    }

    kps = {
      namespace  = "monitoring"
      repository = "https://prometheus-community.github.io/helm-charts"
      chart      = "kube-prometheus-stack"
      version    = "91.4.0"
      values_dir = "kube-prometheus-stack"
      # Much larger than the others. 300 seconds is tight if anything restarts.
      timeout = 600
    }

    argocd = {
      namespace  = "argocd"
      repository = "https://argoproj.github.io/argo-helm"
      chart      = "argo-cd"
      version    = "10.9.0"
      values_dir = "argocd"
      timeout    = 300
    }

    traefik = {
      namespace  = "traefik"
      repository = "https://traefik.github.io/charts"
      chart      = "traefik"
      version    = "41.5.0"
      values_dir = "traefik"
      timeout    = 300
    }
  }
}

resource "helm_release" "platform" {
  for_each = local.releases

  name       = each.key
  namespace  = each.value.namespace
  repository = each.value.repository
  chart      = each.value.chart
  version    = each.value.version
  timeout    = each.value.timeout

  # Provider default is 0, keep every revision forever. Helm stores each one in
  # etcd. Five is deliberate. Written once now rather than five times.
  max_history = 5

  # Two levels up, because this configuration lives at terraform/lab/ and the
  # values files live at the repository root. Relative on purpose, so it works
  # on a machine that is not this laptop.
  values = [
    file("${path.module}/../../helm/${each.value.values_dir}/values.yaml")
  ]
}

# Same releases, new names. Without these, Terraform sees five names gone and
# five new ones and plans to uninstall and reinstall the entire platform.
moved {
  from = helm_release.blackbox
  to   = helm_release.platform["blackbox"]
}

moved {
  from = helm_release.sealed_secrets
  to   = helm_release.platform["sealed-secrets"]
}

moved {
  from = helm_release.kps
  to   = helm_release.platform["kps"]
}

moved {
  from = helm_release.argocd
  to   = helm_release.platform["argocd"]
}

moved {
  from = helm_release.traefik
  to   = helm_release.platform["traefik"]
}