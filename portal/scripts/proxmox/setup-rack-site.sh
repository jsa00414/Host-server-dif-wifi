#!/usr/bin/env bash
# Serve the rack console as its own local site on the rack display VM.
# Only the rack API calls are forwarded to the portal, which still checks the
# Authenticator code and controls the machines.
# Run inside the rack display VM as root after setup-rack-proxmox.sh:
#   sudo bash setup-rack-site.sh [source-dir]
# source-dir holds login.html, rack.html and rack-dock.js. Inside the
# repository it defaults to portal/rack-site.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
SRC="${1:-$here/../../rack-site}"
HOST=rack.internal
PORTAL_HOST="${PORTAL_HOST:-portal.vpstruelord.com}"
PORTAL_IP="${PORTAL_IP:-74.208.76.213}"
CA_DIR=/etc/rack-proxmox
DIR=/etc/rack-site
ROOT=/var/www/rack-site

[[ "$(id -u)" -eq 0 ]] || { echo "run as root" >&2; exit 1; }
[[ -f "$CA_DIR/local-ca.key" ]] || { echo "run setup-rack-proxmox.sh first" >&2; exit 1; }
for f in "$SRC/login.html" "$SRC/rack.html" "$SRC/rack-dock.js"; do
  [[ -f "$f" ]] || { echo "missing $f" >&2; exit 1; }
done

install -d -m 755 "$DIR" "$ROOT" "$ROOT/static"
install -m 644 "$SRC/login.html" "$ROOT/login.html"
install -m 644 "$SRC/rack.html" "$ROOT/rack.html"
install -m 644 "$SRC/rack-dock.js" "$ROOT/static/rack-dock.js"
chmod 644 "$CA_DIR/local-ca.crt"

if [[ ! -f "$DIR/site.crt" ]]; then
  openssl req -newkey rsa:2048 -nodes -keyout "$DIR/site.key" -out "$DIR/site.csr" \
    -subj "/CN=$HOST" 2>/dev/null
  printf 'subjectAltName=DNS:%s\nbasicConstraints=CA:FALSE\nextendedKeyUsage=serverAuth\n' "$HOST" >"$DIR/ext.cnf"
  openssl x509 -req -in "$DIR/site.csr" -CA "$CA_DIR/local-ca.crt" -CAkey "$CA_DIR/local-ca.key" \
    -CAcreateserial -days 3650 -extfile "$DIR/ext.cnf" -out "$DIR/site.crt" 2>/dev/null
  chmod 600 "$DIR/site.key"
fi

grep -q " $HOST\$" /etc/hosts || printf '127.0.0.1 %s\n' "$HOST" >>/etc/hosts
cat >/etc/systemd/system/rack-site-hosts.service <<UNIT
[Unit]
Description=Point the local rack site at this VM
After=cloud-init.service rack-hosts.service

[Service]
Type=oneshot
ExecStart=/bin/sh -c 'grep -q " $HOST\$" /etc/hosts || printf "127.0.0.1 $HOST\\n" >>/etc/hosts'
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
UNIT

cat >"$DIR/upstream.conf" <<EOF
proxy_pass https://$PORTAL_IP;
proxy_http_version 1.1;
proxy_ssl_server_name on;
proxy_ssl_name $PORTAL_HOST;
proxy_ssl_verify on;
proxy_ssl_verify_depth 4;
proxy_ssl_trusted_certificate /etc/ssl/certs/ca-certificates.crt;
proxy_set_header Host $PORTAL_HOST;
proxy_set_header Origin https://$PORTAL_HOST;
proxy_set_header Referer https://$PORTAL_HOST/;
proxy_hide_header Strict-Transport-Security;
proxy_hide_header Alt-Svc;
proxy_read_timeout 3600s;
proxy_send_timeout 3600s;
EOF

cat >/etc/nginx/conf.d/rack-site.conf <<EOF
server {
  listen 127.0.0.1:443 ssl;
  server_name $HOST;
  ssl_certificate $DIR/site.crt;
  ssl_certificate_key $DIR/site.key;
  access_log off;
  root $ROOT;
  client_max_body_size 64k;
  add_header Cache-Control "no-store" always;
  add_header X-Frame-Options "DENY" always;
  add_header Referrer-Policy "strict-origin-when-cross-origin" always;

  location = / { return 302 /rack; }
  location = /rack/ { return 302 /rack; }
  location = /login { try_files /login.html =404; }
  location = /static/rack-dock.js { }

  location = /rack {
    auth_request /__auth;
    error_page 401 403 500 502 504 = @login;
    try_files /rack.html =404;
  }
  location @login { return 302 /login; }
  location = /__auth {
    internal;
    include $DIR/upstream.conf;
    rewrite ^ /api/rack/session break;
    proxy_method GET;
    proxy_pass_request_body off;
    proxy_set_header Content-Length "";
  }

  location = /api/rack/kvm/stream {
    include $DIR/upstream.conf;
    proxy_buffering off;
    proxy_request_buffering off;
    gzip off;
  }
  location ~ ^/api/rack/(pin|status|screen|vm|proxmox|plex|handoff|kvm|kvm/screen)\$ {
    include $DIR/upstream.conf;
  }
  location = /logout { include $DIR/upstream.conf; }
  location / { return 404; }
}
EOF

nginx -t
systemctl daemon-reload
systemctl enable --now rack-site-hosts.service nginx
systemctl reload nginx
echo "local rack site ready at https://$HOST/rack"
