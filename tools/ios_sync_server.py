#!/usr/bin/env python3
"""NB 输入法 Mac ↔ iPhone 局域网双向轻量同步服务（零第三方依赖）。

- GET  /nb/sync/profile  ：Mac → iPhone 拉取最新 hotwords.txt、memory.md 与偏好设置
- POST /nb/sync/feedback ：iPhone → Mac 回传已确认发送的改稿学习样本（追加写入 edits/edits.jsonl）
                           及手机端采纳的个人记忆条目（安全追加至 memory.md）

    python3 tools/ios_sync_server.py --port 16119
"""
import argparse
import json
import os
import time
from datetime import datetime, timezone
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


def append_edits_jsonl(items: list) -> int:
    if not items:
        return 0
    edits_dir = os.path.join(NB_DIR, "edits")
    os.makedirs(edits_dir, exist_ok=True)
    path = os.path.join(edits_dir, "edits.jsonl")
    written = 0
    with open(path, "a", encoding="utf-8") as f:
        for item in items:
            if not isinstance(item, dict):
                continue
            typed = str(item.get("before", "")).strip()
            final = str(item.get("after", "")).strip()
            inst = str(item.get("instruction", "")).strip()
            if not typed or not final or typed == final:
                continue
            row = {
                "time": item.get("time") or datetime.now(timezone.utc).isoformat(),
                "typed": typed,
                "final": final,
                "instruction": inst,
                "source": "ios-edit",
            }
            f.write(json.dumps(row, ensure_ascii=False) + "\n")
            written += 1
    return written


def append_memory_lines(lines: list) -> int:
    if not lines:
        return 0
    os.makedirs(NB_DIR, exist_ok=True)
    path = os.path.join(NB_DIR, "memory.md")
    existing = read_text("memory.md")
    added = []
    for raw in lines:
        line = str(raw).strip()
        if not line:
            continue
        if line not in existing:
            added.append(line)
    if not added:
        return 0
    prefix = "" if (not existing or existing.endswith("\n")) else "\n"
    with open(path, "a", encoding="utf-8") as f:
        f.write(prefix + "\n".join(added) + "\n")
    return len(added)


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

    def do_POST(self):
        if self.path != "/nb/sync/feedback":
            self._send_json(404, {"error": "not_found"})
            return
        try:
            length = int(self.headers.get("Content-Length", "0"))
            raw = self.rfile.read(min(length, 512_000))
            data = json.loads(raw.decode("utf-8"))
        except Exception:
            self._send_json(400, {"error": "invalid_json"})
            return
        edits = data.get("edits") if isinstance(data.get("edits"), list) else []
        mem_lines = data.get("memoryLines") if isinstance(data.get("memoryLines"), list) else []
        written_edits = append_edits_jsonl(edits)
        written_mem = append_memory_lines(mem_lines)
        self._send_json(200, {
            "status": "ok",
            "writtenEdits": written_edits,
            "writtenMemoryLines": written_mem,
        })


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
