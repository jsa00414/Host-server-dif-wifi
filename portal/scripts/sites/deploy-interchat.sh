#!/usr/bin/env bash
# Deploy Interchat to interchat.vpstruelord.com.
# Usage (on VPS as root):
#   bash /opt/wireguard/port-forward-ui/scripts/sites/deploy-interchat.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
SRC="${INTERCHAT_SRC:-$ROOT/interchat}"
DEST="${INTERCHAT_DEST:-/opt/sites/interchat}"
PORT="${INTERCHAT_PORT:-3018}"
# Public hostname in punycode so Caddy/DNS/TLS all agree.
DOMAIN="${INTERCHAT_DOMAIN:-interchat.vpstruelord.com}"
LEGACY_DOMAIN="${INTERCHAT_LEGACY_DOMAIN:-xn--inter-8ve0kpb.vpstruelord.com}"
CADDYFILE="${CADDYFILE_PATH:-/opt/truemail/Caddyfile}"
UNIT=/etc/systemd/system/interchat-site.service
VPS_IP="${VPS_PUBLIC_IP:-74.208.76.213}"
ENV_FILE="${PORTAL_ENV_FILE:-/opt/wireguard/port-forward-ui.env}"
COREDNS_COREFILE="${COREDNS_COREFILE:-/opt/wireguard/coredns/Corefile}"

[[ -f "$SRC/server/server.js" && -f "$SRC/public/index.html" ]] || {
  echo "missing Interchat source at $SRC" >&2
  exit 1
}

mkdir -p "$DEST"
KEEP_DIR="$(mktemp -d)"
for item in server/data.json server/data.json.migrated server/interchat.db server/interchat.db-wal server/interchat.db-shm backups .turn.env .vapid.env; do
  if [[ -e "$DEST/$item" ]]; then
    mkdir -p "$KEEP_DIR/$(dirname "$item")"
    cp -a "$DEST/$item" "$KEEP_DIR/$item"
  fi
done

find "$DEST" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
cp -a "$SRC"/. "$DEST"/
mkdir -p "$DEST/server" "$DEST/backups"
if [[ -d "$KEEP_DIR" ]]; then
  cp -a "$KEEP_DIR"/. "$DEST"/
  rm -rf "$KEEP_DIR"
fi
(cd "$DEST" && npm install --omit=dev)

cat >"$UNIT" <<UNIT
[Unit]
Description=Interchat site (${DOMAIN})
After=network-online.target coturn.service
Wants=network-online.target

[Service]
Type=simple
WorkingDirectory=${DEST}
Environment=PORT=${PORT}
Environment=NODE_ENV=production
Environment=DATA_FILE=${DEST}/server/data.json
Environment=DB_FILE=${DEST}/server/interchat.db
Environment=BACKUP_DIR=${DEST}/backups
EnvironmentFile=-${DEST}/.turn.env
EnvironmentFile=-${DEST}/.vapid.env
ExecStart=/usr/bin/node ${DEST}/server/server.js
Restart=on-failure
RestartSec=3
User=root

[Install]
WantedBy=multi-user.target
UNIT

systemctl daemon-reload
systemctl enable --now interchat-site.service
systemctl restart interchat-site.service
sleep 1
systemctl is-active interchat-site.service
curl -fsS -o /dev/null -w "local=%{http_code}\n" "http://127.0.0.1:${PORT}/"
curl -fsS "http://127.0.0.1:${PORT}/api/server-info"
echo

python3 - "$CADDYFILE" "$DOMAIN" "$PORT" "$LEGACY_DOMAIN" <<'PY'
import pathlib, sys
path = pathlib.Path(sys.argv[1])
domain = sys.argv[2]
port = sys.argv[3]
legacy = sys.argv[4]
text = path.read_text(encoding="utf-8") if path.is_file() else ""
begin = "# BEGIN INTERCHAT-SITE"
end = "# END INTERCHAT-SITE"
block = f"""{begin}
{domain} {{
	encode gzip
	reverse_proxy 172.18.0.1:{port} {{
		header_up Host {{host}}
		header_up X-Forwarded-Host {{host}}
		header_up X-Forwarded-Proto {{scheme}}
	}}
	header {{
		Strict-Transport-Security "max-age=31536000; includeSubDomains; preload"
		X-Content-Type-Options nosniff
		Referrer-Policy strict-origin-when-cross-origin
		Content-Security-Policy "frame-ancestors *"
	}}
}}
{legacy} {{
	redir https://{domain}{{uri}} 308
}}
{end}
"""
out = []
i = 0
found = False
while True:
    a = text.find(begin, i)
    if a < 0:
        out.append(text[i:])
        break
    out.append(text[i:a])
    b = text.find(end, a)
    if b < 0:
        raise SystemExit("INTERCHAT Caddy end marker missing")
    i = b + len(end)
    found = True
