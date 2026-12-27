#!/usr/bin/env bash
set -euo pipefail

ROOT=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT/p2"

SERVER_VM="aderrajS"
P2_IP="192.168.56.110"
MAX_ATTEMPTS=30
RETRY_DELAY_SECONDS=2
SSH_TIMEOUT_SECONDS=15

VAGRANT=(env VAGRANT_DEFAULT_PROVIDER=libvirt vagrant)

check_app2_ready() {
    local output

    output=$(timeout "${SSH_TIMEOUT_SECONDS}s" "${VAGRANT[@]}" ssh "$SERVER_VM" -c \
        "kubectl get deployment/app2 -o jsonpath='{.status.readyReplicas}/{.spec.replicas}'" \
        2>/dev/null || true)

    [[ "$output" == "3/3" ]]
}

check_route() {
    local label="$1"
    local host_header="$2"
    local expected_body="$3"
    local url="$4"
    local response http_code body curl_rc
    local -a curl_args

    curl_args=(
        --silent
        --show-error
        --noproxy '*'
        --connect-timeout 2
        --max-time 5
        --write-out $'\n%{http_code}'
    )
    if [[ -n "$host_header" ]]; then
        curl_args+=(-H "Host: $host_header")
    fi

    if response=$(curl "${curl_args[@]}" "$url" 2>/dev/null); then
        curl_rc=0
    else
        curl_rc=$?
    fi

    http_code="${response##*$'\n'}"
    body="${response%$'\n'*}"

    if (( curl_rc == 0 )) && [[ "$http_code" == "200" ]] && \
        [[ "$body" == *"$expected_body"* ]]; then
        printf 'PASS: %-12s HTTP %s and expected body\n' "$label" "$http_code"
        return 0
    fi

    printf 'WAIT: %-12s HTTP %s (curl=%s)\n' "$label" "${http_code:-none}" "$curl_rc"
    return 1
}

echo "==> Checking p2 app2 readiness and ingress routes"

for attempt in $(seq 1 "$MAX_ATTEMPTS"); do
    app2_ready=0
    routes_ready=0

    if check_app2_ready; then
        app2_ready=1
        echo "PASS: app2 deployment is 3/3 ready."

        routes_ready=1
        check_route "app1.com" "app1.com" "Hello from app1" "http://${P2_IP}/" || routes_ready=0
        check_route "app2.com" "app2.com" "Hello from app2" "http://${P2_IP}/" || routes_ready=0
        check_route "unknown host" "unknown.local" "Hello from app3 (default)" "http://${P2_IP}/" || routes_ready=0
        check_route "direct IP" "" "Hello from app3 (default)" "http://${P2_IP}/" || routes_ready=0
    else
        echo "WAIT: app2 deployment is not 3/3 ready yet."
    fi

    if (( app2_ready && routes_ready )); then
        echo "PASS: p2 checks completed."
        exit 0
    fi

    if (( attempt < MAX_ATTEMPTS )); then
        printf '... retry %d/%d in %ss\n' "$attempt" "$MAX_ATTEMPTS" "$RETRY_DELAY_SECONDS"
        sleep "$RETRY_DELAY_SECONDS"
    fi
done

echo "FAIL: p2 did not satisfy app2 readiness and all HTTP route checks after ${MAX_ATTEMPTS} attempts." >&2
exit 1
