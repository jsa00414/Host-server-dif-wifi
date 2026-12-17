#!/usr/bin/env bash
# Separate WireGuard pathway whose TCP exit is the Russian SOCKS proxy.
# Does not change wg-easy (UDP 5000 / 10.8.0.0/24).
#
#   sudo bash setup-ru-proxy-wg.sh
#
# Client config: /opt/wireguard/ru-proxy/client.conf
set -euo pipefail

IFACE="${RU_WG_IFACE:-wg-ru}"
PORT="${RU_WG_PORT:-51830}"
SERVER_CIDR="${RU_WG_SERVER_CIDR:-10.77.0.1/24}"
CLIENT_CIDR="${RU_WG_CLIENT_CIDR:-10.77.0.2/32}"
CLIENT_ADDR="${RU_WG_CLIENT_ADDR:-10.77.0.2/24}"
DIR="${RU_WG_DIR:-/opt/wireguard/ru-proxy}"
CONF="/etc/wireguard/${IFACE}.conf"
ENV_FILE="${PORTAL_ENV_FILE:-/opt/wireguard/port-forward-ui.env}"
DNS_IP="${RU_WG_DNS:-10.11.0.1}"
DOKO_PORT="${XRAY_SOCKS_DOKODEMO_PORT:-18083}"
COMMENT="SM-RU-WG"
PUBLIC_IF="${PUBLIC_IF:-ens6}"

if [[ "${EUID}" -ne 0 ]]; then
  echo "run as root" >&2
  exit 1
fi

if [[ -f "$ENV_FILE" ]]; then
  # shellcheck disable=SC1090
  set -a
  source "$ENV_FILE"
  set +a
  DOKO_PORT="${XRAY_SOCKS_DOKODEMO_PORT:-$DOKO_PORT}"
fi

if [[ -z "${SOCKS_EXIT_HOST:-}" ]]; then
  echo "SOCKS_EXIT_HOST is not set; the Russian proxy is not configured" >&2
  exit 1
fi

PUBLIC_IP="$(ip -4 -o addr show dev "$PUBLIC_IF" 2>/dev/null | awk '{print $4}' | head -1 | cut -d/ -f1)"
PUBLIC_IP="${PUBLIC_IP:-74.208.76.213}"
ENDPOINT_HOST="${RU_WG_ENDPOINT:-$PUBLIC_IP}"

mkdir -p "$DIR"
chmod 700 "$DIR"

if [[ ! -s "$DIR/server.key" ]]; then
  umask 077
  wg genkey >"$DIR/server.key"
  wg pubkey <"$DIR/server.key" >"$DIR/server.pub"
fi
if [[ ! -s "$DIR/client.key" ]]; then
  umask 077
  wg genkey >"$DIR/client.key"
  wg pubkey <"$DIR/client.key" >"$DIR/client.pub"
fi

SERVER_PRIV="$(cat "$DIR/server.key")"
SERVER_PUB="$(cat "$DIR/server.pub")"
CLIENT_PRIV="$(cat "$DIR/client.key")"
CLIENT_PUB="$(cat "$DIR/client.pub")"

cat >"$CONF" <<EOF
# Separate WireGuard path. TCP exits through the Russian SOCKS proxy via Xray.
[Interface]
Address = ${SERVER_CIDR}
ListenPort = ${PORT}
PrivateKey = ${SERVER_PRIV}
PostUp = ${DIR}/route.sh up
PostDown = ${DIR}/route.sh down

[Peer]
PublicKey = ${CLIENT_PUB}
AllowedIPs = ${CLIENT_CIDR}
EOF
chmod 600 "$CONF"

cat >"$DIR/client.conf" <<EOF
[Interface]
PrivateKey = ${CLIENT_PRIV}
Address = ${CLIENT_ADDR}
DNS = ${DNS_IP}

[Peer]
PublicKey = ${SERVER_PUB}
Endpoint = ${ENDPOINT_HOST}:${PORT}
AllowedIPs = 0.0.0.0/0
PersistentKeepalive = 25
EOF
chmod 600 "$DIR/client.conf"

cat >"$DIR/route.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
IFACE="${RU_WG_IFACE:-wg-ru}"
PORT="${RU_WG_PORT:-51830}"
DNS_IP="${RU_WG_DNS:-10.11.0.1}"
DOKO_PORT="${XRAY_SOCKS_DOKODEMO_PORT:-18083}"
PUBLIC_IF="${PUBLIC_IF:-ens6}"
PUBLIC_IP="${PUBLIC_IP:-$(ip -4 -o addr show dev "$PUBLIC_IF" 2>/dev/null | awk '{print $4}' | head -1 | cut -d/ -f1)}"
PUBLIC_IP="${PUBLIC_IP:-74.208.76.213}"
COMMENT="SM-RU-WG"
ACTION="${1:-up}"

