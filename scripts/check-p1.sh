#!/usr/bin/env bash
set -euo pipefail

ROOT=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT/p1"

SERVER_VM="aderrajS"
WORKER_VM="aderrajSW"
SERVER_IP="192.168.56.110"
WORKER_IP="192.168.56.111"
TIMEOUT_SECONDS=180
SSH_TIMEOUT_SECONDS=15

VAGRANT=(env VAGRANT_DEFAULT_PROVIDER=libvirt vagrant)
deadline=$((SECONDS + TIMEOUT_SECONDS))
last_cluster_output=""

echo "==> Checking p1 VMs and K3s nodes (timeout: ${TIMEOUT_SECONDS}s)"

while (( SECONDS < deadline )); do
    remaining=$((deadline - SECONDS))
    ssh_timeout=$SSH_TIMEOUT_SECONDS
    (( ssh_timeout > remaining )) && ssh_timeout=$remaining

    server_ok=0
    worker_ok=0
    cluster_ok=0

    if timeout "${ssh_timeout}s" "${VAGRANT[@]}" ssh "$SERVER_VM" -c \
        "ip -4 addr | grep -qw '$SERVER_IP'" >/dev/null 2>&1; then
        server_ok=1
    fi

    if (( SECONDS < deadline )); then
        remaining=$((deadline - SECONDS))
        ssh_timeout=$SSH_TIMEOUT_SECONDS
        (( ssh_timeout > remaining )) && ssh_timeout=$remaining
        if timeout "${ssh_timeout}s" "${VAGRANT[@]}" ssh "$WORKER_VM" -c \
            "ip -4 addr | grep -qw '$WORKER_IP'" >/dev/null 2>&1; then
            worker_ok=1
        fi
    fi

    if (( server_ok && worker_ok && SECONDS < deadline )); then
        remaining=$((deadline - SECONDS))
        ssh_timeout=$SSH_TIMEOUT_SECONDS
        (( ssh_timeout > remaining )) && ssh_timeout=$remaining
        cluster_check=$(cat <<'EOF'
nodes=$(kubectl get nodes -o wide --no-headers)
printf '%s\n' "$nodes"
printf '%s\n' "$nodes" | awk '
{
    name = tolower($1)
    ready = ($2 ~ /^Ready/)
    role = tolower($3)
    if (name == "aderrajs" && ready && $6 == "192.168.56.110" &&
        (index(role, "control-plane") || index(role, "master")))
        server = 1
    if (name == "aderrajsw" && ready && $6 == "192.168.56.111")
        worker = 1
}
END { exit !(server && worker) }'
EOF
        )
        if last_cluster_output=$(timeout "${ssh_timeout}s" "${VAGRANT[@]}" ssh \
            "$SERVER_VM" -c "$cluster_check" 2>&1); then
            cluster_ok=1
        fi
    fi

    if (( server_ok && worker_ok && cluster_ok )); then
        echo "PASS: ${SERVER_VM} (${SERVER_IP}) and ${WORKER_VM} (${WORKER_IP}) are reachable."
        echo "PASS: K3s reports both nodes Ready and ${SERVER_VM} as control-plane."
        exit 0
    fi

    printf '... waiting (server=%s worker=%s cluster=%s)\n' \
        "$server_ok" "$worker_ok" "$cluster_ok"
    (( SECONDS >= deadline )) && break
    sleep 2
done

echo "FAIL: p1 did not become ready within ${TIMEOUT_SECONDS}s." >&2
if [[ -n "$last_cluster_output" ]]; then
    echo "Last kubectl output:" >&2
    printf '%s\n' "$last_cluster_output" >&2
fi
exit 1
