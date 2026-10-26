#!/usr/bin/env python3
"""ESO frontend demo host; Python standard library only, compatible with 3.9+."""
import argparse
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import signal
from urllib.parse import unquote, urlsplit

DIST = Path(__file__).resolve().parent / "dist"
MARKER = b"eso-demo-20261026\n"

class DemoHandler(SimpleHTTPRequestHandler):
    extensions_map = dict(SimpleHTTPRequestHandler.extensions_map,
                          **{".js": "application/javascript", ".css": "text/css",
                             ".woff": "font/woff", ".woff2": "font/woff2"})

    def end_headers(self):
        self.send_header("Cache-Control", "no-cache")
        self.send_header("X-Content-Type-Options", "nosniff")
        super().end_headers()

    def reply(self, status, body, content_type):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def send_head(self):
        path = unquote(urlsplit(self.path).path)
        if path == "/healthz":
            self.reply(200, MARKER, "text/plain; charset=utf-8")
            return None
        if path == "/api" or path.startswith("/api/"):
            self.reply(404, b'{"message":"frontend demo only; no backend API"}',
                       "application/json")
            return None
        candidate = (DIST / path.lstrip("/")).resolve()
        if not candidate.is_relative_to(DIST.resolve()):
            self.send_error(403)
            return None
        if candidate.is_dir() and not (candidate / "index.html").is_file():
            self.send_error(404)
            return None
        if not candidate.exists() and not Path(path).suffix and not path.startswith(("/assets/", "/images/")):
            self.path = "/index.html"
        return super().send_head()

def stop_server(*_):
    raise KeyboardInterrupt

def main():
    parser = argparse.ArgumentParser(description="ESO frontend demo host")
    parser.add_argument("--bind", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8088)
    args = parser.parse_args()
    if not 1 <= args.port <= 65535:
        parser.error("port must be between 1 and 65535")
    if not (DIST / "index.html").is_file():
        parser.error("dist/index.html is missing")
    signal.signal(signal.SIGTERM, stop_server)
    with ThreadingHTTPServer((args.bind, args.port), partial(DemoHandler, directory=str(DIST))) as server:
        print("ESO demo: http://{}:{}/#/login".format(args.bind, args.port), flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass

if __name__ == "__main__":
    main()
