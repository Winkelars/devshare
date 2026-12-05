#!/usr/bin/env python3
"""Zugriffsanfragen fuer devshare.

Laeuft hinter nginx unter https://auth.<domain>/request, ohne Anmeldung
(wer noch keinen Zugang hat, kann sich auch nicht anmelden).

Nimmt einen GitHub-Benutzernamen entgegen, legt ihn in /data/requests ab und
schickt eine Push-Nachricht. Freigeschaltet wird von Hand:

    devshare allow add <login>

Keine Abhaengigkeiten ausser der Standardbibliothek.
"""
import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from collections import defaultdict
from html import escape
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

DATA = Path(os.environ.get("DEVSHARE_DATA", "/data"))
REQUESTS = DATA / "requests"
DOMAIN = os.environ.get("DEVSHARE_DOMAIN", "example.com")
NTFY_URL = os.environ.get("DEVSHARE_NTFY_URL", "").rstrip("/")
NTFY_TOPIC = os.environ.get("DEVSHARE_NTFY_TOPIC", "devshare-access")

LOGIN_RE = re.compile(r"^[A-Za-z0-9](?:[A-Za-z0-9]|-(?=[A-Za-z0-9])){0,38}$")

# Einfache Bremse: max. 5 Anfragen pro IP und Stunde
THROTTLE = defaultdict(list)
THROTTLE_WINDOW = 3600
THROTTLE_MAX = 5


def known_logins():
    """Bereits freigegebene Logins aus /data/allowed-users."""
    f = DATA / "allowed-users"
    if not f.exists():
        return set()
    out = set()
    for line in f.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if line and not line.startswith("#"):
            out.add(line.lower())
    return out


def pending_logins():
    if not REQUESTS.exists():
        return set()
    out = set()
    for line in REQUESTS.read_text(encoding="utf-8").splitlines():
        parts = line.split("\t")
        if len(parts) >= 2:
            out.add(parts[1].lower())
    return out


def notify(login, note, ip):
    if not NTFY_URL:
        return
    title = f"Zugriffsanfrage: {login}"
    body = f"{login} bittet um Zugang zu dev-*.{DOMAIN}."
    if note:
        body += f"\n\nNotiz: {note}"
    body += f"\n\nIP: {ip}\n\nFreigeben:\n  devshare allow add {login}"
    req = urllib.request.Request(
        f"{NTFY_URL}/{NTFY_TOPIC}",
        data=body.encode("utf-8"),
        headers={
            # Cloudflare blockt den Standard-Python-User-Agent (Fehler 1010).
            "User-Agent": f"devshare-request/1.0 (+https://auth.{DOMAIN}/request)",
            "Title": title,
            "Priority": "default",
            "Tags": "key",
            "Click": f"https://auth.{DOMAIN}/request",
        },
        method="POST",
    )
    try:
        urllib.request.urlopen(req, timeout=10).read()
    except (urllib.error.URLError, OSError) as exc:
        print(f"ntfy fehlgeschlagen: {exc}", file=sys.stderr, flush=True)


def record(login, note, ip):
    DATA.mkdir(parents=True, exist_ok=True)
    stamp = time.strftime("%Y-%m-%dT%H:%M:%S")
    safe_note = (note or "").replace("\t", " ").replace("\n", " ")[:300]
    with REQUESTS.open("a", encoding="utf-8") as fh:
        fh.write(f"{stamp}\t{login}\t{ip}\t{safe_note}\n")


