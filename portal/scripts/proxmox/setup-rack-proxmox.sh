#!/usr/bin/env bash
# Serve the Proxmox web UI to the rack kiosk over a locally trusted HTTPS proxy
# and accept the auto-login ticket minted by the portal.
# The portal signs in as rack@pve, created once on the Proxmox host with
#   pveum user add rack@pve && pveum acl modify / --users rack@pve --roles Administrator
# Run inside the rack display VM as root:
#   sudo bash setup-rack-proxmox.sh /path/to/pve-root-ca.pem
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

CA_SRC="${1:-}"
PVE_HOST="${PROXMOX_HOST:-192.168.8.162}"
PVE_NAME="${PROXMOX_TLS_NAME:-pve.vpstruelord.com}"
DIR=/etc/rack-proxmox
NSS=/home/rack/.local/share/pki/nssdb

[[ "$(id -u)" -eq 0 ]] || { echo "run as root" >&2; exit 1; }
install -d -m 755 "$DIR"
if [[ -n "$CA_SRC" ]]; then
  install -m 644 "$CA_SRC" "$DIR/pve-root-ca.pem"
fi
[[ -f "$DIR/pve-root-ca.pem" ]] || { echo "missing Proxmox CA certificate" >&2; exit 1; }
DOCK_JS="${RACK_DOCK_JS:-$(cd "$(dirname "$0")" && pwd)/../../static/rack-dock.js}"
[[ -f "$DOCK_JS" ]] || { echo "missing $DOCK_JS" >&2; exit 1; }
install -m 644 "$DOCK_JS" "$DIR/rack-dock.js"

apt-get install -y --no-install-recommends nginx libnss3-tools openssl

