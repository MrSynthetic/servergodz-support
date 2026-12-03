#!/usr/bin/env python3
"""ServerGodz Support installer signer (runs on pve1 CT 203, internal only).

servergodz.co.uk asks it for a customer's personal installer:

  POST /build  {"platform": "windows"|"linux"|"android", "token": "<ENROLL TOKEN>"}
  headers: x-sg-timestamp, x-sg-signature = hex(HMAC-SHA256(secret, ts + "." + body))

* windows / linux: the stock release file is returned as-is; the website names
  the download ...-sgenroll-<TOKEN>.exe/.AppImage and the app reads the token
  from its own file name.
* android: the token is written into assets/flutter_assets/assets/sg_enroll.txt
  inside the APK, which is then zip-aligned and re-signed with the ServerGodz
  Support key (the same key as every published APK, so updates still install).

Only the web server's address may call it, and every request must be signed.
Templates live in /var/lib/sg-signer/templates (see sg-signer-fetch).
"""
import hashlib
import hmac
import json
import os
import re
import shutil
import subprocess
import tempfile
import time
import zipfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

LISTEN = os.environ.get("SG_SIGNER_LISTEN", "10.10.10.203")
PORT = int(os.environ.get("SG_SIGNER_PORT", "8790"))
ALLOWED = set(filter(None, os.environ.get("SG_SIGNER_ALLOWED", "10.10.10.20").split(",")))
SECRET = open(os.environ.get("SG_SIGNER_SECRET_FILE", "/etc/sg-signer/secret"), "rb").read().strip()
KEYSTORE = os.environ.get("SG_SIGNER_KEYSTORE", "/etc/sg-signer/servergodz-support.jks")
KS_PASS_FILE = os.environ.get("SG_SIGNER_KS_PASS_FILE", "/etc/sg-signer/keystore-password.txt")
KS_ALIAS = os.environ.get("SG_SIGNER_KS_ALIAS", "servergodz-support")
TEMPLATES = os.environ.get("SG_SIGNER_TEMPLATES", "/var/lib/sg-signer/templates")
FILES = {
    "windows": "windows-x86_64.exe",
    "linux": "linux-x86_64.AppImage",
    "android": "android-universal.apk",
}
ASSET = "assets/flutter_assets/assets/sg_enroll.txt"
TOKEN_RE = re.compile(r"^[A-Z0-9]{16,64}$")
SEEN: dict[str, float] = {}


def log(msg: str) -> None:
    print(time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), msg, flush=True)


def personal_apk(token: str, workdir: str) -> str:
    src = os.path.join(TEMPLATES, FILES["android"])
    staged = os.path.join(workdir, "staged.apk")
    aligned = os.path.join(workdir, "aligned.apk")
    with zipfile.ZipFile(src) as zin, zipfile.ZipFile(staged, "w") as zout:
        if ASSET not in zin.namelist():
            raise RuntimeError("template APK has no enrollment placeholder")
        for item in zin.infolist():
            name = item.filename
            # Drop the old v1 signature; apksigner writes a fresh one.
            if name.startswith("META-INF/") and (
                name.endswith((".SF", ".RSA", ".EC", ".DSA")) or name == "META-INF/MANIFEST.MF"
            ):
                continue
            data = token.encode() + b"\n" if name == ASSET else zin.read(name)
            info = zipfile.ZipInfo(name, date_time=item.date_time)
            info.compress_type = item.compress_type
            info.external_attr = item.external_attr
            zout.writestr(info, data)
    subprocess.run(["zipalign", "-p", "-f", "4", staged, aligned], check=True,
                   stdout=subprocess.DEVNULL)
    subprocess.run(
        ["apksigner", "sign", "--ks", KEYSTORE, "--ks-key-alias", KS_ALIAS,
         "--ks-pass", f"file:{KS_PASS_FILE}",
         "--v1-signing-enabled", "true", "--v2-signing-enabled", "true",
         "--v3-signing-enabled", "true", aligned],
        check=True, stdout=subprocess.DEVNULL,
    )
    return aligned


class Handler(BaseHTTPRequestHandler):
    server_version = "sg-signer"

    def log_message(self, fmt, *args):  # quieter default logging
        pass

    def fail(self, code: int, why: str) -> None:
        log(f"{self.client_address[0]} {code} {why}")
        body = json.dumps({"error": why}).encode()
        self.send_response(code)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path == "/healthz" and self.client_address[0] in ALLOWED | {"127.0.0.1"}:
            ok = all(os.path.isfile(os.path.join(TEMPLATES, f)) for f in FILES.values())
            body = json.dumps({"ok": ok}).encode()
            self.send_response(200 if ok else 503)
            self.send_header("content-length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        self.fail(404, "not found")

    def do_POST(self):
        if self.client_address[0] not in ALLOWED:
            return self.fail(403, "address not allowed")
        if self.path != "/build":
            return self.fail(404, "not found")
        length = int(self.headers.get("content-length") or 0)
        if length <= 0 or length > 4096:
            return self.fail(400, "bad body")
        body = self.rfile.read(length)
        ts = self.headers.get("x-sg-timestamp", "")
        sig = self.headers.get("x-sg-signature", "")
        expected = hmac.new(SECRET, ts.encode() + b"." + body, hashlib.sha256).hexdigest()
        if not ts.isdigit() or abs(time.time() - int(ts)) > 300 or not hmac.compare_digest(sig, expected):
            return self.fail(401, "bad signature")
        now = time.time()
        for k, t in list(SEEN.items()):
            if now - t > 600:
                del SEEN[k]
        if sig in SEEN:
            return self.fail(401, "replayed")
        SEEN[sig] = now
        try:
            req = json.loads(body)
            platform, token = req["platform"], req["token"]
        except Exception:
            return self.fail(400, "bad json")
        if platform not in FILES or not isinstance(token, str) or not TOKEN_RE.match(token):
            return self.fail(400, "bad request")
        workdir = tempfile.mkdtemp(prefix="sg-")
        try:
            path = personal_apk(token, workdir) if platform == "android" \
                else os.path.join(TEMPLATES, FILES[platform])
            size = os.path.getsize(path)
            self.send_response(200)
            self.send_header("content-type", "application/octet-stream")
            self.send_header("content-length", str(size))
            self.end_headers()
            with open(path, "rb") as f:
                shutil.copyfileobj(f, self.wfile, 1024 * 1024)
            log(f"{self.client_address[0]} 200 {platform} {token[:4]}… {size} bytes")
        except Exception as e:  # noqa: BLE001
            self.fail(500, f"build failed: {type(e).__name__}")
        finally:
            shutil.rmtree(workdir, ignore_errors=True)


if __name__ == "__main__":
    log(f"listening on {LISTEN}:{PORT}, allowed {sorted(ALLOWED)}")
    ThreadingHTTPServer((LISTEN, PORT), Handler).serve_forever()
