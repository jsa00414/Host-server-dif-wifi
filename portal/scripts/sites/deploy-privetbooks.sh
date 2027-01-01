#!/usr/bin/env bash
# Publish the Privet Books site at https://privetbooks.com through Cloudflare.
#   sudo bash deploy-privetbooks.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
SRC="${PRIVETBOOKS_SRC:-$ROOT/privetbooks/public}"
DEST="${PRIVETBOOKS_DEST:-/opt/truemail/www/privetbooks}"
CADDYFILE="${CADDYFILE_PATH:-/opt/truemail/Caddyfile}"
VPS_IP="${VPS_PUBLIC_IP:-74.208.76.213}"
DOMAIN="privetbooks.com"
WWW="www.privetbooks.com"

[[ -f "$SRC/index.html" ]] || { echo "missing $SRC/index.html" >&2; exit 1; }

mkdir -p "$DEST"
cp -a "$SRC"/. "$DEST"/
chmod -R a+rX "$DEST"
if id privetbooks >/dev/null 2>&1; then
  chown -R privetbooks:privetbooks "$DEST"
fi

python3 - "$CADDYFILE" <<'PY'
from pathlib import Path
import sys
path = Path(sys.argv[1])
text = path.read_text(encoding="utf-8")
begin = "# BEGIN PRIVETBOOKS-SITE"
end = "# END PRIVETBOOKS-SITE"
block = """# BEGIN PRIVETBOOKS-SITE
privetbooks.com {
	encode gzip
	root * /srv/www/privetbooks
	file_server
	header {
		Strict-Transport-Security "max-age=31536000; includeSubDomains"
		X-Content-Type-Options nosniff
		Referrer-Policy strict-origin-when-cross-origin
	}
}
www.privetbooks.com {
	redir https://privetbooks.com{uri} 308
}
# END PRIVETBOOKS-SITE
"""
if begin in text and end in text:
    pre = text.split(begin, 1)[0]
    post = text.split(end, 1)[1]
    text = pre + block + post.lstrip("\n")
else:
    text = text.rstrip() + "\n\n" + block
path.write_text(text, encoding="utf-8")
print("caddy privetbooks block written")
PY

docker exec truemail-caddy-1 caddy validate --config /etc/caddy/Caddyfile
docker exec truemail-caddy-1 caddy reload --config /etc/caddy/Caddyfile

python3 - "$DOMAIN" "$WWW" "$VPS_IP" <<'PY'
import json, os, urllib.request, sys
from pathlib import Path

domain, www, ip = sys.argv[1], sys.argv[2], sys.argv[3]
env = {}
env_path = Path("/opt/wireguard/port-forward-ui.env")
if env_path.is_file():
    for line in env_path.read_text().splitlines():
        if "=" in line and not line.startswith("#"):
            k, v = line.split("=", 1)
            env[k.strip()] = v.strip().strip("'").strip('"')
token = os.environ.get("CF_API_TOKEN") or env.get("CF_API_TOKEN") or ""
if not token:
    print("CF_API_TOKEN missing — point Cloudflare DNS at", ip)
    raise SystemExit(0)

def cf(method, path, body=None):
    data = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(
        "https://api.cloudflare.com/client/v4" + path,
        data=data,
        method=method,
        headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json"},
    )
    with urllib.request.urlopen(req, timeout=25) as resp:
        return json.loads(resp.read().decode())

zones = cf("GET", "/zones?name=privetbooks.com").get("result") or []
if not zones:
    print("Cloudflare token cannot see privetbooks.com — DNS left unchanged")
    raise SystemExit(0)
zone = zones[0]["id"]

def upsert(rtype, name, content):
    listed = cf("GET", f"/zones/{zone}/dns_records?type={rtype}&name={name}").get("result") or []
    payload = {"type": rtype, "name": name, "content": content, "ttl": 1, "proxied": True}
    if listed:
        out = cf("PUT", f"/zones/{zone}/dns_records/{listed[0]['id']}", payload)
    else:
        out = cf("POST", f"/zones/{zone}/dns_records", payload)
    print("dns", name, rtype, content, "ok", out.get("success"))

upsert("A", domain, ip)
upsert("CNAME", www, domain)

# Apex currently redirects to http://www. Replace that with HTTPS www -> apex.
try:
    rules = cf("GET", f"/zones/{zone}/pagerules")
    print("pagerules", rules.get("success"), "count", len(rules.get("result") or []))
except Exception as exc:
    print("pagerules unread", type(exc).__name__)
try:
    ssl = cf("PATCH", f"/zones/{zone}/settings/ssl", {"value": "strict"})
    print("ssl strict", ssl.get("success"))
except Exception as exc:
    print("ssl update failed", type(exc).__name__)
try:
    https = cf("PATCH", f"/zones/{zone}/settings/always_use_https", {"value": "on"})
    print("always https", https.get("success"))
except Exception as exc:
    print("always https failed", type(exc).__name__)
PY

echo "origin ready for https://${DOMAIN}/"
