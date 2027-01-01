#!/bin/bash
# Build / refresh an OpenVPN client .ovpn (expects cert already issued).
set -euo pipefail
export PATH="/usr/sbin:/usr/bin:/sbin:/bin:$PATH"
NAME="${1:?client name}"
HOST="${OVPN_HOST:-74.208.76.213}"
PORT="${OVPN_PORT:-443}"
PROTO="${OVPN_PROTO:-tcp}"
ROOT=/opt/openvpn
PKI=$ROOT/easy-rsa/pki
OUT="$ROOT/clients/${NAME}.ovpn"
REDIRECT="${OVPN_REDIRECT_GATEWAY:-}"

[ -f "$PKI/issued/${NAME}.crt" ] || { echo "missing cert $NAME" >&2; exit 1; }
[ -f "$PKI/private/${NAME}.key" ] || { echo "missing key $NAME" >&2; exit 1; }
[ -f "$PKI/ta.key" ] || { echo "missing tls-auth ta.key" >&2; exit 1; }
[ -f "$PKI/ca.crt" ] || { echo "missing ca.crt" >&2; exit 1; }

# Default: phone/laptop clients get full tunnel; site routers (flint) do not.
if [ -z "$REDIRECT" ]; then
  if [ "$NAME" = "flint" ] || [ "$NAME" = "rack" ]; then
    REDIRECT=0
  else
    REDIRECT=1
  fi
fi

{
  echo "client"
  echo "dev tun"
  echo "proto ${PROTO}"
  echo "remote ${HOST} ${PORT}"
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
  echo "mute 20"
  echo "connect-retry 2"
  echo "sndbuf 8388608"
  echo "rcvbuf 8388608"
  echo "txqueuelen 10000"
  if [ "$PROTO" = "tcp" ] || [ "$PROTO" = "tcp-client" ]; then
    echo "tcp-nodelay"
  fi
  if [ "$REDIRECT" = "1" ] || [ "$REDIRECT" = "true" ] || [ "$REDIRECT" = "yes" ]; then
    echo "redirect-gateway def1 bypass-dhcp"
    # Prefer VPN DNS (AdGuard) so portal/admin resolve to lo VIP 10.11.0.1
    # (public A is excluded from the tunnel → campus @denied_wan abort).
    echo "dhcp-option DNS 10.42.42.44"
    # Windows: keep Chrome/DoH from bypassing AdGuard (public A → denied_wan).
    if [ "$NAME" = "windows" ] || [ "$NAME" = "james-iphone" ]; then
      echo "block-outside-dns"
    fi
  fi
  echo "route 192.168.8.0 255.255.255.0 vpn_gateway"
  echo "route 10.8.0.0 255.255.255.0 vpn_gateway"
  echo "route 10.42.42.0 255.255.255.0 vpn_gateway"
  # Portal/admin split-DNS VIP (AdGuard → 10.11.0.1); keep on tunnel even if
  # redirect-gateway is cleared by the client OS.
  echo "route 10.11.0.1 255.255.255.255 vpn_gateway"
  echo "<ca>"
  cat "$PKI/ca.crt"
  echo "</ca>"
  echo "<cert>"
  openssl x509 -in "$PKI/issued/${NAME}.crt"
  echo "</cert>"
  echo "<key>"
  cat "$PKI/private/${NAME}.key"
  echo "</key>"
  echo "<tls-auth>"
  cat "$PKI/ta.key"
  echo "</tls-auth>"
} > "$OUT"
chmod 600 "$OUT"
# Friendly alias for Flint router imports
if [ "$NAME" = "flint" ]; then
  cp -a "$OUT" "$ROOT/clients/GL-MT6000.ovpn"
  chmod 600 "$ROOT/clients/GL-MT6000.ovpn"
fi
echo "$OUT"
