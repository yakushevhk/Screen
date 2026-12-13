#!/usr/bin/env python3
"""Small self-hosted open-source share/preset server for Open Studio Native.

This is intentionally dependency-free. Run it behind HTTPS/a reverse proxy for
internet exposure. Without --token it is suitable only for a trusted network.
"""
import argparse
import json
import os
import secrets
import shutil
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path


def safe_name(value):
    value = os.path.basename(value).replace("\x00", "")
    return value or "file.bin"


def make_handler(root, token, public_base):
    class ShareHandler(BaseHTTPRequestHandler):
        server_version = "OpenStudioShare/1.0"

        def log_message(self, fmt, *args):
            print(fmt % args, flush=True)

        def authorized(self):
            if not token:
                return True
            return self.headers.get("Authorization") == f"Bearer {token}"

        def json_response(self, payload, status=200):
            body = json.dumps(payload).encode()
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def read_body(self, destination):
            length = int(self.headers.get("Content-Length", "0"))
            remaining = length
            with open(destination, "wb") as output:
                while remaining:
                    chunk = self.rfile.read(min(1024 * 1024, remaining))
                    if not chunk:
                        break
                    output.write(chunk)
                    remaining -= len(chunk)
            return remaining == 0

        def do_PUT(self):
            if not self.authorized():
                self.json_response({"error": "unauthorized"}, 401)
                return
            parsed = urllib.parse.urlparse(self.path)
            parts = [urllib.parse.unquote(x) for x in parsed.path.split("/") if x]
            if len(parts) >= 2 and parts[0] == "upload":
                filename = safe_name(parts[-1])
                file_id = secrets.token_urlsafe(15)
                directory = Path(root) / file_id
                directory.mkdir(parents=True, exist_ok=False)
                destination = directory / filename
                if not self.read_body(destination):
                    self.json_response({"error": "truncated upload"}, 400)
                    return
                base = public_base or f"http://{self.headers.get('Host', 'localhost')}"
                url = f"{base}/f/{file_id}/{urllib.parse.quote(filename)}"
                self.json_response({"url": url, "id": file_id, "bytes": destination.stat().st_size})
                return
            if parts == ["api", "presets"]:
                destination = Path(root) / "presets.json"
                temporary = destination.with_suffix(".tmp")
                if not self.read_body(temporary):
                    self.json_response({"error": "truncated upload"}, 400)
                    return
                try:
                    payload = json.loads(temporary.read_text() or "{}")
                    if not isinstance(payload, dict):
                        raise ValueError("preset payload must be an object")
                except Exception as error:
                    temporary.unlink(missing_ok=True)
                    self.json_response({"error": str(error)}, 400)
                    return
                shutil.move(str(temporary), str(destination))
                self.json_response({"ok": True, "presets": len(payload)})
                return
            self.json_response({"error": "not found"}, 404)

        def do_GET(self):
            parsed = urllib.parse.urlparse(self.path)
            parts = [urllib.parse.unquote(x) for x in parsed.path.split("/") if x]
            if parts == ["api", "presets"]:
                if not self.authorized():
                    self.json_response({"error": "unauthorized"}, 401)
                    return
                path = Path(root) / "presets.json"
                data = path.read_bytes() if path.exists() else b"{}"
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)
                return
            if len(parts) >= 3 and parts[0] == "f":
                file_id = parts[1]
                filename = safe_name(parts[-1])
                if "/" in file_id or ".." in file_id:
                    self.send_error(404)
                    return
                path = Path(root) / file_id / filename
                if not path.exists() or not path.is_file():
                    self.send_error(404)
                    return
                content_type = "video/mp4" if filename.lower().endswith(".mp4") else "application/octet-stream"
                if filename.lower().endswith(".gif"):
                    content_type = "image/gif"
                elif filename.lower().endswith(".mov"):
                    content_type = "video/quicktime"
                self.send_response(200)
                self.send_header("Content-Type", content_type)
                self.send_header("Content-Length", str(path.stat().st_size))
                self.end_headers()
                with open(path, "rb") as source:
                    shutil.copyfileobj(source, self.wfile, 1024 * 1024)
                return
            self.json_response({"service": "openstudio-share", "ok": True})

    return ShareHandler


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8787)
    parser.add_argument("--root", default=os.path.expanduser("~/OpenStudioShare"))
    parser.add_argument("--token", default=os.environ.get("OPENSTUDIO_SHARE_TOKEN", ""))
    parser.add_argument("--public-base", default=os.environ.get("OPENSTUDIO_SHARE_PUBLIC_BASE", ""))
    args = parser.parse_args()
    Path(args.root).mkdir(parents=True, exist_ok=True)
    server = ThreadingHTTPServer((args.host, args.port), make_handler(args.root, args.token, args.public_base.rstrip("/")))
    print(f"Open Studio share server listening on http://{args.host}:{args.port}", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
