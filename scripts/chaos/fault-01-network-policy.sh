#!/usr/bin/env bash
# Fault 01: deny all ingress to the web pods with a NetworkPolicy.
#
# Expected symptom: HTTP requests to the web Service and to the pod IPs fail.
# In THIS cluster they fail with "connection refused", not a timeout, because
# K3s uses kube-router for NetworkPolicy and kube-router REJECTs rather than
# DROPs. On Calico or Cilium the same policy produces a timeout.
#
# Blast radius: pods labelled app=web in the default namespace. Nothing else.

set -euo pipefail

NS=default
POLICY=zp-break-c

usage() {
  echo "usage: $(basename "$0") {break|fix|status}" >&2
  exit 2
}

case "${1:-}" in
  break)
    kubectl -n "$NS" apply -f - <<'YAML'
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: zp-break-c
  labels:
    zp.fault: "01"
spec:
  podSelector:
    matchLabels:
      app: web
  policyTypes:
    - Ingress
YAML
    echo "Fault 01 injected. Ingress to app=web is now denied."
    ;;
  fix)
    kubectl -n "$NS" delete networkpolicy "$POLICY" --ignore-not-found
    echo "Fault 01 removed."
    ;;
  status)
    kubectl -n "$NS" get networkpolicy -l zp.fault=01
    ;;
  *)
    usage
    ;;
esac