#!/var/jb/usr/bin/python3
"""Authenticated SMS and call API for the jailbroken iPhone.

Listens on localhost only. Reach it through the USB tunnel from the Proxmox host.
  POST /send    {"to": "+15551234567", "message": "text"}
  POST /call    {"to": "+15551234567", "seconds": 30}   (number must be allowlisted)
  POST /hangup  {}
All POSTs need:  Authorization: Bearer <token>
"""
import hmac
import json
import re
import subprocess
import threading
import time
from collections import deque
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

TOKEN_FILE = "/var/jb/var/mobile/.sms_api_token"
CALL_ALLOWLIST_FILE = "/var/jb/var/mobile/.sms_api_call_allowlist"
CLSMS = "/var/jb/usr/bin/clsms"
CLCALL = "/var/jb/usr/bin/clcall"
LISTEN_ADDR = "127.0.0.1"
LISTEN_PORT = 8080
MAX_BODY_BYTES = 4096
MAX_MESSAGE_CHARS = 480
SMS_RATE = (10, 60)
CALL_RATE = (3, 600)
MIN_CALL_SECONDS = 5
MAX_CALL_SECONDS = 60
DEFAULT_CALL_SECONDS = 20
LOG_FILE = "/var/jb/var/mobile/sms_api.log"

E164 = re.compile(r"^\+[1-9][0-9]{7,14}$")
CONTROL_CHARS = re.compile(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]")

with open(TOKEN_FILE, "r", encoding="utf-8") as fh:
    API_TOKEN = fh.read().strip()
if len(API_TOKEN) < 32:
    raise SystemExit("token file must contain at least 32 characters")

_lock = threading.Lock()
_events = {"sms": deque(), "call": deque()}


def log(line):
    with open(LOG_FILE, "a", encoding="utf-8") as fh:
        fh.write("%s %s\n" % (time.strftime("%Y-%m-%dT%H:%M:%S"), line))


def rate_limited(kind, limit):
    count, window = limit
    now = time.time()
    with _lock:
        q = _events[kind]
        while q and now - q[0] > window:
            q.popleft()
        if len(q) >= count:
            return True
        q.append(now)
        return False


def normalize_number(raw):
    digits = re.sub(r"[\s().-]", "", str(raw))
    if re.fullmatch(r"[0-9]{10}", digits):
        digits = "+1" + digits
    elif re.fullmatch(r"1[0-9]{10}", digits):
        digits = "+" + digits
    return digits if E164.match(digits) else None


def call_allowlist():
    try:
        with open(CALL_ALLOWLIST_FILE, "r", encoding="utf-8") as fh:
            return {n for n in (normalize_number(l.strip()) for l in fh
                                if l.strip() and not l.lstrip().startswith("#")) if n}
    except OSError:
        return set()


def run_tool(args):
    try:
        result = subprocess.run(args, capture_output=True, text=True, timeout=15, check=False)
    except (OSError, subprocess.TimeoutExpired):
        return False
    return result.returncode == 0


class Handler(BaseHTTPRequestHandler):
    server_version = "sms-api"
    sys_version = ""
    timeout = 10

    def log_message(self, fmt, *args):
        pass

    def reply(self, code, payload):
        body = json.dumps(payload).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path == "/health":
            self.reply(200, {"status": "ok"})
        else:
            self.reply(404, {"error": "not found"})

    def authenticated(self):
        header = self.headers.get("Authorization", "")
        scheme, _, supplied = header.partition(" ")
        if scheme != "Bearer" or not supplied:
            log("auth missing from=%s" % self.client_address[0])
            self.reply(401, {"error": "missing bearer token"})
            return False
        if not hmac.compare_digest(supplied.encode(), API_TOKEN.encode()):
            log("auth invalid from=%s" % self.client_address[0])
            self.reply(403, {"error": "invalid token"})
            return False
        return True

    def read_json(self):
        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            length = 0
        if length < 0 or length > MAX_BODY_BYTES:
            self.reply(400, {"error": "body too large"})
            return None
        if length == 0:
            return {}
        try:
            data = json.loads(self.rfile.read(length).decode("utf-8"))
            if not isinstance(data, dict):
                raise ValueError
            return data
        except (ValueError, UnicodeDecodeError):
            self.reply(400, {"error": "invalid json"})
            return None

    def do_POST(self):
        if self.path not in ("/send", "/call", "/hangup"):
            self.reply(404, {"error": "not found"})
            return
        if not self.authenticated():
            return
        data = self.read_json()
        if data is None:
            return

        if self.path == "/hangup":
            ok = run_tool([CLCALL, "hangup"])
            log("hangup ok=%s" % ok)
            self.reply(202 if ok else 500, {"status": "requested"} if ok else {"error": "hangup failed"})
            return

        number = normalize_number(data.get("to", ""))
        if number is None:
            self.reply(400, {"error": "invalid 'to' number"})
            return

        if self.path == "/call":
            if number not in call_allowlist():
                log("call blocked not-allowlisted to=%s" % number)
                self.reply(403, {"error": "number not allowed for calls"})
                return
            try:
                seconds = int(data.get("seconds", DEFAULT_CALL_SECONDS))
            except (TypeError, ValueError):
                self.reply(400, {"error": "invalid 'seconds'"})
                return
            seconds = max(MIN_CALL_SECONDS, min(MAX_CALL_SECONDS, seconds))
            if rate_limited("call", CALL_RATE):
                self.reply(429, {"error": "call rate limit exceeded"})
                return
            ok = run_tool([CLCALL, number, str(seconds)])
            log("call %s to=%s seconds=%d" % ("requested" if ok else "failed", number, seconds))
            if not ok:
                self.reply(500, {"error": "call tool failed"})
                return
            self.reply(202, {"status": "dialing", "to": number, "hangup_after_seconds": seconds})
            return

        message = data.get("message")
        if not isinstance(message, str) or not message.strip():
            self.reply(400, {"error": "missing 'message'"})
            return
        if len(message) > MAX_MESSAGE_CHARS or CONTROL_CHARS.search(message):
            self.reply(400, {"error": "message too long or has control characters"})
            return
        if rate_limited("sms", SMS_RATE):
            self.reply(429, {"error": "rate limit exceeded"})
            return
        ok = run_tool([CLSMS, message, number])
        log("sms %s to=%s chars=%d" % ("queued" if ok else "failed", number, len(message)))
        if not ok:
            self.reply(500, {"error": "sender failed"})
            return
        self.reply(202, {"status": "queued", "to": number})


if __name__ == "__main__":
    ThreadingHTTPServer((LISTEN_ADDR, LISTEN_PORT), Handler).serve_forever()
