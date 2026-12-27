#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
action=$1
set -E
trap 'echo "[ERROR] $action failed" >&2' ERR
skip() { echo "[SKIP] $*"; exit 0; }
k() { kubectl --context=k3d-iot --request-timeout=30s "$@"; }
clusters() { k3d cluster list --no-headers; }

restore_github() {
    local repo revision
    repo=$(k apply --dry-run=client -f p3/confs/argocd-application.yaml -o jsonpath='{.spec.source.repoURL}')
    revision=$(GIT_TERMINAL_PROMPT=0 timeout 30 git ls-remote --exit-code "$repo" refs/heads/main | cut -f1)
    [[ "$revision" =~ ^[0-9a-f]{40}$ ]] || return 1
    k apply -f p3/confs/argocd-application.yaml
    k -n argocd annotate application playground argocd.argoproj.io/refresh=hard --overwrite
    local status
    for ((i=0; i<120; i++)); do
        status=$(k -n argocd get application playground -o jsonpath='{.spec.source.repoURL} {.status.sync.comparedTo.source.repoURL} {.status.sync.revision} {.status.sync.status} {.status.health.status}')
        if [[ "$status" == "$repo $repo $revision Synced Healthy" ]]; then
            kubectl --context=k3d-iot -n dev rollout status deployment/playground --timeout=180s
            curl -fsS --max-time 10 http://localhost:8888/
            return
        fi
        sleep 5
    done
    echo "GitHub sync unconfirmed. Keeping GitLab." >&2
    return 1
}

case "$1" in
    stop-p[12]|clean-p[12])
        cd "${1#*-}"
        export VAGRANT_DEFAULT_PROVIDER=libvirt
        if [[ "$1" == stop-* ]]; then
            vagrant halt
        else
            vagrant destroy -f
        fi
        states=$(vagrant status --machine-readable | awk -F, '$3=="state"{print $4}')
        [[ -n "$states" ]]
        while read -r state; do
            [[ "$state" == not_created || ( "$1" == stop-* && "$state" == shutoff ) || ( "$1" == stop-* && "$state" == poweroff ) ]]
        done <<< "$states"
        if [[ "$1" == clean-p1 ]]; then
            [[ $(wc -w <<< "$states") -eq 2 ]]
            rm -f .vagrant/k3s-token
        fi
        ;;
    *)
        list=$(clusters)
        grep -q '^iot[[:space:]]' <<< "$list" || skip "No iot cluster"
        case "$1" in
            stop-p3)
                if ! grep -Eq '^iot[[:space:]]+0/' <<< "$list"; then
                    k3d cluster stop iot
                    list=$(clusters)
                    grep -Eq '^iot[[:space:]]+0/' <<< "$list"
                fi ;;
            clean-p3)
                k3d cluster delete iot
                list=$(clusters)
                if grep -q '^iot[[:space:]]' <<< "$list"; then exit 1; fi ;;
            stop-bonus)
                deploy=$(k -n gitlab get deployment gitlab --ignore-not-found -o name)
                [[ -n "$deploy" ]] || skip "GitLab absent"
                k -n gitlab scale deployment/gitlab --replicas=0
                kubectl --context=k3d-iot -n gitlab wait --for=delete pod -l app=gitlab --timeout=240s ;;
            clean-bonus)
                ns=$(k get ns gitlab --ignore-not-found -o name)
                [[ -n "$ns" ]] || skip "GitLab absent"
                echo "[WARN] After GitHub sync, GitLab and its persistent data will be deleted." >&2
                restore_github
                kubectl --context=k3d-iot delete namespace gitlab --wait --timeout=300s ;;
            *) exit 2 ;;
        esac ;;
esac
echo "[OK] $1 complete"
