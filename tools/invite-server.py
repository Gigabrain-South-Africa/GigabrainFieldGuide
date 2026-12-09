#!/usr/bin/env python3
"""One-time VPN invite links for GigaFrost.

Serves GET /vpn-invite/<token> on 127.0.0.1 (behind the HTTPS proxy). Each token maps to one
WireGuard config created by `gigafrost vpn share`. The file is deleted on first download, and
links older than their expiry are refused and removed. Tokens are 128-bit random hex.
"""
import argparse, http.server, os, pathlib, re, time

ap = argparse.ArgumentParser()
ap.add_argument("--dir", required=True)
ap.add_argument("--port", type=int, default=8099)
args = ap.parse_args()
DIR = pathlib.Path(args.dir)
TOKEN = re.compile(r"^/vpn-invite/([0-9a-f]{32})/?$")


class H(http.server.BaseHTTPRequestHandler):
    server_version = "gigafrost-invite"

    def _send(self, code, body, ctype="text/plain; charset=utf-8", extra=None):
        data = body.encode() if isinstance(body, str) else body
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Cache-Control", "no-store")
        for k, v in (extra or {}).items():
            self.send_header(k, v)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        m = TOKEN.match(self.path)
        if not m:
            return self._send(404, "Not found\n")
        tok = m.group(1)
        exp = DIR / f"{tok}.expires"
        files = list(DIR.glob(f"{tok}.*"))
        conf = [f for f in files if not f.name.endswith(".expires")]
        if not conf:
            return self._send(410, "This link has already been used or has expired. Ask your admin for a new one.\n")
        if exp.exists() and time.time() > int(exp.read_text().strip() or 0):
            for f in files:
                f.unlink(missing_ok=True)
            return self._send(410, "This link has expired. Ask your admin for a new one.\n")
        name = conf[0].name.split(".", 1)[1]
        body = conf[0].read_bytes()
        for f in files:
            f.unlink(missing_ok=True)
        self._send(200, body, "application/octet-stream",
                   {"Content-Disposition": f'attachment; filename="{name}.conf"'})

    def log_message(self, fmt, *a):  # no tokens in logs
        pass


http.server.ThreadingHTTPServer(("127.0.0.1", args.port), H).serve_forever()
