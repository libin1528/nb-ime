"""Local protocol smoke check. Only silent Opus packets and a loopback ASR stub."""
import asyncio
import base64
import hashlib
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import time
import uuid

from aiohttp import web, ClientSession
from aiohttp.test_utils import TestServer
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
import gateway as g


def auth(key, path, method="GET", body=b""):
    device = hashlib.sha256(key.public_key().public_bytes_raw()).hexdigest()
    stamp, nonce = str(int(time.time())), uuid.uuid4().hex
    signed = "\n".join(["NB2", device, stamp, nonce, method, path, hashlib.sha256(body).hexdigest()])
    sig = base64.b64encode(key.sign(signed.encode())).decode()
    return {"Authorization": f"NB2 {device}.{stamp}.{nonce}.{sig}"}


async def main(folder, opus, blocks):
    received = []
    commits = []
    allow_result = asyncio.Event()
    allow_result.set()
    submitted = asyncio.Event()

    async def recognize(req):
        ws = web.WebSocketResponse(protocols=["binary"])
        await ws.prepare(req)
        async for msg in ws:
            obj = json.loads(msg.data)
            if not obj["is_final"]:
                received.append(len(base64.b64decode(obj["data"])))
            else:
                commits.append(obj["task_id"])
                submitted.set()
                await allow_result.wait()
                await ws.send_json(dict(task_id=obj["task_id"], is_final=True, text="stub"))
        return ws

    async def status(req):
        return web.json_response({"status": "ok"})

    backend = web.Application()
    backend.router.add_get("/", recognize)
    backend.router.add_get("/health", status)
    keys = [Ed25519PrivateKey.generate() for _ in range(2)]
    allow = Path(folder) / "devices.txt"
    allow.write_text("\n".join(base64.b64encode(k.public_key().public_bytes_raw()).decode() for k in keys))
    gateway = g.Gateway(allow, g.load_opus(opus))
    async with TestServer(backend) as stub, TestServer(gateway.app()) as server, ClientSession() as client:
        g.ASR = str(stub.make_url("/").with_scheme("ws"))
        g.ROUTES["GET", "local/status"] = str(stub.make_url("/health"))
        path = g.ROOT + "stream"
        url = server.make_url(path)
        assert (await client.get(server.make_url(g.ROOT + "health"))).status == 200
        assert (await client.get(url)).status == 401
        headers = auth(keys[0], g.ROOT + "local/status")
        check = server.make_url(g.ROOT + "local/status")
        assert (await client.get(check, headers=headers)).status == 200
        assert (await client.get(check, headers=headers)).status == 401
        print("PASS health, missing authorization, signed status, nonce replay")
        uid = uuid.uuid4()
        start = dict(type="begin", task_id=str(uid), language="auto", context="")
        async def connect(key):
            ws = await client.ws_connect(url, headers=auth(key, path))
            await ws.send_json(start)
            return ws
        async def send(ws, seq):
            await ws.send_bytes(uid.bytes + seq.to_bytes(4, "big") + blocks[seq])
            assert (await ws.receive_json())["next"] == seq + 1

        ws = await connect(keys[0])
        assert (await ws.receive_json())["next"] == 0
        await send(ws, 0)
        await send(ws, 0)
        await ws.close()
        peer = await connect(keys[1])
        assert (await peer.receive_json())["next"] == 0
        await peer.send_json(dict(type="cancel", task_id=str(uid)))
        await peer.close()
        ws = await connect(keys[0])
        assert (await ws.receive_json())["next"] == 1
        for n in range(1, len(blocks)):
            await send(ws, n)
        await ws.send_json(dict(type="commit", task_id=str(uid), count=len(blocks)))
        result = await ws.receive_json()
        assert result["text"] == "stub" and len(received) == len(blocks) and all(received)
        await ws.close()
        print("PASS duplicate block, device isolation, reconnect resume, decoded PCM delivery", len(blocks), sum(received))
        ws = await connect(keys[0])
        assert await ws.receive_json() == result and len(commits) == 1
        await ws.send_json(dict(type="cancel", task_id=str(uid)))
        await ws.close()
        ws = await connect(keys[0])
        assert (await ws.receive_json())["next"] == 0
        print("PASS cached result, no duplicate recognition, explicit deletion")
        submitted.clear()
        allow_result.clear()
        await send(ws, 0)
        await ws.send_json(dict(type="commit", task_id=str(uid), count=1))
        await submitted.wait()
        await ws.close()
        ws = await connect(keys[0])
        allow_result.set()
        assert await ws.receive_json() == result and len(commits) == 2
        await ws.send_json(dict(type="cancel", task_id=str(uid)))
        await ws.close()
        print("PASS disconnect during recognition")
        ws = await connect(keys[0])
        assert (await ws.receive_json())["next"] == 0
        await ws.send_bytes(uid.bytes + (1).to_bytes(4, "big") + blocks[0])
        assert (await ws.receive()).data == 1008
        await ws.close()
        print("PASS sequence gap rejection")


if __name__ == "__main__":
    # Three-byte Opus silence packets. Optional file has a summary line, then one Base64 block per line.
    samples = [b"\x00\x03\xf8\xff\xfe"] * 3
    if len(sys.argv) == 3:
        samples = [base64.b64decode(s) for s in Path(sys.argv[2]).read_text().splitlines()[1:]]
    with TemporaryDirectory() as folder:
        asyncio.run(asyncio.wait_for(main(folder, sys.argv[1], samples), 20))
