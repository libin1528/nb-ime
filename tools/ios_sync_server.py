#!/usr/bin/env python3
"""NB 输入法 Mac → iPhone 局域网轻量同步服务（零第三方依赖）。

将本机 ~/Library/Application Support/NBIME/ 下的 hotwords.txt、memory.md 与偏好设置
通过局域网只读 HTTP 提供给同一 Wi-Fi 下的 iPhone 版 NB 输入法，个人隐私不入库。

    python3 tools/ios_sync_server.py --port 16119
"""
import argparse
import json
import os
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

NB_DIR = os.path.expanduser("~/Library/Application Support/NBIME")


def read_text(name: str) -> str:
    path = os.path.join(NB_DIR, name)
    if not os.path.exists(path):
        return ""
    with open(path, "r", encoding="utf-8", errors="replace") as f:
        return f.read()


def read_config() -> dict:
    path = os.path.join(NB_DIR, "config.json")
    if not os.path.exists(path):
        return {}
    try:
        with open(path, "r", encoding="utf-8") as f:
            return json.load(f)
    except Exception:
        return {}


class SyncHandler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        pass

    def _send_json(self, code: int, payload: dict):
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path == "/health":
            self._send_json(200, {"status": "ok"})
            return
        if self.path == "/nb/sync/profile":
            cfg = read_config()
            payload = {
                "status": "ok",
                "updatedAt": time.time(),
                "hotwords": read_text("hotwords.txt"),
                "memory": read_text("memory.md"),
                "preferences": {
                    "polishProvider": cfg.get("polishProvider", "flash"),
                    "polishClean": cfg.get("polishClean", "strong"),
                    "polishFormat": cfg.get("polishFormat", "mid"),
                    "stripShortTrailingPeriod": cfg.get("stripShortTrailingPeriod", True),
                    "commaBetween": cfg.get("commaBetween", True),
                    "language": cfg.get("language", "auto"),
                },
            }
            self._send_json(200, payload)
            return
        self._send_json(404, {"error": "not_found"})


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--host", default="0.0.0.0")
    parser.add_argument("--port", type=int, default=16119)
    args = parser.parse_args()
    srv = ThreadingHTTPServer((args.host, args.port), SyncHandler)
    print(f"NBIME iOS Sync Server listening on http://{args.host}:{args.port}", flush=True)
    srv.serve_forever()


if __name__ == "__main__":
    main()
