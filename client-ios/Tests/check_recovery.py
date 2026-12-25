"""macOS: run with the voice_v2 Python environment. No credentials or live services."""
import asyncio
import json
from pathlib import Path
import subprocess
import tempfile
import uuid

from aiohttp import web, WSMsgType
from aiohttp.test_utils import TestServer


async def exercise(binary, scenario):
    connections = commits = packets = 0
    turn = None
    delayed = []
    errors = []

    async def handler(request):
        nonlocal connections, commits, packets, turn
        connections += 1
        attempt = connections
        ws = web.WebSocketResponse(autoping=False)
        await ws.prepare(request)

        async def deliver():
            if scenario == "slow":
                await asyncio.sleep(5.5)
            result = dict(type="result", task_id=turn, is_final=True, text="ok")
            await ws.send_json(result)
            await ws.send_json(result)  # a duplicate must not produce a second callback

        try:
            async for msg in ws:
                if msg.type == WSMsgType.PING:
                    if not (scenario == "silent" and commits and attempt == 1):
                        await ws.pong(msg.data)
                elif msg.type == WSMsgType.BINARY:
                    assert str(uuid.UUID(bytes=msg.data[:16])).upper() == turn
                    assert int.from_bytes(msg.data[16:20], "big") == packets
                    packets += 1
                    if scenario == "resume" and attempt == 1 and packets == 3:
                        await ws.close()
                        break
                    await ws.send_json(dict(type="ack", task_id=turn, next=packets))
                elif msg.type == WSMsgType.TEXT:
                    command = json.loads(msg.data)
                    if command["type"] == "begin":
                        turn = turn or command["task_id"]
                        assert turn == command["task_id"]
                        if commits:
                            await deliver()
                        else:
                            await ws.send_json(dict(type="ready", task_id=turn, next=packets))
                    elif command["type"] == "commit":
                        assert command["task_id"] == turn and command["count"] == packets > 3
                        commits += 1
                        if scenario != "silent":
                            delayed.append(asyncio.create_task(deliver()))
                    else:
                        assert command["type"] == "cancel" and command["task_id"] == turn and commits == 1
        except Exception as exc:
            errors.append(exc)
        return ws

    app = web.Application()
    app.router.add_get("/", handler)
    async with TestServer(app, host="127.0.0.1") as server:
        proc = await asyncio.create_subprocess_exec(binary, str(server.port), scenario)
        try:
            assert await asyncio.wait_for(proc.wait(), 18) == 0
        finally:
            if proc.returncode is None:
                proc.terminate()
                await proc.wait()
        await asyncio.gather(*delayed)
    if errors:
        raise errors[0]
    assert commits == 1 and connections == (2 if scenario in ("resume", "silent") else 1)
    print("PASS", scenario, "connections", connections, "commits", commits, flush=True)


async def main():
    here = Path(__file__).resolve().parent
    modules = [here.parent / "Shared" / f"{name}.swift" for name in ("NBASRClient", "NBOpus", "NBVoiceTurn")]
    with tempfile.TemporaryDirectory() as folder:
        binary = Path(folder) / "recovery"
        subprocess.run(["swiftc", "-O", "-module-cache-path", Path(folder) / "cache", *modules,
                        here / "VoiceRecoveryCheck.swift", "-o", binary], check=True)
        for scenario in ("cancel", "resume", "silent", "slow"):
            await exercise(binary, scenario)


if __name__ == "__main__":
    asyncio.run(main())
