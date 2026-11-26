#!/usr/bin/env python3
"""Serve only the pinned model assets to the iPad, with range support."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import unquote, urlsplit
import re

ROOT = Path(__file__).resolve().parents[1] / "Models"
FILES = {
    "Ternary-Bonsai-2.5-27B-Uncensored-PTQ1_0.gguf",
    "Ternary-Bonsai-2.5-27B-mmproj-Q8_0.gguf",
    "Ternary-Bonsai-2.5-27B-Uncensored-PQ2_0-mtp.gguf",
}

class Handler(BaseHTTPRequestHandler):
    def do_HEAD(self):
        self.serve(False)

    def do_GET(self):
        self.serve(True)

    def serve(self, body):
        name = unquote(urlsplit(self.path).path).lstrip("/")
        if name not in FILES or not (ROOT / name).is_file():
            self.send_error(404)
            return
        path = ROOT / name
        size = path.stat().st_size
        start, end, code = 0, size - 1, 200
        if value := self.headers.get("Range"):
            match = re.fullmatch(r"bytes=(\d+)-(\d*)", value)
            if not match:
                self.send_error(416)
                return
            start = int(match[1])
            end = min(int(match[2]) if match[2] else end, end)
            if start > end:
                self.send_error(416)
                return
            code = 206
        self.send_response(code)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Content-Length", str(end - start + 1))
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Last-Modified", self.date_time_string(path.stat().st_mtime))
        if code == 206:
            self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
        self.end_headers()
        if body:
            try:
                with path.open("rb") as source:
                    source.seek(start)
                    remaining = end - start + 1
                    while remaining:
                        data = source.read(min(1024 * 1024, remaining))
                        if not data:
                            break
                        self.wfile.write(data)
                        remaining -= len(data)
            except (BrokenPipeError, ConnectionResetError):
                pass

print(f"Serving pinned models on port 8766 from {ROOT}", flush=True)
ThreadingHTTPServer(("0.0.0.0", 8766), Handler).serve_forever()