PAGE = """<!DOCTYPE html>
<html lang="de">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Zugang anfragen</title>
<style>
  :root {{ color-scheme: light dark; }}
  body {{ font-family: system-ui, sans-serif; max-width: 30rem; margin: 3rem auto;
         padding: 0 1.25rem; line-height: 1.6; }}
  h1 {{ font-size: 1.35rem; }}
  label {{ display: block; margin: 1.1rem 0 .3rem; font-size: .9rem; font-weight: 600; }}
  input, textarea {{ width: 100%; padding: .55rem .7rem; font: inherit;
        border: 1px solid #8884; border-radius: .45rem; background: transparent;
        color: inherit; }}
  button {{ margin-top: 1.4rem; padding: .6rem 1.2rem; font: inherit; font-weight: 600;
        border: 0; border-radius: .45rem; background: #2563eb; color: #fff; cursor: pointer; }}
  .muted {{ opacity: .7; font-size: .85rem; }}
  .msg {{ padding: .8rem 1rem; border-radius: .45rem; margin-bottom: 1.2rem; }}
  .ok {{ background: #16a34a22; border: 1px solid #16a34a55; }}
  .err {{ background: #dc262622; border: 1px solid #dc262655; }}
</style>
</head>
<body>
<h1>Zugang zu dev-*.{domain}</h1>
<p class="muted">Diese Seite ist fuer Dienste hinter devshare. Trage deinen
GitHub-Benutzernamen ein, dann wird der Zugang freigeschaltet.</p>
{message}
{form}
<p class="muted" style="margin-top:2rem">Zugang bekommst du nur mit genau dem
GitHub-Konto, das hier eingetragen wurde.</p>
</body>
</html>
"""

FORM = """<form method="post" action="/request">
  <label for="login">GitHub-Benutzername</label>
  <input id="login" name="login" required maxlength="39" autocomplete="username"
         placeholder="z. B. octocat">
  <label for="note">Wozu? (optional)</label>
  <textarea id="note" name="note" rows="3" maxlength="300"
            placeholder="Kurze Begruendung"></textarea>
  <button type="submit">Zugang anfragen</button>
</form>"""


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "devshare-request"

    def _send(self, code, body, ctype="text/html; charset=utf-8"):
        raw = body.encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(raw)))
        self.send_header("X-Content-Type-Options", "nosniff")
        self.end_headers()
        self.wfile.write(raw)

    def _page(self, code, message=""):
        self._send(code, PAGE.format(domain=escape(DOMAIN), message=message, form=FORM))

    def do_GET(self):
        if self.path.split("?")[0] not in ("/request", "/request/"):
            self._send(404, "Not Found\n", "text/plain; charset=utf-8")
            return
        self._page(200)

    def do_POST(self):
        if self.path.split("?")[0] not in ("/request", "/request/"):
            self._send(404, "Not Found\n", "text/plain; charset=utf-8")
            return

        length = int(self.headers.get("Content-Length") or 0)
        if length > 4096:
            self._page(413, '<div class="msg err">Anfrage zu gross.</div>')
            return
        raw = self.rfile.read(length).decode("utf-8", "replace")
        fields = {}
        for part in raw.split("&"):
            if "=" in part:
                k, v = part.split("=", 1)
                fields[k] = urllib.parse.unquote_plus(v)

        login = (fields.get("login") or "").strip().lstrip("@")
        note = (fields.get("note") or "").strip()
        ip = self.headers.get("X-Real-IP") or self.client_address[0]

        if not LOGIN_RE.match(login):
            self._page(400, '<div class="msg err">Das sieht nicht wie ein '
                            "GitHub-Benutzername aus.</div>")
            return

        if login.lower() in known_logins():
            self._page(200, f'<div class="msg ok"><strong>{escape(login)}</strong> '
                            "hat bereits Zugang. Melde dich einfach an.</div>")
            return

        now = time.time()
        THROTTLE[ip] = [t for t in THROTTLE[ip] if now - t < THROTTLE_WINDOW]
        if len(THROTTLE[ip]) >= THROTTLE_MAX:
            self._page(429, '<div class="msg err">Zu viele Anfragen. '
                            "Bitte spaeter erneut.</div>")
            return
        THROTTLE[ip].append(now)

        record(login, note, ip)
        notify(login, note, ip)
        print(f"Anfrage: {login} von {ip}", flush=True)

        self._page(200, f'<div class="msg ok">Anfrage fuer '
                        f"<strong>{escape(login)}</strong> ist eingegangen. "
                        "Du bekommst Zugang, sobald sie freigegeben wurde.</div>")

    def log_message(self, fmt, *args):
        print(f"{self.address_string()} {fmt % args}", flush=True)


if __name__ == "__main__":
    port = int(os.environ.get("DEVSHARE_PORT", "8089"))
    print(f"Zugriffsanfragen auf 127.0.0.1:{port}, Domain {DOMAIN}", flush=True)
    ThreadingHTTPServer(("0.0.0.0", port), Handler).serve_forever()
