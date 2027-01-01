#!/usr/bin/env python3
"""Fetch the rack router admin UI for the local rack console.

The GL.iNet admin server redirects scripts and API calls unless the request
asks for gzip, and the page refuses to run inside a frame. This proxy asks
for gzip, unpacks the reply, and removes that frame check so the rack
display can show the router controls. When /etc/rack-site/router.pass is
present, it also signs the display in and sets the admin session cookie.
"""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import crypt
import gzip
import hashlib
import json
import re
import threading
import time
import urllib.error
import urllib.request

UPSTREAM = "http://192.168.8.1"
LISTEN = ("127.0.0.1", 8091)
PASS_FILE = "/etc/rack-site/router.pass"
SESSION_TTL = 600
_session = {"sid": "", "ts": 0.0}
_session_lock = threading.Lock()
FRAME_GUARD = re.compile(
    r'window\.top!==window\.self&&\(alert\("[^"]*"\),window\.self\.location="/404"\);'
)
class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


OPENER = urllib.request.build_opener(NoRedirect)


def rpc(method, params):
    req = urllib.request.Request(
        UPSTREAM + "/rpc",
        data=json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}).encode(),
        headers={
            "Content-Type": "application/json",
            "Accept-Encoding": "gzip",
            "Host": "192.168.8.1",
        },
    )
    with OPENER.open(req, timeout=15) as resp:
        raw = resp.read()
        if resp.headers.get("Content-Encoding", "").lower() == "gzip" and raw:
            raw = gzip.decompress(raw)
    parsed = json.loads(raw)
    if not isinstance(parsed, dict):
        raise RuntimeError("router rpc returned an unexpected body")
    return parsed


def login_hash(password, alg, salt, nonce, hash_method):
    alg = int(alg)
    if alg == 1:
        cipher = crypt.crypt(password, f"$1${salt}$")
    elif alg == 5:
        cipher = crypt.crypt(password, f"$5${salt}$")
    elif alg == 6:
        cipher = crypt.crypt(password, f"$6${salt}$")
    else:
        raise RuntimeError(f"unsupported router login alg {alg}")
    material = f"root:{cipher}:{nonce}".encode()
    method = (hash_method or "sha256").strip().lower()
    if method == "md5":
        return hashlib.md5(material).hexdigest()
    if method in {"sha256", "sha-256"}:
        return hashlib.sha256(material).hexdigest()
    raise RuntimeError(f"unsupported router hash method {hash_method}")


def session_ok(sid):
    if not sid:
        return False
    try:
        result = rpc("call", [sid, "ui", "get_menu_list", {}])
    except Exception:
        return False
    return not result.get("error")


def router_password():
    try:
        with open(PASS_FILE, encoding="utf-8") as handle:
            return handle.read().strip()
    except OSError:
        return ""


def login_sid():
    password = router_password()
    if not password:
        return ""
    challenge = rpc("challenge", {"username": "root"})
    if challenge.get("error"):
        return ""
    result = challenge.get("result") or {}
    nonce = str(result.get("nonce") or "").strip()
    salt = str(result.get("salt") or "").strip()
    if not nonce:
        return ""
    digest = login_hash(
        password,
        result.get("alg", 5),
        salt,
        nonce,
        str(result.get("hash-method") or "sha256"),
    )
    logged_in = rpc(
        "login",
        {"username": "root", "hash": digest, "alg": result.get("alg", 5), "salt": salt},
    )
    if logged_in.get("error"):
        return ""
    return str((logged_in.get("result") or {}).get("sid") or "").strip()


def ensure_sid(existing):
    if session_ok(existing):
        return existing
    now = time.time()
    with _session_lock:
        cached = str(_session.get("sid") or "")
        if cached and now - float(_session.get("ts") or 0) < SESSION_TTL and session_ok(cached):
            return cached
        sid = login_sid()
        _session["sid"] = sid
        _session["ts"] = now
        return sid


def request_cookie(header, name):
    for part in (header or "").split(";"):
        if "=" not in part:
            continue
        key, value = part.split("=", 1)
        if key.strip() == name:
            return value.strip()
    return ""

HOP = {
    "connection",
    "keep-alive",
    "proxy-authenticate",
    "proxy-authorization",
    "te",
    "trailers",
    "transfer-encoding",
    "upgrade",
    "content-encoding",
    "content-length",
    "host",
}


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        return

    def do_GET(self):
        self.forward()

    def do_POST(self):
        self.forward()

    def do_PUT(self):
        self.forward()

    def do_DELETE(self):
        self.forward()

    def do_HEAD(self):
        self.forward()

    def do_OPTIONS(self):
        self.forward()

    def forward(self):
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length) if length else None
        headers = {
            "Host": "192.168.8.1",
            "Accept-Encoding": "gzip",
            "User-Agent": self.headers.get("User-Agent") or "rack-display",
            "Accept": self.headers.get("Accept") or "*/*",
        }
        for name in ("Cookie", "Content-Type", "Accept-Language"):
            value = self.headers.get(name)
            if value:
                headers[name] = value
        if self.headers.get("Origin"):
            headers["Origin"] = UPSTREAM
        if self.headers.get("Referer"):
            headers["Referer"] = UPSTREAM + "/"

        upstream_path = self.path
        if upstream_path.startswith("/js/") and "rack=1" in upstream_path:
            upstream_path = upstream_path.split("?", 1)[0]
        req = urllib.request.Request(
            UPSTREAM + upstream_path,
            data=body,
            headers=headers,
            method="GET" if self.command == "HEAD" else self.command,
        )
        try:
            with OPENER.open(req, timeout=60) as resp:
                status = resp.status
                raw_headers = resp.headers
                payload = resp.read()
        except urllib.error.HTTPError as err:
            status = err.code
            raw_headers = err.headers
            payload = err.read()
        except Exception:
            self.send_error(502, "router unavailable")
            return

        if raw_headers.get("Content-Encoding", "").lower() == "gzip" and payload:
            payload = gzip.decompress(payload)
        content_type = raw_headers.get("Content-Type", "")
        if "html" in content_type:
            text = payload.decode("utf-8", "surrogateescape")
            text = re.sub(r'(/js/[^"\']+\.js)(?!\?)', r'\1?rack=1', text)
            payload = text.encode("utf-8", "surrogateescape")
        if "javascript" in content_type or payload[:1] in (b"!", b"("):
            text = payload.decode("utf-8", "surrogateescape")
            patched = FRAME_GUARD.sub("void 0;", text, count=1)
            payload = patched.encode("utf-8", "surrogateescape")

        sid = ""
        if "html" in content_type and router_password():
            try:
                sid = ensure_sid(request_cookie(self.headers.get("Cookie"), "Admin-Token"))
            except Exception:
                sid = ""

        self.send_response(status)
        for key, value in raw_headers.items():
            if key.lower() in HOP or key.lower() in ("location", "etag", "last-modified", "cache-control"):
                continue
            self.send_header(key, value)
        self.send_header("Cache-Control", "no-store")
        if sid:
            # The rack console frames router.internal from rack.internal, so the
            # session cookie has to be allowed in that cross-site frame.
            self.send_header("Set-Cookie", f"Admin-Token={sid}; Path=/; Secure; SameSite=None")
        location = raw_headers.get("Location")
        if location:
            location = location.replace("https://192.168.8.1", "").replace("http://192.168.8.1", "")
            if not location.startswith("/"):
                location = "/" + location
            self.send_header("Location", location or "/")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(payload)


if __name__ == "__main__":
    ThreadingHTTPServer(LISTEN, Handler).serve_forever()
