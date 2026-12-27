"""Single-process, loopback-only NB voice gateway. TLS terminates at the trusted ingress."""
import argparse
import asyncio
import base64
import ctypes as c
import hashlib
import json
import logging
from pathlib import Path
import re
import sys
import time
import uuid

import aiohttp
from aiohttp import web, WSMsgType
from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey

ROOT = "/nb/v2/"
ASR = "ws://127.0.0.1:6016"
ROUTES = {
    ("GET", "local/status"): "http://127.0.0.1:6017/health",
    ("GET", "flash/status"): "http://127.0.0.1:6018/nb/polish/flash/status",
    ("GET", "ai/status"): "http://127.0.0.1:6018/nb/ai/status",
    ("POST", "local"): "http://127.0.0.1:6017/v1/chat/completions",
    ("POST", "flash"): "http://127.0.0.1:6018/nb/polish/flash",
    ("POST", "ai"): "http://127.0.0.1:6018/nb/ai",
}
MAX_BLOCKS = 6000
MAX_AUDIO = 4 * 1024 * 1024
TTL = 120
log = logging.getLogger("nb.voice.v2")


def load_opus(path):
    if sys.byteorder != "little" or not Path(path).is_absolute():
        raise ValueError("Require little endian and an absolute path to libopus")
    lib = c.CDLL(str(Path(path).resolve(strict=True)))
    lib.opus_decoder_create.argtypes = [c.c_int, c.c_int, c.POINTER(c.c_int)]
    lib.opus_decoder_create.restype = c.c_void_p
    lib.opus_decoder_destroy.argtypes = [c.c_void_p]
    lib.opus_decoder_destroy.restype = None
    lib.opus_decode_float.argtypes = [c.c_void_p, c.c_char_p, c.c_int, c.POINTER(c.c_float), c.c_int, c.c_int]
    lib.opus_decode_float.restype = c.c_int
    return lib


def packets(data):
    offset = count = 0
    while offset < len(data):
        size = int.from_bytes(data[offset:offset + 2], "big")
        offset += 2
        if not 1 <= size <= 1275 or offset + size > len(data) or count >= 10:
            raise ValueError("invalid opus packet")
        yield data[offset:offset + size]
        offset += size
        count += 1
    if not count:
        raise ValueError("empty block")


class Utterance:
    def __init__(self, context, language):
        self.context, self.language = context, language
        self.blocks = []
        self.size = 0
        self.committed = False
        self.updated = time.monotonic()
        self.changed = asyncio.Event()
        self.job = None
        self.owner = None
        self.delivery = None

    def append(self, seq, block):
        if seq < len(self.blocks) and self.blocks[seq] == block:
            return
        if self.committed or seq != len(self.blocks) or seq >= MAX_BLOCKS:
            raise ValueError("invalid sequence")
        if self.size + len(block) > MAX_AUDIO:
            raise ValueError("too much audio")
        list(packets(block))  # validate boundaries before ACK
        self.size += len(block)
        self.blocks.append(block)
        self.changed.set()

    async def recognize(self, client, lib):
        # A fresh CapsWriter socket owns each attempt. Replay on upstream failure only.
        for attempt in range(2):
            err = c.c_int()
            decoder = lib.opus_decoder_create(16000, 1, c.byref(err))
            if not decoder:
                return None
            try:
                return await self.stream(client, lib, decoder)
            except (TimeoutError, aiohttp.ClientError, OSError, ValueError):
                if attempt:
                    return None
                await asyncio.sleep(0.25)
            finally:
                lib.opus_decoder_destroy(decoder)

    async def stream(self, client, lib, decoder):
        tid = str(uuid.uuid4())
        fields = dict(task_id=tid, source="mic", time_start=time.time(), seg_duration=60.0,
                      seg_overlap=4.0, context=self.context, language=self.language)
        samples = (c.c_float * 960)()
        async with client.ws_connect(ASR, protocols=["binary"], heartbeat=20) as upstream:
            # Keep draining throughout capture, including while the phone is offline.
            # aiohttp handles upstream ping/pong only while receive is being driven.
            async def read_result():
                async for msg in upstream:
                    if msg.type in (WSMsgType.TEXT, WSMsgType.BINARY):
                        result = json.loads(msg.data)
                        if (isinstance(result, dict) and result.get("task_id") == tid and result.get("is_final") is True
                                and isinstance(result.get("text"), str)):
                            return result["text"]
                raise ConnectionError("ASR closed")

            reader = asyncio.create_task(read_result())
            try:
                await self.send_audio(upstream, fields, lib, decoder, samples, reader)
                return await asyncio.wait_for(reader, timeout=20)
            finally:
                reader.cancel()
                await asyncio.gather(reader, return_exceptions=True)

    async def send_audio(self, upstream, fields, lib, decoder, samples, reader):
        pos = total = 0
        while True:
            while pos < len(self.blocks):
                pcm = bytearray()
                for packet in packets(self.blocks[pos]):
                    n = lib.opus_decode_float(decoder, packet, len(packet), samples, 960, 0)
                    total += n
                    if n <= 0 or total > 16000 * 305:
                        raise ValueError("invalid duration")
                    pcm.extend(c.string_at(samples, n * 4))
                await asyncio.wait_for(upstream.send_json(dict(fields, is_final=False,
                    data=base64.b64encode(pcm).decode("ascii"))), 5)
                pos += 1
            if self.committed:
                break
            self.changed.clear()
            if reader.done():
                raise ConnectionError("ASR disconnected while recording")
            await self.changed.wait()
        await asyncio.wait_for(upstream.send_json(dict(fields, data="", is_final=True)), 5)



