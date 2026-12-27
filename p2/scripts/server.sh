#!/bin/sh
set -eu

SERVER_IP="$1"

# AlmaLinux 10 requires kernel-modules-extra for br_netfilter (needed by K3s/Flannel).
modprobe br_netfilter 2>/dev/null || {
    dnf install -y -q --setopt=install_weak_deps=False --setopt=max_parallel_downloads=10 "kernel-modules-extra-$(uname -r)"
    modprobe br_netfilter
}
echo "br_netfilter" > /etc/modules-load.d/k3s.conf
printf "net.ipv4.ip_forward = 1\nnet.bridge.bridge-nf-call-iptables = 1\n" > /etc/sysctl.d/99-k3s.conf
sysctl -q -p /etc/sysctl.d/99-k3s.conf

IFACE=$(ip -o -4 addr list | awk -v ip="${SERVER_IP}/" 'index($4, ip) == 1 {print $2; exit}')
[ -n "$IFACE" ] || { echo "ERROR: No interface found for ${SERVER_IP}" >&2; ip -o -4 addr list >&2; exit 1; }

if [ ! -x /usr/local/bin/k3s ]; then
    INSTALLER=$(mktemp)
    trap 'rm -f "$INSTALLER"' EXIT
    curl -fsSL --max-time 30 --retry 3 --retry-delay 1 --output "$INSTALLER" https://get.k3s.io
    INSTALL_K3S_EXEC="server --node-ip=${SERVER_IP} --flannel-iface=${IFACE} --write-kubeconfig-mode=644 --disable=local-storage,metrics-server" \
        sh "$INSTALLER"
fi

WAIT_TIMEOUT=180
deadline=$(($(date +%s) + WAIT_TIMEOUT))
until /usr/local/bin/k3s kubectl --request-timeout=5s get nodes >/dev/null 2>&1; do
    if [ "$(date +%s)" -ge "$deadline" ]; then
        echo "ERROR: Timed out after ${WAIT_TIMEOUT}s waiting for the K3s cluster API" >&2
        echo "K3s service status:" >&2
        systemctl status k3s --no-pager >&2 || true
        echo "Recent K3s logs:" >&2
        journalctl -u k3s --no-pager -n 100 >&2 || true
        echo "Cluster state:" >&2
        /usr/local/bin/k3s kubectl --request-timeout=5s get nodes -o wide >&2 || true
        /usr/local/bin/k3s kubectl --request-timeout=5s get pods -A >&2 || true
        exit 1
    fi
    sleep 1
done

/usr/local/bin/k3s kubectl apply -f /tmp/confs/

for dep in app1 app2 app3; do
    if ! /usr/local/bin/k3s kubectl rollout status "deployment/${dep}" --timeout=180s; then
        echo "ERROR: Deployment ${dep} did not become ready within 180s" >&2
        /usr/local/bin/k3s kubectl --request-timeout=5s get deployment "${dep}" -o wide >&2 || true
        /usr/local/bin/k3s kubectl --request-timeout=5s get pods -o wide >&2 || true
        /usr/local/bin/k3s kubectl --request-timeout=5s describe deployment "${dep}" >&2 || true
        /usr/local/bin/k3s kubectl --request-timeout=5s get events --sort-by=.lastTimestamp >&2 || true
        exit 1
    fi
done

deadline=$(($(date +%s) + WAIT_TIMEOUT))
while ! /usr/local/bin/k3s kubectl --request-timeout=5s get deployment/traefik -n kube-system >/dev/null 2>&1; do
    if [ "$(date +%s)" -ge "$deadline" ]; then
        echo "ERROR: Timed out after ${WAIT_TIMEOUT}s waiting for Traefik" >&2
        /usr/local/bin/k3s kubectl --request-timeout=5s get pods -n kube-system -o wide >&2 || true
        /usr/local/bin/k3s kubectl --request-timeout=5s get events -n kube-system --sort-by=.lastTimestamp >&2 || true
        exit 1
    fi
    sleep 1
done

if ! /usr/local/bin/k3s kubectl rollout status deployment/traefik -n kube-system --timeout=180s; then
    echo "ERROR: Traefik did not become ready within 180s" >&2
    /usr/local/bin/k3s kubectl --request-timeout=5s get deployment/traefik -n kube-system -o wide >&2 || true
    /usr/local/bin/k3s kubectl --request-timeout=5s get pods -n kube-system -o wide >&2 || true
    /usr/local/bin/k3s kubectl --request-timeout=5s describe deployment/traefik -n kube-system >&2 || true
    /usr/local/bin/k3s kubectl --request-timeout=5s get events -n kube-system --sort-by=.lastTimestamp >&2 || true
    exit 1
fi