body = "".join(out)
while "\n\n\n\n" in body:
    body = body.replace("\n\n\n\n", "\n\n\n")
text = body.rstrip() + "\n\n" + block + "\n"
path.write_text(text, encoding="utf-8")
print(f"wrote {path} interchat block (replaced={found})")
PY

DOCKER=(docker)
if ! docker ps >/dev/null 2>&1; then
  DOCKER=(sudo docker)
fi
if "${DOCKER[@]}" ps --format '{{.Names}}' | grep -qx truemail-caddy-1; then
  "${DOCKER[@]}" exec truemail-caddy-1 caddy validate --config /etc/caddy/Caddyfile
  "${DOCKER[@]}" exec truemail-caddy-1 caddy reload --config /etc/caddy/Caddyfile
  echo "caddy reloaded"
fi

# VPN clients resolve managed names via CoreDNS hosts; add this public site too.
if [[ -f "$COREDNS_COREFILE" ]]; then
  python3 - "$COREDNS_COREFILE" "$DOMAIN" "$VPS_IP" <<'PY'
import pathlib, sys
path = pathlib.Path(sys.argv[1])
domain, ip = sys.argv[2], sys.argv[3]
text = path.read_text(encoding="utf-8")
begin, end = "# BEGIN SM-VPN-DNS", "# END SM-VPN-DNS"
a, b = text.find(begin), text.find(end)
if a < 0 or b < 0 or b < a:
    raise SystemExit("CoreDNS SM-VPN-DNS block missing")
block = text[a:b]
if domain not in block.split("{", 1)[0]:
    # zone list is the first line after BEGIN
    lines = block.splitlines()
    for i, line in enumerate(lines):
        if line.endswith(":53 {"):
            zones = line[: -len(":53 {")]
            names = [z.strip() for z in zones.split(",") if z.strip()]
            if domain not in names:
                names.append(domain)
                names = sorted(set(names))
                lines[i] = ", ".join(names) + ":53 {"
            break
    host_line = f"        {ip} {domain}"
    if host_line not in lines:
        for i, line in enumerate(lines):
            if line.strip() == "ttl 30":
                lines.insert(i, host_line)
                break
    new_block = "\n".join(lines) + "\n"
    text = text[:a] + new_block + text[b:]
    path.write_text(text, encoding="utf-8")
    print("coredns added", domain)
else:
    print("coredns already has", domain)
PY
  "${DOCKER[@]}" restart wg-portal-dns >/dev/null 2>&1 || true
fi

if [[ -f "$ENV_FILE" ]]; then
  set -a
  # shellcheck disable=SC1090
  . "$ENV_FILE"
  set +a
fi
if [[ -n "${CF_API_TOKEN:-}" && -n "${CF_ZONE_ID:-}" ]]; then
  python3 - "$DOMAIN" "$VPS_IP" <<'PY'
import json, os, urllib.request, sys
domain, ip = sys.argv[1], sys.argv[2]
token = os.environ["CF_API_TOKEN"]
zone = os.environ["CF_ZONE_ID"]
proxied = str(os.environ.get("CF_PROXIED", "false")).lower() in ("1", "true", "yes")

def cf(method, path, body=None):
    data = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(
        "https://api.cloudflare.com/client/v4" + path,
        data=data,
        method=method,
        headers={
            "Authorization": f"Bearer {token}",
            "Content-Type": "application/json",
        },
    )
    with urllib.request.urlopen(req, timeout=20) as resp:
        return json.loads(resp.read().decode())

listed = cf("GET", f"/zones/{zone}/dns_records?type=A&name={domain}")
recs = listed.get("result") or []
payload = {"type": "A", "name": domain, "content": ip, "ttl": 120, "proxied": proxied}
if recs:
    rid = recs[0]["id"]
    out = cf("PUT", f"/zones/{zone}/dns_records/{rid}", payload)
    print("cf updated", domain, "->", ip, "proxied", proxied, "ok", out.get("success"))
else:
    out = cf("POST", f"/zones/{zone}/dns_records", payload)
    print("cf created", domain, "->", ip, "proxied", proxied, "ok", out.get("success"))
PY
else
  echo "CF_API_TOKEN/CF_ZONE_ID missing — set DNS for ${DOMAIN} manually to ${VPS_IP}"
fi

echo "Done. https://${DOMAIN}/"
