#!/usr/bin/env python3
# Usage: local-registry.py PORT STORE_DIR   (needs no packages; accepts `swift package-registry publish`)
# Minimal local Swift package registry: accepts a publish (PUT /{scope}/{name}/{version}), stores the archive.
import http.server, os, sys, json, io
from email.parser import BytesParser
from email.policy import HTTP
ROOT = sys.argv[2]; PORT = int(sys.argv[1]); os.makedirs(ROOT, exist_ok=True)
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, f, *a): print("REQ", self.command, self.path, flush=True)
    def do_PUT(self):
        parts = self.path.strip("/").split("/")
        if len(parts) != 3: self.send_response(400); self.end_headers(); return
        scope, name, version = parts
        n = int(self.headers.get("Content-Length", 0)); body = self.rfile.read(n)
        ct = self.headers.get("Content-Type", "")
        print("HEADERS", dict(self.headers), flush=True)
        d = os.path.join(ROOT, scope, name, version); os.makedirs(d, exist_ok=True)
        open(os.path.join(d, "raw-body"), "wb").write(body)
        msg = BytesParser(policy=HTTP).parsebytes(b"Content-Type: " + ct.encode() + b"\r\nMIME-Version: 1.0\r\n\r\n" + body)
        got = []
        for part in msg.iter_parts():
            k = part.get_param("name", header="content-disposition") or "part"
            data = part.get_payload(decode=True) or b""
            open(os.path.join(d, k), "wb").write(data); got.append((k, len(data)))
        print("STORED", scope, name, version, got, flush=True)
        self.send_response(201); self.send_header("Content-Version", "1")
        self.send_header("Location", f"http://127.0.0.1:{PORT}/{scope}/{name}/{version}"); self.end_headers()
    def do_GET(self):
        self.send_response(200); self.send_header("Content-Version", "1"); self.end_headers(); self.wfile.write(b"{}")
http.server.HTTPServer(("127.0.0.1", PORT), H).serve_forever()
