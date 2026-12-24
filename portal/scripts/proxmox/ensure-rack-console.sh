#!/usr/bin/env bash
# Let the rack touchscreen console reach the portal and Proxmox UI.
# The HDMI Windows VM is pending in the trust circle, so guest DNS hides
# admin names and Flint sends portal.vpstruelord.com to the local router,
# which returns 403. This keeps that one console on router DNS and sends
# its portal hits to the VPS. Portal login is still required.
set -euo pipefail

ENV_FILE="${PORTAL_ENV_FILE:-/opt/wireguard/port-forward-ui.env}"
RACK_IP="${RACK_CONSOLE_IP:-192.168.8.188}"
VPS_IP="${VPS_PUBLIC_IP:-74.208.76.213}"
ROUTER_IP="${ROUTER_ADMIN_HOST:-192.168.8.1}"
FLINT_HOST="${FLINT_OVPN_IP:-10.9.0.2}"
COMMENT="SM-RACK-CONSOLE"

if [[ -f "$ENV_FILE" ]]; then
  set -a
  # shellcheck disable=SC1090
  source "$ENV_FILE"
  set +a
fi

PASS="${ROUTER_PASS:-}"
if [[ -z "$PASS" && -n "${ROUTER_PASS_B64:-}" ]]; then
  PASS="$(ROUTER_PASS_B64="$ROUTER_PASS_B64" python3 -c 'import os,base64; print(base64.b64decode(os.environ["ROUTER_PASS_B64"]).decode())')"
fi
[[ -n "$PASS" ]] || { echo "rack-console: no router password" >&2; exit 1; }
command -v sshpass >/dev/null 2>&1 || { echo "rack-console: sshpass missing" >&2; exit 1; }

export SSHPASS="$PASS"
sshpass -e ssh -o StrictHostKeyChecking=no -o PreferredAuthentications=password \
  -o PubkeyAuthentication=no -o ConnectTimeout=12 "root@${FLINT_HOST}" \
  "RACK_IP='$RACK_IP' VPS_IP='$VPS_IP' ROUTER_IP='$ROUTER_IP' COMMENT='$COMMENT' sh -s" <<'REMOTE'
set -e
clear_comment() {
  table="$1"
  chain="$2"
  while iptables -t "$table" -S "$chain" 2>/dev/null | grep -q "$COMMENT"; do
    line="$(iptables -t "$table" -S "$chain" | grep "$COMMENT" | head -1)"
    eval "iptables -t $table ${line/-A/-D}" 2>/dev/null || break
  done
}
clear_comment nat PREROUTING
clear_comment filter FORWARD
clear_comment filter forwarding_rule

# Guest DNS hides portal and Proxmox names. Leave this console on router DNS.
for chain in SM-LAN-GUEST-DNS dns_dispatcher; do
  iptables -t nat -S "$chain" 2>/dev/null | grep " -s ${RACK_IP}/32 " | grep SM-LAN-GUEST-DNS | sed 's/^-A /-D /' | while read -r rule; do
    iptables -t nat $rule 2>/dev/null || true
  done
done

# Router DNS answers portal.vpstruelord.com with the router itself, and that
# local proxy returns 403 for this pending console. Send those hits to the VPS.
iptables -t nat -I PREROUTING 1 -s "$RACK_IP"/32 -d "$ROUTER_IP"/32 -p tcp --dport 443 -m comment --comment "$COMMENT" -j DNAT --to-destination "$VPS_IP":443
iptables -t nat -I PREROUTING 1 -s "$RACK_IP"/32 -d "$ROUTER_IP"/32 -p tcp --dport 80 -m comment --comment "$COMMENT" -j DNAT --to-destination "$VPS_IP":80
iptables -I FORWARD 1 -s "$RACK_IP"/32 -d "$VPS_IP"/32 -p tcp -m multiport --dports 80,443 -m comment --comment "$COMMENT" -j ACCEPT
echo "rack-console: $RACK_IP can reach portal on $VPS_IP"
REMOTE
