#!/usr/bin/env bash
# Lists the IPv4 destinations the MIRA firewall rejected since the container started:
# address, protocol and port, and a reverse DNS name when there is one.
# init-firewall.sh records them in the ipset mira-blocked. Reading it needs root:
#   sudo /usr/local/bin/mira-fw-blocked.sh
# Reverse names of CDN addresses are often generic (for example a cloud provider's name),
# so a WebFetch or download error usually names the domain more clearly.
set -euo pipefail
IFS=$'\n\t'

BLOCKED=mira-blocked

if ! ipset list -n "$BLOCKED" >/dev/null 2>&1; then
    echo "mira-fw-blocked: no record (the firewall has not run in this container)"
    exit 1
fi

entries=$(ipset list "$BLOCKED" | sed -n '/^Members:/,$p' | tail -n +2 | grep -v '^$' | sort -V || true)
if [ -z "$entries" ]; then
    echo "mira-fw-blocked: nothing blocked since the container started"
    exit 0
fi

echo "mira-fw-blocked: $(printf '%s\n' "$entries" | wc -l) blocked destinations since the container started"
printf '%-16s %-22s %s\n' "ADDRESS" "PROTOCOL:PORT" "REVERSE NAME"
for entry in $entries; do
    ip="${entry%%,*}"
    target="${entry#*,}"
    name=$(dig +short +time=1 +tries=1 -x "$ip" 2>/dev/null | head -n 1 || true)
    printf '%-16s %-22s %s\n' "$ip" "$target" "${name:--}"
done
