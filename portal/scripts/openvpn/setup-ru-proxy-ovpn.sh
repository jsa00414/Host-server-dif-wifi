#!/usr/bin/env bash
# Separate OpenVPN pathway whose TCP exit is the Russian SOCKS proxy.
# Does not change the existing OpenVPN servers on TCP 8443 or UDP 1194.
#
#   sudo bash setup-ru-proxy-ovpn.sh
#
# Client config: /opt/openvpn/clients/ru-proxy.ovpn
set -euo pipefail

PORT="${RU_OVPN_PORT:-8446}"
DEV="${RU_OVPN_DEV:-tun2}"
SUBNET="${RU_OVPN_SUBNET:-10.78.0.0}"
NETMASK="${RU_OVPN_NETMASK:-255.255.255.0}"
DNS_IP="${RU_OVPN_DNS:-10.11.0.1}"
DOKO_PORT="${XRAY_SOCKS_DOKODEMO_PORT:-18083}"
CLIENT_NAME="${RU_OVPN_CLIENT:-ru-proxy}"
ROOT=/opt/openvpn
EASY=$ROOT/easy-rsa
PKI=$EASY/pki
CONF=$ROOT/server-ru.conf
ROUTE=$ROOT/scripts/ru-proxy-route.sh
UNIT=/etc/systemd/system/openvpn-server-ru.service
ENV_FILE="${PORTAL_ENV_FILE:-/opt/wireguard/port-forward-ui.env}"
PUBLIC_IF="${PUBLIC_IF:-ens6}"
COMMENT="SM-RU-OVPN"

if [[ "${EUID}" -ne 0 ]]; then
  echo "run as root" >&2
  exit 1
fi

if [[ -f "$ENV_FILE" ]]; then
  set -a
  # shellcheck disable=SC1090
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

if [[ ! -f "$PKI/issued/${CLIENT_NAME}.crt" ]]; then
  (
    cd "$EASY"
    EASYRSA_BATCH=1 ./easyrsa build-client-full "$CLIENT_NAME" nopass
  )
fi

cat >"$ROUTE" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
IFACE="${RU_OVPN_DEV:-tun2}"
DNS_IP="${RU_OVPN_DNS:-10.11.0.1}"
DOKO_PORT="${XRAY_SOCKS_DOKODEMO_PORT:-18083}"
PUBLIC_IF="${PUBLIC_IF:-ens6}"
PUBLIC_IP="${PUBLIC_IP:-$(ip -4 -o addr show dev "$PUBLIC_IF" 2>/dev/null | awk '{print $4}' | head -1 | cut -d/ -f1)}"
PUBLIC_IP="${PUBLIC_IP:-74.208.76.213}"
PORT="${RU_OVPN_PORT:-8446}"
COMMENT="SM-RU-OVPN"
ACTION="${1:-up}"

