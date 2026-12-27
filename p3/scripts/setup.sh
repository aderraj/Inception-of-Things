#!/usr/bin/env bash
set -euo pipefail
P3_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
source "$P3_DIR/../scripts/cluster.sh"
bootstrap_iot_cluster "$P3_DIR/confs/namespaces.yaml"

# Argo CD deploys the application's Deployment and Service from GitHub.
k apply -f "$P3_DIR/confs/argocd-application.yaml"
k wait --for=jsonpath='{.status.sync.status}'=Synced \
  application/playground -n argocd --timeout=600s
k wait --for=jsonpath='{.status.health.status}'=Healthy \
  application/playground -n argocd --timeout=600s
k rollout status deployment/playground -n dev --timeout=300s

k get applications -n argocd
k get pods,services -n dev
curl -fsS --retry 30 --retry-connrefused --retry-delay 1 http://localhost:8888
echo
echo "Argo CD UI: https://localhost:8087"