class Gateway:
    def __init__(self, key_file, lib):
        self.key_file = key_file
        self.lib = lib
        self.sessions = {}
        self.nonces = {}
        self.sockets = {}
        self.busy = set()
        self.keys = self.read_keys()

    def read_keys(self):
        keys = {}
        for line in self.key_file.read_text(encoding="utf-8").splitlines():
            if line.strip() and not line.startswith("#"):
                raw = base64.b64decode(line.strip(), validate=True)
                keys[hashlib.sha256(raw).hexdigest()] = Ed25519PublicKey.from_public_bytes(raw)
        return keys

    def forget(self, key):
        turn = self.sessions.pop(key, None)
        if turn and turn.job:
            turn.job.cancel()
        if turn and turn.delivery and turn.delivery is not asyncio.current_task():
            turn.delivery.cancel()

    async def cleanup(self):
        while True:
            await asyncio.sleep(5)
            try:
                self.keys = self.read_keys()
            except (OSError, ValueError):
                self.keys = {}
                log.warning("Device allowlist unavailable")
            now = time.monotonic()
            self.nonces = {k: v for k, v in self.nonces.items() if now < v}
            for key, turn in list(self.sessions.items()):
                if key[0] not in self.keys or now - turn.updated > TTL:
                    self.forget(key)
            for ws, device in list(self.sockets.items()):
                if device not in self.keys:
                    await ws.close(code=1008)

    async def lifecycle(self, app):
        async with aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=18, connect=4),
                                         cookie_jar=aiohttp.DummyCookieJar()) as self.client:
            task = asyncio.create_task(self.cleanup())
            try:
                yield
            finally:
                task.cancel()
                jobs = [t for s in self.sessions.values() for t in (s.job, s.delivery) if t]
                for job in jobs:
                    job.cancel()
                await asyncio.gather(task, *jobs, return_exceptions=True)

    async def authenticate(self, req):
        if req.query_string or req.headers.get("Origin") or req.headers.get("Content-Encoding"):
            raise web.HTTPForbidden()
        auth = req.headers.get("Authorization", "")
        match = re.fullmatch(r"NB2 ([0-9a-f]{64})\.(\d{10})\.([0-9a-f]{32})\.([a-zA-Z0-9+/]{86}==)", auth)
        if not match:
            raise web.HTTPUnauthorized()
        device, stamp, nonce, signature = match.groups()
        if device not in self.keys or abs(time.time() - int(stamp)) > 60:
            raise web.HTTPUnauthorized()
        body = await req.read()
        message = "\n".join(["NB2", device, stamp, nonce, req.method, req.path,
                             hashlib.sha256(body).hexdigest()]).encode()
        try:
            self.keys[device].verify(base64.b64decode(signature, validate=True), message)
        except (InvalidSignature, ValueError, KeyError):
            raise web.HTTPUnauthorized() from None
        if abs(time.time() - int(stamp)) > 60 or (device, nonce) in self.nonces or len(self.nonces) >= 8192:
            raise web.HTTPUnauthorized()
        self.nonces[device, nonce] = time.monotonic() + 125
        return device

    async def proxy(self, req):
        device = await self.authenticate(req)
        target = ROUTES[req.method, req.path[len(ROOT):]]
        if (device, target) in self.busy or len(self.busy) >= 16:
            raise web.HTTPTooManyRequests()
        body = await req.read()
        is_ai_req = False
        if req.method == "POST":
            try:
                data = json.loads(body)
                if not isinstance(data, dict):
                    raise ValueError
                if req.path.endswith("/local"):
                    # Allow only the two existing keyboard payloads, never arbitrary model options.
                    allowed = {"messages", "temperature", "max_tokens", "cache_prompt", "chat_template_kwargs"}
                    if (data.keys() - allowed or data.get("max_tokens") not in (1024, 2048)
                            or not isinstance(data.get("messages"), list)
                            or len(data["messages"]) != 2):
                        raise ValueError
                    for msg, role in zip(data["messages"], ("system", "user")):
                        if (not isinstance(msg, dict) or set(msg) != {"role", "content"}
                                or msg["role"] != role or not isinstance(msg["content"], str)):
                            raise ValueError
                    data.update(chat_template_kwargs={"enable_thinking": False},
                                temperature=0.42 if data.get("temperature") == 0.42 else 0, cache_prompt=True)
                elif req.path.endswith("/ai"):
                    is_ai_req = True
                    allowed = {"messages", "temperature", "max_tokens", "response_format"}
                    msgs = data.get("messages")
                    if (data.keys() - allowed or not isinstance(msgs, list) or not (1 <= len(msgs) <= 24)):
                        raise ValueError
                    for msg in msgs:
                        if (not isinstance(msg, dict) or set(msg) != {"role", "content"}
                                or msg["role"] not in ("system", "user", "assistant")
                                or not isinstance(msg["content"], str)):
                            raise ValueError
                    temp = data.get("temperature", 0.35)
                    max_tokens = data.get("max_tokens", 2048)
                    resp_fmt = data.get("response_format")
                    if (not isinstance(temp, (int, float)) or not (0 <= float(temp) <= 1.5)
                            or not isinstance(max_tokens, int) or not (16 <= max_tokens <= 4096)
                            or (resp_fmt is not None and resp_fmt != {"type": "json_object"})):
                        raise ValueError
                elif "messages" in data:
                    # 复用已放行的 /nb/v2/flash 路由支持选区/全文改写与 AI 对话（DeepSeek V4 Flash），保持严格受控校验。
                    is_ai_req = True
                    allowed = {"messages", "temperature", "max_tokens", "response_format"}
                    msgs = data.get("messages")
                    if (data.keys() - allowed or not isinstance(msgs, list) or len(msgs) != 2):
                        raise ValueError
                    for msg, role in zip(msgs, ("system", "user")):
                        if (not isinstance(msg, dict) or set(msg) != {"role", "content"}
                                or msg["role"] != role or not isinstance(msg["content"], str)):
                            raise ValueError
                    temp = data.get("temperature", 0)
                    max_tokens = data.get("max_tokens", 2048)
                    resp_fmt = data.get("response_format")
                    if (not isinstance(temp, (int, float)) or not (0 <= float(temp) <= 1.0)
                            or not isinstance(max_tokens, int) or not (16 <= max_tokens <= 4096)
                            or (resp_fmt is not None and resp_fmt != {"type": "json_object"})):
                        raise ValueError
                elif data.keys() - {"text", "clean", "format", "hotwords", "memory"}:
                    raise ValueError
                body = json.dumps(data, allow_nan=False).encode()
            except (ValueError, RecursionError):
                raise web.HTTPBadRequest() from None
        self.busy.add((device, target))
        try:
            req_timeout = aiohttp.ClientTimeout(total=38, connect=4) if is_ai_req else None
            async with self.client.request(req.method, target, data=body or None, allow_redirects=False,
                    timeout=req_timeout, headers={"Content-Type": "application/json"}) as response:
                if response.status != 200:
                    raise web.HTTPBadGateway()
                if req.method == "GET":
                    payload = await response.json(content_type=None)
                    if not isinstance(payload, dict) or payload.get("status") != "ok":
                        raise web.HTTPBadGateway()
                    out = {"status": "ok"}
                    if isinstance(payload.get("model"), str):
                        out["model"] = payload["model"]
                    return web.json_response(out, headers={"Cache-Control": "no-store"})
                return web.Response(body=await response.read(), content_type="application/json",
                                    headers={"Cache-Control": "no-store"})
        except (TimeoutError, ValueError, aiohttp.ClientError):
            raise web.HTTPBadGateway() from None
        finally:
            self.busy.discard((device, target))

    async def deliver(self, ws, key, turn):
        # Keep the receive loop available for cancel, ping and newer utterances.
        try:
            result = await asyncio.shield(turn.job)
            if turn.owner is not ws or key[0] not in self.keys or self.sessions.get(key) is not turn:
                return
            if result is None:
                self.forget(key)
                await ws.close(code=1011)
                return
            turn.updated = time.monotonic()
            await ws.send_json(dict(type="result", task_id=key[1], is_final=True, text=result))
        except (ConnectionError, TimeoutError):
            pass

    async def stream(self, req):
        device = await self.authenticate(req)
        if len(self.sockets) >= 32 or list(self.sockets.values()).count(device) >= 4:
            raise web.HTTPTooManyRequests()
        ws = web.WebSocketResponse(heartbeat=35, compress=False, max_msg_size=65536)
        await ws.prepare(req)
        self.sockets[ws] = device
        try:
            async for msg in ws:
                if device not in self.keys:
                    break
                if msg.type == WSMsgType.BINARY:
                    if len(msg.data) < 23:
                        raise ValueError
                    sid = str(uuid.UUID(bytes=msg.data[:16])).upper()
                    seq = int.from_bytes(msg.data[16:20], "big")
                    command = "audio"
                elif msg.type == WSMsgType.TEXT:
                    data = json.loads(msg.data)
                    sid = str(uuid.UUID(data["task_id"])).upper()
                    command = data["type"]
                    if command not in ("begin", "commit", "cancel"):
                        raise ValueError
                else:
                    break
                key = (device, sid)
                turn = self.sessions.get(key)
                if command == "begin":
                    context, language = data["context"], data["language"]
                    if (not isinstance(context, str) or len(context.encode()) > 32768
                            or not isinstance(language, str) or not re.fullmatch(r"[a-zA-Z-]{1,16}", language)):
                        raise ValueError
                    if turn is None:
                        if len(self.sessions) >= 96 or sum(k[0] == device for k in self.sessions) >= 24:
                            await ws.close(code=1013)
                            break
                        turn = self.sessions[key] = Utterance(context, language)
                    elif (context, language) != (turn.context, turn.language):
                        raise ValueError
                    turn.owner = ws
                elif not turn or turn.owner is not ws:
                    raise ValueError
                elif command == "cancel":
                    self.forget(key)
                    continue
                elif command == "audio":
                    turn.append(seq, msg.data[20:])
                    if not turn.job:
                        turn.job = asyncio.create_task(turn.recognize(self.client, self.lib))
                elif command == "commit":
                    if not turn.blocks or data["count"] != len(turn.blocks):
                        raise ValueError
                    turn.committed = True
                    turn.changed.set()
                turn.updated = time.monotonic()
                if turn.committed:
                    if turn.delivery:
                        turn.delivery.cancel()
                    turn.delivery = asyncio.create_task(self.deliver(ws, key, turn))
                else:
                    await ws.send_json(dict(type="ready" if command == "begin" else "ack",
                                            task_id=sid, next=len(turn.blocks)))
        except (ValueError, KeyError, TypeError, AttributeError, RecursionError):
            await ws.close(code=1008)
        except (ConnectionError, TimeoutError):
            pass
        finally:
            self.sockets.pop(ws, None)
            for pending in self.sessions.values():
                if pending.owner is ws:
                    pending.owner = None
                    if pending.delivery:
                        pending.delivery.cancel()
                        pending.delivery = None
        return ws

    async def shutdown(self, app):
        await asyncio.gather(*(ws.close(code=1001) for ws in list(self.sockets)), return_exceptions=True)

    def app(self):
        app = web.Application(client_max_size=256 * 1024)
        app.cleanup_ctx.append(self.lifecycle)
        app.on_shutdown.append(self.shutdown)
        app.router.add_get(ROOT + "health", health, allow_head=False)
        app.router.add_get(ROOT + "stream", self.stream, allow_head=False)
        for method, path in ROUTES:
            app.router.add_route(method, ROOT + path, self.proxy)
        return app


async def health(req):
    return web.json_response({"ok": True})


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--devices", type=Path, required=True)
    parser.add_argument("--opus", required=True)
    parser.add_argument("--port", type=int, default=7616)
    args = parser.parse_args()
    gateway = Gateway(args.devices, load_opus(args.opus))
    web.run_app(gateway.app(), host="127.0.0.1", port=args.port, access_log=None)
