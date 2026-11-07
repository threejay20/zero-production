data "kubernetes_service" "traefik" {
  metadata {
    name      = "traefik"
    namespace = "traefik"
  }
}

output "traefik_address" {
  value = data.kubernetes_service.traefik.status[0].load_balancer[0].ingress[0].ip
}