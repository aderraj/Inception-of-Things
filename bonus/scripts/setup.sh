#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
BONUS_DIR=$(pwd)
source "$BONUS_DIR/../scripts/cluster.sh"
bootstrap_iot_cluster "$BONUS_DIR/../p3/confs/namespaces.yaml"

k apply -f confs/gitlab.yaml
k -n gitlab scale deployment/gitlab --replicas=1
k -n gitlab patch svc gitlab --type='strategic' \
  -p '{"spec":{"type":"NodePort","ports":[{"name":"http","port":80,"targetPort":80,"nodePort":30090}]}}'
k -n gitlab wait --for=condition=Available deployment/gitlab --timeout=1800s

# Only the two workload manifests belong in GitLab.
revision=$(tar -C ../p3/confs/app -cf - deployment.yaml service.yaml |
  k -n gitlab exec -i deployment/gitlab -- bash -c "$(cat scripts/seed.sh)")
[[ "$revision" =~ ^[0-9a-f]{40}$ ]] || { echo "Missing GitLab commit" >&2; exit 1; }

# Reset Application metadata when switching from another repo (e.g. GitHub) so
# status.history and operationState never look up GitLab commits on GitHub.
# dev workloads stay untouched because the Application has no finalizer.
GITLAB_REPO="http://gitlab.gitlab.svc.cluster.local/root/rmoutaou-iot.git"
CUR_SPEC_REPO="$(k -n argocd get application playground --ignore-not-found -o jsonpath='{.spec.source.repoURL}' )"
CUR_OP_REPO="$(k -n argocd get application playground --ignore-not-found -o jsonpath='{.status.operationState.syncResult.source.repoURL}' )"
if { [ -n "$CUR_SPEC_REPO" ] && [ "$CUR_SPEC_REPO" != "$GITLAB_REPO" ]; } || \
   { [ -n "$CUR_OP_REPO" ] && [ "$CUR_OP_REPO" != "$GITLAB_REPO" ]; }; then
  k -n argocd delete application playground --cascade=orphan --ignore-not-found=true
fi
k apply -f confs/argocd-application.yaml
k -n argocd annotate application playground argocd.argoproj.io/refresh=hard --overwrite
k -n argocd wait application/playground --timeout=900s \
  --for=jsonpath='{.status.sync.revision}'="$revision"
k -n argocd wait application/playground --timeout=900s --for=jsonpath='{.status.sync.status}'=Synced
k -n argocd wait application/playground --timeout=900s --for=jsonpath='{.status.health.status}'=Healthy
k -n dev rollout status deployment/playground --timeout=600s
curl -fsS --retry 30 --retry-connrefused --retry-delay 1 http://localhost:8888/
echo
echo "Argo CD UI: https://localhost:8087"
echo "GitLab UI:  http://localhost:8090"