del_comment() {
  local table="$1" chain="$2"
  local line
  while line="$(iptables -t "$table" -S "$chain" | grep -F -- "--comment ${COMMENT}" | head -1)"; do
    [[ -n "$line" ]] || break
    # shellcheck disable=SC2086
    iptables -t "$table" ${line/-A /-D }
  done
}

if [[ "$ACTION" == "down" ]]; then
  del_comment filter INPUT
  del_comment filter FORWARD
  del_comment nat PREROUTING
  exit 0
fi

sysctl -w net.ipv4.ip_forward=1 >/dev/null

del_comment filter INPUT
del_comment filter FORWARD
del_comment nat PREROUTING

# Handshake
iptables -I INPUT 1 -p udp --dport "$PORT" -m comment --comment "$COMMENT" -j ACCEPT
# DNS for clients on this pathway
iptables -I INPUT 1 -i "$IFACE" -p udp -d "$DNS_IP" --dport 53 -m comment --comment "$COMMENT" -j ACCEPT
iptables -I INPUT 1 -i "$IFACE" -p tcp -d "$DNS_IP" --dport 53 -m comment --comment "$COMMENT" -j ACCEPT
# Redirected TCP lands on the Xray SOCKS dokodemo port
iptables -I INPUT 1 -i "$IFACE" -p tcp --dport "$DOKO_PORT" -m comment --comment "$COMMENT" -j ACCEPT
iptables -I INPUT 1 -d "$PUBLIC_IP" -p tcp --dport "$DOKO_PORT" -m comment --comment "$COMMENT" -j DROP
iptables -I INPUT 1 -i "$PUBLIC_IF" -p tcp --dport "$DOKO_PORT" -m comment --comment "$COMMENT" -j DROP

# TCP web traffic from this WireGuard subnet goes to Xray, then the Russian proxy.
iptables -t nat -I PREROUTING 1 -i "$IFACE" -p tcp -m comment --comment "$COMMENT" -j REDIRECT --to-ports "$DOKO_PORT"
for cidr in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 127.0.0.0/8 "$PUBLIC_IP/32"; do
  iptables -t nat -I PREROUTING 1 -i "$IFACE" -p tcp -d "$cidr" -m comment --comment "$COMMENT" -j RETURN
done

# Keep replies and DNS working, but do not let other UDP leave from the VPS IP.
iptables -I FORWARD 1 -i "$IFACE" -p udp -m comment --comment "$COMMENT" -j DROP
iptables -I FORWARD 1 -o "$IFACE" -m comment --comment "$COMMENT" -j ACCEPT
iptables -I FORWARD 1 -i "$IFACE" -p udp -d "$DNS_IP" --dport 53 -m comment --comment "$COMMENT" -j ACCEPT
iptables -I FORWARD 1 -i "$IFACE" -p tcp -m comment --comment "$COMMENT" -j ACCEPT
EOF
chmod 700 "$DIR/route.sh"

# Persist the dokodemo port for the route helper without writing proxy credentials.
if ! grep -q '^XRAY_SOCKS_DOKODEMO_PORT=' "$DIR/route.env" 2>/dev/null; then
  printf 'XRAY_SOCKS_DOKODEMO_PORT=%s\n' "$DOKO_PORT" >"$DIR/route.env"
  chmod 600 "$DIR/route.env"
fi

if command -v ufw >/dev/null 2>&1; then
  ufw allow "${PORT}/udp" comment "WireGuard Russian proxy path" >/dev/null || true
fi

systemctl enable "wg-quick@${IFACE}.service" >/dev/null
if ip link show "$IFACE" >/dev/null 2>&1; then
  systemctl restart "wg-quick@${IFACE}.service"
else
  systemctl start "wg-quick@${IFACE}.service"
fi

systemctl --no-pager --full status "wg-quick@${IFACE}.service" | head -12
echo "wg-ru ready on UDP ${PORT}, subnet ${SERVER_CIDR}"
echo "client config: ${DIR}/client.conf"
echo "TCP exit proxy: ${SOCKS_EXIT_HOST}:${SOCKS_EXIT_PORT:-3501}"