if [[ ! -f "$DIR/local.crt" ]]; then
  openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
    -keyout "$DIR/local-ca.key" -out "$DIR/local-ca.crt" \
    -subj "/CN=Rack display local CA" \
    -addext "basicConstraints=critical,CA:TRUE" \
    -addext "keyUsage=critical,keyCertSign,cRLSign" 2>/dev/null
  openssl req -newkey rsa:2048 -nodes -keyout "$DIR/local.key" -out "$DIR/local.csr" \
    -subj "/CN=127.0.0.1" 2>/dev/null
  printf 'subjectAltName=IP:127.0.0.1\nbasicConstraints=CA:FALSE\nextendedKeyUsage=serverAuth\n' >"$DIR/ext.cnf"
  openssl x509 -req -in "$DIR/local.csr" -CA "$DIR/local-ca.crt" -CAkey "$DIR/local-ca.key" \
    -CAcreateserial -days 3650 -extfile "$DIR/ext.cnf" -out "$DIR/local.crt" 2>/dev/null
  chmod 600 "$DIR"/*.key
fi

install -d -o rack -g rack "$NSS"
[[ -f "$NSS/cert9.db" ]] || sudo -u rack certutil -d "sql:$NSS" -N --empty-password
sudo -u rack certutil -d "sql:$NSS" -A -t "C,," -n "rack-display-local" -i "$DIR/local-ca.crt"

cat >/usr/local/sbin/rack-proxmox-login.py <<'PY'
#!/usr/bin/env python3
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import parse_qs, quote

PORTAL = "https://portal.vpstruelord.com"


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        if self.headers.get("Origin") != PORTAL:
            self.send_error(403)
            return
        length = min(int(self.headers.get("Content-Length") or 0), 8192)
        form = parse_qs(self.rfile.read(length).decode("utf-8", "replace"))
        ticket = (form.get("ticket") or [""])[0]
        if not ticket.startswith("PVE:"):
            self.send_error(400)
            return
        self.send_response(303)
        self.send_header("Set-Cookie", f"PVEAuthCookie={quote(ticket, safe='')}; Path=/; Secure; SameSite=Lax")
        self.send_header("Location", "/")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", "0")
        self.end_headers()

    def log_message(self, *args):
        pass


HTTPServer(("127.0.0.1", 8444), Handler).serve_forever()
PY
chmod 755 /usr/local/sbin/rack-proxmox-login.py

cat >/etc/systemd/system/rack-proxmox-login.service <<'UNIT'
[Unit]
Description=Hand the rack kiosk its Proxmox sign-in ticket
After=network.target

[Service]
ExecStart=/usr/bin/python3 /usr/local/sbin/rack-proxmox-login.py
DynamicUser=yes
Restart=always

[Install]
WantedBy=multi-user.target
UNIT

rm -f /etc/nginx/sites-enabled/default
cat >/etc/nginx/conf.d/rack-proxmox.conf <<EOF
map \$http_upgrade \$rack_connection {
  default upgrade;
  '' close;
}
server {
  listen 127.0.0.1:8443 ssl;
  server_name 127.0.0.1;
  ssl_certificate $DIR/local.crt;
  ssl_certificate_key $DIR/local.key;
  access_log off;
  client_max_body_size 0;

  location = /__rack/dock.js {
    alias $DIR/rack-dock.js;
    default_type application/javascript;
  }
  location = /__rack/login {
    proxy_pass http://127.0.0.1:8444;
  }
  location / {
    proxy_pass https://${PVE_HOST}:8006;
    proxy_ssl_verify on;
    proxy_ssl_trusted_certificate $DIR/pve-root-ca.pem;
    proxy_ssl_name ${PVE_NAME};
    proxy_ssl_server_name on;
    proxy_http_version 1.1;
    proxy_set_header Host \$http_host;
    proxy_set_header Upgrade \$http_upgrade;
    proxy_set_header Connection \$rack_connection;
    proxy_set_header Accept-Encoding "";
    proxy_buffering off;
    proxy_read_timeout 3600s;
    sub_filter '</body>' '<nav id="rackNav" style="position:fixed;left:0;right:0;bottom:0;height:60px;z-index:2147483000;display:flex;justify-content:center;gap:6px;padding:6px 16px;box-sizing:border-box;background:#0a0e12;border-top:1px solid rgba(196,214,206,.15)"><a href="https://portal.vpstruelord.com/rack" style="flex:1;max-width:170px;display:flex;align-items:center;justify-content:center;border-radius:14px;text-decoration:none;font:600 16px system-ui,sans-serif;color:#93a69d;">Home</a><a href="https://portal.vpstruelord.com/rack?view=machines" style="flex:1;max-width:170px;display:flex;align-items:center;justify-content:center;border-radius:14px;text-decoration:none;font:600 16px system-ui,sans-serif;color:#93a69d;">Machines</a><a href="https://portal.vpstruelord.com/rack?view=viewer" style="flex:1;max-width:170px;display:flex;align-items:center;justify-content:center;border-radius:14px;text-decoration:none;font:600 16px system-ui,sans-serif;color:#93a69d;">Viewer</a><a href="https://portal.vpstruelord.com/rack?view=tablet" style="flex:1;max-width:170px;display:flex;align-items:center;justify-content:center;border-radius:14px;text-decoration:none;font:600 16px system-ui,sans-serif;color:#93a69d;">Tablet</a><a href="https://portal.vpstruelord.com/rack?view=proxmox" style="flex:1;max-width:170px;display:flex;align-items:center;justify-content:center;border-radius:14px;text-decoration:none;font:600 16px system-ui,sans-serif;color:#3ddea0;background:rgba(61,222,160,.14);">Proxmox</a><a href="https://portal.vpstruelord.com/" style="flex:1;max-width:170px;display:flex;align-items:center;justify-content:center;border-radius:14px;text-decoration:none;font:600 16px system-ui,sans-serif;color:#93a69d;">Manager</a></nav><script src="/__rack/dock.js"></script></body>';
    sub_filter_once on;
  }
}
EOF

nginx -t
systemctl daemon-reload
systemctl enable --now rack-proxmox-login.service nginx
systemctl restart rack-proxmox-login.service nginx
echo "rack Proxmox proxy ready"