del_comment() {
  local table="$1" chain="$2" line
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

iptables -I INPUT 1 -p tcp --dport "$PORT" -m comment --comment "$COMMENT" -j ACCEPT
iptables -I INPUT 1 -i "$IFACE" -m comment --comment "$COMMENT" -j DROP
iptables -I INPUT 1 -i "$IFACE" -p udp -d "$DNS_IP" --dport 53 -m comment --comment "$COMMENT" -j ACCEPT
iptables -I INPUT 1 -i "$IFACE" -p tcp -d "$DNS_IP" --dport 53 -m comment --comment "$COMMENT" -j ACCEPT
iptables -I INPUT 1 -i "$IFACE" -p tcp --dport "$DOKO_PORT" -m comment --comment "$COMMENT" -j ACCEPT
iptables -I INPUT 1 -d "$PUBLIC_IP" -p tcp --dport "$DOKO_PORT" -m comment --comment "$COMMENT" -j DROP
iptables -I INPUT 1 -i "$PUBLIC_IF" -p tcp --dport "$DOKO_PORT" -m comment --comment "$COMMENT" -j DROP

iptables -t nat -I PREROUTING 1 -i "$IFACE" -p tcp -m comment --comment "$COMMENT" -j REDIRECT --to-ports "$DOKO_PORT"
iptables -t nat -I PREROUTING 1 -i "$IFACE" -p tcp -d "$DNS_IP" --dport 53 -m comment --comment "$COMMENT" -j RETURN

iptables -I FORWARD 1 -i "$IFACE" -m comment --comment "$COMMENT" -j DROP
iptables -I FORWARD 1 -o "$IFACE" -m comment --comment "$COMMENT" -j DROP
EOF
chmod 700 "$ROUTE"

cat >"$CONF" <<EOF
# Separate OpenVPN path. TCP exits through the Russian SOCKS proxy via Xray.
port ${PORT}
proto tcp-server
dev ${DEV}
topology subnet
server ${SUBNET} ${NETMASK}
ifconfig-pool-persist /opt/openvpn/ipp-ru.txt
keepalive 10 60
persist-key
persist-tun
data-ciphers AES-128-GCM:CHACHA20-POLY1305:AES-256-GCM:AES-256-CBC
data-ciphers-fallback AES-256-CBC
cipher AES-256-CBC
auth SHA256
tls-version-min 1.2
remote-cert-tls client
max-clients 8
status /var/log/openvpn-ru-status.log
log-append /var/log/openvpn-ru.log
verb 3
mute 20
tcp-nodelay
ca ${PKI}/ca.crt
cert ${PKI}/issued/server.crt
key ${PKI}/private/server.key
dh ${PKI}/dh.pem
tls-auth ${PKI}/ta.key 0
push "redirect-gateway def1"
push "dhcp-option DNS ${DNS_IP}"
EOF
chmod 600 "$CONF"

cat >"$UNIT" <<EOF
[Unit]
Description=OpenVPN Russian proxy path (TCP ${PORT})
After=network-online.target sm-xray.service
Wants=network-online.target

[Service]
Type=notify
ExecStart=/usr/sbin/openvpn --config ${CONF}
ExecStartPost=${ROUTE} up
ExecStopPost=${ROUTE} down
Restart=on-failure
RestartSec=3
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
EOF

# Client profile. Full tunnel, DNS on the VPS resolver, no LAN routes.
OUT=$ROOT/clients/${CLIENT_NAME}.ovpn
{
  echo "client"
  echo "dev tun"
  echo "proto tcp-client"
  echo "remote ${PUBLIC_IP} ${PORT}"
  echo "resolv-retry infinite"
  echo "nobind"
  echo "persist-key"
  echo "persist-tun"
  echo "remote-cert-tls server"
  echo "data-ciphers AES-128-GCM:CHACHA20-POLY1305:AES-256-GCM:AES-256-CBC"
  echo "data-ciphers-fallback AES-256-CBC"
  echo "cipher AES-256-CBC"
  echo "auth SHA256"
  echo "key-direction 1"
  echo "verb 3"
  echo "redirect-gateway def1"
  echo "dhcp-option DNS ${DNS_IP}"
  echo "<ca>"
  cat "$PKI/ca.crt"
  echo "</ca>"
  echo "<cert>"
  openssl x509 -in "$PKI/issued/${CLIENT_NAME}.crt"
  echo "</cert>"
  echo "<key>"
  cat "$PKI/private/${CLIENT_NAME}.key"
  echo "</key>"
  echo "<tls-auth>"
  cat "$PKI/ta.key"
  echo "</tls-auth>"
} >"$OUT"
chmod 600 "$OUT"

if command -v ufw >/dev/null 2>&1; then
  ufw allow "${PORT}/tcp" comment "OpenVPN Russian proxy path" >/dev/null || true
fi

systemctl daemon-reload
systemctl enable openvpn-server-ru.service >/dev/null
systemctl restart openvpn-server-ru.service
sleep 1
systemctl --no-pager --full status openvpn-server-ru.service | head -14
echo "openvpn ru path ready on TCP ${PORT}, dev ${DEV}, subnet ${SUBNET}/24"
echo "client config: ${OUT}"
echo "TCP exit proxy: ${SOCKS_EXIT_HOST}:${SOCKS_EXIT_PORT:-3501}"
