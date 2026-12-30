#!/bin/sh
set -eu

SERVER_IP="$1"
WORKER_IP="$2"
TOKEN="$3"

# AlmaLinux 10 requires kernel-modules-extra for br_netfilter (needed by K3s/Flannel).
modprobe br_netfilter 2>/dev/null || {
    dnf install -y -q --setopt=install_weak_deps=False --setopt=max_parallel_downloads=10 "kernel-modules-extra-$(uname -r)"
    modprobe br_netfilter
}
echo "br_netfilter" > /etc/modules-load.d/k3s.conf
printf "net.ipv4.ip_forward = 1\nnet.bridge.bridge-nf-call-iptables = 1\n" > /etc/sysctl.d/99-k3s.conf
sysctl -q -p /etc/sysctl.d/99-k3s.conf

IFACE=$(ip -o -4 addr list | awk -v ip="${WORKER_IP}/" 'index($4, ip) == 1 {print $2; exit}')
[ -n "$IFACE" ] || { echo "ERROR: No interface found for ${WORKER_IP}" >&2; ip -o -4 addr list >&2; exit 1; }

# Download and configure K3s agent while the server boots in parallel.
if [ ! -x /usr/local/bin/k3s ]; then
    INSTALLER=$(mktemp)
    trap 'rm -f "$INSTALLER"' EXIT
    curl -fsSL --max-time 30 --retry 3 --retry-delay 1 --output "$INSTALLER" https://get.k3s.io
    K3S_URL="https://${SERVER_IP}:6443" \
        K3S_TOKEN="$TOKEN" \
        INSTALL_K3S_SKIP_ENABLE=true \
        INSTALL_K3S_SKIP_START=true \
        INSTALL_K3S_EXEC="agent --node-ip=${WORKER_IP} --flannel-iface=${IFACE}" \
        sh "$INSTALLER"
fi

WAIT_TIMEOUT=180
deadline=$(($(date +%s) + WAIT_TIMEOUT))
until curl -skf --max-time 2 "https://${SERVER_IP}:6443/cacerts" >/dev/null 2>&1; do
    if [ "$(date +%s)" -ge "$deadline" ]; then
        echo "ERROR: Timed out after ${WAIT_TIMEOUT}s waiting for K3s API at ${SERVER_IP}:6443" >&2
        echo "Last K3s API probe:" >&2
        curl -skS --max-time 5 "https://${SERVER_IP}:6443/cacerts" >&2 || true
        echo "Worker network state:" >&2
        ip -brief address >&2 || true
        ip route >&2 || true
        exit 1
    fi
    sleep 1
done

systemctl enable --now k3s-agent
