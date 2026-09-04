#!/usr/bin/env bash
# Fault 02: replace the container command with one that exits non-zero.
#
# Expected symptom: new pods enter CrashLoopBackOff. The Deployment's rolling
# update stalls because the new ReplicaSet never becomes ready, so the old
# pods keep serving. The site stays up. That is the readiness probe and the
# rollout strategy doing their job.
#
# Blast radius: deployment/web in the default namespace.

set -euo pipefail

NS=default
DEPLOY=web

usage() {
  echo "usage: $(basename "$0") {break|fix|status}" >&2
  exit 2
}

case "${1:-}" in
  break)
    kubectl -n "$NS" patch deployment "$DEPLOY" -p \
      '{"spec":{"template":{"spec":{"containers":[{"name":"nginx","command":["/bin/sh","-c","echo starting; exit 1"]}]}}}}'
    echo "Fault 02 injected. New pods will crash on start."
    ;;
  fix)
    kubectl -n "$NS" patch deployment "$DEPLOY" -p \
      '{"spec":{"template":{"spec":{"containers":[{"name":"nginx","command":null}]}}}}'
    echo "Fault 02 removed."
    ;;
  status)
    kubectl -n "$NS" get pods -l app=web -o wide
    kubectl -n "$NS" rollout status deployment/"$DEPLOY" --timeout=10s || true
    ;;
  *)
    usage
    ;;
esac