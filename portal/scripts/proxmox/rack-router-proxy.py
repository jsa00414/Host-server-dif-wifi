#!/usr/bin/env python3
"""Fetch the rack router admin UI for the local rack console.

The GL.iNet admin server redirects scripts and API calls unless the request
asks for gzip, and the page refuses to run inside a frame. This proxy asks
for gzip, unpacks the reply, and removes that frame check so the rack
display can show the router controls.
"""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import gzip
import re
import urllib.error
import urllib.request

UPSTREAM = "http://192.168.8.1"
LISTEN = ("127.0.0.1", 8091)
FRAME_GUARD = re.compile(
    r'window\.top!==window\.self&&\(alert\("[^"]*"\),window\.self\.location="/404"\);'
)
class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


OPENER = urllib.request.build_opener(NoRedirect)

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

        self.send_response(status)
        for key, value in raw_headers.items():
            if key.lower() in HOP or key.lower() in ("location", "etag", "last-modified", "cache-control"):
                continue
            self.send_header(key, value)
        self.send_header("Cache-Control", "no-store")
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
