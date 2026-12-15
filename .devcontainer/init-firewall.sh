#!/usr/bin/env bash
# Default-deny egress firewall for the MIRA agent container.
#
# Allowed out of the container:
#   * loopback and the lab interface mira-lab0 (lab addresses in 198.18.0.0/15 are local, so lab
#     traffic never leaves the container);
#   * DNS to the resolvers in /etc/resolv.conf;
#   * HTTPS (TCP 443) to GitHub (api.github.com/meta) and the hosts in allowed-domains.txt.
# Everything else is rejected, including ICMP and SNMP to real networks, 198.18.0.0/15 on any
# other interface, and the Docker host. VS Code reaches the container through docker exec, not
# through the network, so the editor does not need a rule here.
# IPv6 is limited to loopback. If IPv6 is configured but ip6tables does not work, the script fails.
#
# Every rejected IPv4 destination (address, protocol and port) is recorded in the ipset
# mira-blocked, so you can check what the firewall stopped: sudo /usr/local/bin/mira-fw-blocked.sh.
# The kernel log is not used: containers usually cannot write to it or read it.
# The record lasts until the container stops. Rerunning this script keeps it.
#
# Runs as root from postStartCommand. Run again with sudo to refresh resolved addresses.
set -euo pipefail
IFS=$'\n\t'

DOMAINS_FILE=/usr/local/etc/mira/allowed-domains.txt
LAB_RANGE=198.18.0.0/15
SET=mira-allowed
BLOCKED=mira-blocked

log() { echo "init-firewall: $*"; }

# Keep Docker's embedded DNS rules (127.0.0.11) before flushing the nat table.
docker_dns_rules=$(iptables-save -t nat | grep "127\.0\.0\.11" || true)

# Fail closed while rebuilding: drop by default from the first moment.
iptables -P INPUT DROP
iptables -P FORWARD DROP
iptables -P OUTPUT DROP
iptables -F
iptables -X
iptables -t nat -F
iptables -t nat -X
iptables -t mangle -F
iptables -t mangle -X
ipset destroy "$SET" 2>/dev/null || true
ipset create "$BLOCKED" hash:ip,port -exist

if [ -n "$docker_dns_rules" ]; then
    iptables -t nat -N DOCKER_OUTPUT 2>/dev/null || true
    iptables -t nat -N DOCKER_POSTROUTING 2>/dev/null || true
    echo "$docker_dns_rules" | xargs -L 1 iptables -t nat
fi

# Loopback and the lab interface.
iptables -A INPUT -i lo -j ACCEPT
iptables -A OUTPUT -o lo -j ACCEPT
iptables -A INPUT -i mira-lab0 -j ACCEPT
iptables -A OUTPUT -o mira-lab0 -j ACCEPT
# The lab range never leaves through another interface.
iptables -A OUTPUT -d "$LAB_RANGE" -j SET --add-set "$BLOCKED" dst,dst
iptables -A OUTPUT -d "$LAB_RANGE" -j REJECT --reject-with icmp-net-unreachable

iptables -A INPUT -m state --state ESTABLISHED,RELATED -j ACCEPT
iptables -A OUTPUT -m state --state ESTABLISHED,RELATED -j ACCEPT

# DNS only to the configured resolvers.
while read -r ns; do
    case "$ns" in *:*) continue ;; esac
    iptables -A OUTPUT -p udp -d "$ns" --dport 53 -j ACCEPT
    iptables -A OUTPUT -p tcp -d "$ns" --dport 53 -j ACCEPT
done < <(awk '/^nameserver/ {print $2}' /etc/resolv.conf)

ipset create "$SET" hash:net

# Temporary rule so the GitHub address list can be fetched under the drop policy.
for ip in $(dig +short +time=3 +tries=2 A api.github.com | grep -E '^[0-9.]+$'); do
    ipset add "$SET" "$ip" -exist
done
iptables -A OUTPUT -p tcp --dport 443 -m set --match-set "$SET" dst -j ACCEPT

log "fetching GitHub address ranges"
meta=$(curl -fsS --connect-timeout 10 https://api.github.com/meta)
echo "$meta" | jq -e '.web and .api and .git' >/dev/null || { log "unexpected api.github.com/meta response"; exit 1; }
while read -r cidr; do
    ipset add "$SET" "$cidr" -exist
done < <(echo "$meta" | jq -r '(.web + .api + .git)[] | select(contains(":") | not)' | aggregate -q)

log "resolving allowed domains"
while read -r line; do
    domain="${line%%#*}"
    domain="$(echo "$domain" | tr -d '[:space:]')"
    [ -z "$domain" ] && continue
    ips=$(dig +short +time=3 +tries=2 A "$domain" | grep -E '^[0-9.]+$' || true)
    if [ -z "$ips" ]; then
        log "WARNING: $domain did not resolve, skipped"
        continue
    fi
    for ip in $ips; do
        ipset add "$SET" "$ip" -exist
    done
done < "$DOMAINS_FILE"

iptables -A OUTPUT -j SET --add-set "$BLOCKED" dst,dst
iptables -A OUTPUT -j REJECT --reject-with icmp-admin-prohibited

# IPv6: loopback only. Fail closed when IPv6 has a non-loopback address but cannot be filtered.
if command -v ip6tables >/dev/null 2>&1 && ip6tables -L >/dev/null 2>&1; then
    ip6tables -P INPUT DROP
    ip6tables -P FORWARD DROP
    ip6tables -P OUTPUT DROP
    ip6tables -F
    ip6tables -X
    ip6tables -A INPUT -i lo -j ACCEPT
    ip6tables -A OUTPUT -o lo -j ACCEPT
elif ip -6 addr show scope global 2>/dev/null | grep -q inet6; then
    log "FAILED: IPv6 is configured but ip6tables does not work, so IPv6 traffic would be unfiltered"
    exit 1
fi

log "verifying"
if curl -fsS --connect-timeout 5 https://example.com >/dev/null 2>&1; then
    log "FAILED: example.com is reachable"
    exit 1
fi
if ping -c 1 -W 2 1.1.1.1 >/dev/null 2>&1; then
    log "FAILED: ICMP leaves the container"
    exit 1
fi
if ! curl -fsS --connect-timeout 10 https://api.github.com/zen >/dev/null; then
    log "FAILED: api.github.com is not reachable"
    exit 1
fi
# The two probes above are blocked on purpose: keep them out of the record.
for ip in $(dig +short +time=3 +tries=2 A example.com | grep -E '^[0-9.]+$' || true); do
    ipset -exist del "$BLOCKED" "$ip,tcp:443"
done
ipset -exist del "$BLOCKED" "1.1.1.1,icmp:echo-request"
log "done: $(ipset list "$SET" | sed -n '/^Members:/,$p' | tail -n +2 | wc -l) allowed address entries"
