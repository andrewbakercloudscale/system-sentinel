#!/usr/bin/env python3
"""A stand-in for AWS on 127.0.0.1, to test MetricsProbe without an account.

It checks the sign-in signature with openssl and the CA, written separately from the Swift
code, and applies the same rule as template.yaml: a Mac may only PUT its own file name.
It shows our side is right as documented. Only the real AWS proves AWS agrees.
Usage: mock-aws.py PORT CA.pem"""
import base64, gzip, hashlib, hmac, json, re, subprocess, sys, tempfile, os
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import urlsplit, parse_qsl, quote

PORT, CA = int(sys.argv[1]), sys.argv[2]
SECRET, sessions = "mock-secret", {}
sha = lambda b: hashlib.sha256(b).hexdigest()

def ssl(*a, data=None):
    return subprocess.run(["openssl", *a], input=data, capture_output=True)

class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def answer(self, code, body=b""):
        self.send_response(code); self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
    def canonical(self, body_hash, signed):
        u = urlsplit(self.path)
        q = "&".join(sorted(f"{quote(k, safe='-_.~')}={quote(v, safe='-_.~')}" for k, v in parse_qsl(u.query, keep_blank_values=True)))
        return "\n".join([self.command, u.path or "/", q, "".join(f"{h}:{self.headers[h].strip()}\n" for h in signed.split(";")), signed, body_hash])
    def handle_any(self):
        body = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        auth = self.headers.get("Authorization", "")
        m = re.match(r"(\S+) Credential=([^/]+)/([^,]+), ?SignedHeaders=([^,]+), ?Signature=(\w+)$", auth)
        if not m: return self.answer(400, b"no authorization")
        alg, who, scope, signed, sig = m.groups()
        return (self.sign_in if self.path == "/sessions" else self.s3)(body, alg, who, scope, signed, sig)
    do_GET = do_PUT = do_POST = do_DELETE = handle_any

    def sign_in(self, body, alg, who, scope, signed, sig):
        with tempfile.TemporaryDirectory() as t:
            p = lambda n: os.path.join(t, n)
            open(p("c.der"), "wb").write(base64.b64decode(self.headers["X-Amz-X509"]))
            ssl("x509", "-inform", "DER", "-in", p("c.der"), "-out", p("c.pem"))
            open(p("k.pem"), "wb").write(ssl("x509", "-in", p("c.pem"), "-noout", "-pubkey").stdout)
            if ssl("verify", "-CAfile", CA, "-purpose", "sslclient", p("c.pem")).returncode: return self.answer(403, b"untrusted certificate")
            serial = int(ssl("x509", "-in", p("c.pem"), "-noout", "-serial").stdout.decode().strip().split("=")[1], 16)
            if str(serial) != who: return self.answer(403, b"wrong serial")
            if not {"host", "x-amz-date", "x-amz-x509"} <= set(signed.split(";")): return self.answer(403, b"headers not signed")
            text = "\n".join([alg, self.headers["X-Amz-Date"], scope, sha(self.canonical(sha(body), signed).encode())])
            open(p("sig"), "wb").write(bytes.fromhex(sig))
            if ssl("dgst", "-sha256", "-verify", p("k.pem"), "-signature", p("sig"), data=text.encode()).returncode: return self.answer(403, b"bad signature")
            cn = ssl("x509", "-in", p("c.pem"), "-noout", "-subject", "-nameopt", "multiline").stdout.decode().split("commonName")[1].split("=")[1].split("\n")[0].strip()
        sessions[f"KEY{len(sessions)}"] = cn
        exp = (datetime.now(timezone.utc) + timedelta(hours=1)).strftime("%Y-%m-%dT%H:%M:%SZ")
        self.answer(201, json.dumps({"credentialSet": [{"credentials": {"accessKeyId": f"KEY{len(sessions)-1}", "secretAccessKey": SECRET, "sessionToken": "tok", "expiration": exp}}]}).encode())

    def s3(self, body, alg, who, scope, signed, sig):
        if sha(body) != self.headers["X-Amz-Content-Sha256"] or self.headers["X-Amz-Security-Token"] != "tok": return self.answer(400, b"bad body hash or token")
        k = ("AWS4" + SECRET).encode()
        for part in scope.split("/"): k = hmac.new(k, part.encode(), hashlib.sha256).digest()
        text = "\n".join([alg, self.headers["X-Amz-Date"], scope, sha(self.canonical(sha(body), signed).encode())])
        # 401, not 403: a broken signature must not look like a refusal by the access rule.
        if hmac.new(k, text.encode(), hashlib.sha256).hexdigest() != sig: return self.answer(401, b"bad signature")
        cn = re.escape(sessions[who])
        mine = re.match(r"/[^/]+/raw/.*/" + cn + r"\.json\.gz$", self.path)
        # netdiag/<CN>/...: the network checks ("Diagnose my network"), any file in the Mac's own folder.
        diag = re.match(r"/[^/]+/netdiag/" + cn + r"/.+", urlsplit(self.path).path)
        if self.command != "PUT" or not (mine or diag): return self.answer(403, b"AccessDenied")
        print("stored", self.path, gzip.decompress(body).decode() if mine else f"{len(body)} bytes", flush=True)
        self.answer(200)

HTTPServer(("127.0.0.1", PORT), H).serve_forever()
