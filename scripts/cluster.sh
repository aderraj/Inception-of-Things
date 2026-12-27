#!/usr/bin/env bash

k() { kubectl --context=k3d-iot "$@"; }

require_cluster_tools() {
  for tool in docker k3d kubectl curl; do
    command -v "$tool" >/dev/null || {
      echo "Missing required tool: $tool" >&2
      return 1
    }
  done
  docker info >/dev/null

  # Fail fast if rootless Docker lacks cgroup v2 cpuset delegation.
  if docker context show 2>/dev/null | grep -qx 'rootless'; then
    local cgroup_ctrl="/sys/fs/cgroup/user.slice/user-$(id -u).slice/user@$(id -u).service/cgroup.controllers"
    if [ -r "$cgroup_ctrl" ] && ! grep -qw cpuset "$cgroup_ctrl"; then
      echo "ERROR: Rootless Docker lacks 'cpuset' cgroup v2 delegation (k3s will crash)." >&2
      echo "       Run 'docker context use default' (after joining 'docker' group) or enable cpuset delegation." >&2
      return 1
    fi
  fi
}

iot_cluster_exists() {
  k3d cluster list --no-headers | awk '$1 == "iot" { found = 1 } END { exit !found }'
}

iot_cluster_running() {
  docker ps --format '{{.Names}}' | grep -Eq '^k3d-iot-server-[0-9]+$'
}

ensure_iot_cluster() {
  if ! iot_cluster_exists; then
    k3d cluster create iot --servers 1 \
      --k3s-arg "--disable=traefik,metrics-server@server:0" \
      --port '8888:30088@server:0' \
      --port '8087:30087@server:0' \
      --port '8090:30090@server:0' \
      --wait --timeout 300s
  elif ! iot_cluster_running; then
    k3d cluster start iot >/dev/null
  fi

  kubectl config use-context k3d-iot >/dev/null
  k wait --for=condition=Ready nodes --all --timeout=300s
}

ensure_argocd() {
  local namespaces_manifest=${1:?namespace manifest is required}
  k apply -f "$namespaces_manifest"


  if ! k get crd applications.argoproj.io >/dev/null 2>&1 || \
     ! k -n argocd get statefulset/argocd-application-controller deployment/argocd-repo-server cm/argocd-cm >/dev/null 2>&1 || \
     ! k get deployment/argocd-server -n argocd >/dev/null 2>&1; then
    local argocd_manifest
    argocd_manifest=$(mktemp)
    curl -fsSL --retry 3 --retry-delay 1 --compressed \
      https://raw.githubusercontent.com/argoproj/argo-cd/v3.6.7/manifests/install.yaml \
      -o "$argocd_manifest"
    k apply -n argocd --server-side --force-conflicts -f "$argocd_manifest"
    rm -f "$argocd_manifest"
  fi

  k wait --for=condition=Established crd/applications.argoproj.io --timeout=120s
  k rollout status deployment/argocd-server -n argocd --timeout=300s

  if [ "$(k -n argocd get cm argocd-cm -o jsonpath='{.data.timeout\.reconciliation}/{.data.timeout\.reconciliation\.jitter}')" != "15s/0s" ]; then
    k -n argocd patch cm argocd-cm --type merge \
      -p '{"data":{"timeout.reconciliation":"15s","timeout.reconciliation.jitter":"0s"}}'
    k -n argocd rollout restart statefulset/argocd-application-controller deployment/argocd-repo-server
  fi

  k -n argocd rollout status statefulset/argocd-application-controller --timeout=300s
  k -n argocd rollout status deployment/argocd-repo-server --timeout=300s
  k -n argocd patch svc argocd-server --type='strategic' \
    -p '{"spec":{"type":"NodePort","ports":[{"name":"https","port":443,"nodePort":30087}]}}'
}

bootstrap_iot_cluster() {
  local namespaces_manifest=${1:?namespace manifest is required}
  require_cluster_tools
  ensure_iot_cluster
  ensure_argocd "$namespaces_manifest"
}
