"""NBIME loopback dispatcher. Never persist audio, prompts, transcripts or task IDs."""
import argparse
import asyncio
import ctypes
import json
import logging
import logging.handlers
import os
import sys
import time
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT / 'lib'))
from websockets.asyncio.client import connect
from websockets.asyncio.server import serve

HOST = '127.0.0.1'
log = logging.getLogger('nb.voice')
clock = time.monotonic


def available_mb():
    if os.name != 'nt':
        return 8192
    buf = (ctypes.c_uint64 * 8)()
    buf[0] = ctypes.sizeof(buf)
    if ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(buf)):
        return buf[2] >> 20
    return 8192


@dataclass
class Node:
    name: str
    port: int
    ready: bool = False
    until: float = 0
    inflight: int = 0
    latency: float = 0.45
    last: float = 0
    failures: int = 0

    def fail(self):
        self.failures = min(self.failures + 1, 4)
        self.until = clock() + 2 ** self.failures
        self.ready = False
        log.warning('%s port=%s unavailable retry=%s', self.name, self.port, 2 ** self.failures)

    def complete(self, elapsed):
        self.latency = .55 * self.latency + .45 * min(6, elapsed)
        self.last = clock()
        self.failures = 0
        log.info('%s port=%s elapsed_ms=%d free_mb=%d', self.name, self.port,
                 int(elapsed * 1000), available_mb())

    def score(self, pressure):
        # Old measurements should not pin the choice after a load spike.
        # A stale, slow peer must not turn into a fast peer just by being idle.
        recent = 1 if self.name == 'ROG' else max(0, 1 - (clock() - self.last) / 90)
        return (.45 + (self.latency - .45) * recent + .55 * self.inflight
                + (pressure if self.name == 'ITX' else .06))


class Pool:
    def __init__(self, local, peer):
        self.local = Node('ITX', local)
        self.peer = Node('ROG', peer)
        self.preferred = self.local
        self.changed = 0

    def order(self):
        now = clock()
        mb = available_mb()
        pressure = 2.5 if mb < 1400 else 1.0 if mb < 3000 else 0
        # Prefer an observed slow peer only when the local service actually
        # falls behind, not purely because available RAM is low.
        if self.peer.latency > 1.5:
            pressure = 0
        candidates = [n for n in (self.local, self.peer) if n.ready and n.until <= now]
        if not candidates:
            # Never silently hand off to a peer without a successful health check.
            return [self.local]
        best = min(candidates, key=lambda n: n.score(pressure))
        prev = self.preferred
        if prev not in candidates or (prev is not best and
                (prev.inflight or now - self.changed > 8) and
                prev.score(pressure) - best.score(pressure) > .18):
            self.preferred = best
            self.changed = now
            log.info('route port=%d selected=%s free_mb=%d', self.local.port, best.name, mb)
        return [self.preferred] + [n for n in candidates if n is not self.preferred]


def open_asr(port):
    return connect(f'ws://{HOST}:{port}/', subprotocols=['binary'], proxy=None,
                   compression=None, open_timeout=.85, close_timeout=.25,
                   ping_interval=15, ping_timeout=5, max_size=32 << 20)


def warm_peer(node, speech):
    # Run only on join or recovery, using the bundled example and a fixed Q4
    # request. Never calibrate with an actual dictation. Keep traffic on ITX
    # until the peer has answered a real inference twice.
    import verify
    sample = verify.sample() if speech else None
    for _ in range(2):
        start = clock()
        if speech:
            ws = verify.WS(f'ws://{HOST}:{node.port}', 25)
            try:
                verify.recognize(ws, sample)
            finally:
                ws.close()
        else:
            verify.polish(node.port)
        elapsed = clock() - start
    return elapsed


async def health(node, speech):
    ws = None
    last_probe = 0
    while True:
        try:
            if speech:
                if ws is None:
                    ws = await open_asr(node.port)
                async with asyncio.timeout(1.2):
                    await (await ws.ping())
            else:
                async with asyncio.timeout(1.5):
                    r, w = await asyncio.open_connection(HOST, node.port)
                    try:
                        w.write(b'GET /health HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n')
                        await w.drain()
                        if not (await r.readline()).startswith((b'HTTP/1.1 200 ', b'HTTP/1.0 200 ')):
                            raise OSError('health')
                    finally:
                        w.close()
            # Recheck a stale secondary only under actual primary memory pressure.
            recheck = (node.name == 'ROG' and node.ready and not node.inflight
                       and clock() - max(node.last, last_probe) > 180 and available_mb() < 3000)
            if recheck or (not node.ready and clock() >= node.until):
                if node.name == 'ROG':
                    last_probe = clock()
                    elapsed = await asyncio.to_thread(warm_peer, node, speech)
                    node.latency = min(6, elapsed)
                    node.last = clock()
                    log.info('warm port=%d elapsed_ms=%d', node.port, elapsed * 1000)
                log.info('%s port=%d healthy', node.name, node.port)
                node.ready = True
        except Exception:
            if node.ready or (node.name == 'ROG' and clock() >= node.until):
                node.fail()
            if ws is not None:
                await ws.close()
                ws = None
        await asyncio.sleep(5 if node.ready else 2)


async def speech_client(front, pool):
    """A Mac can be waiting for several finals while recording the next utterance."""
    jobs = {}

    async def receive(tid, job):
        node, backend = job['node'], job['ws']
        try:
            while True:
                result = await asyncio.wait_for(backend.recv(), 135)
                data = json.loads(result)
                key = data.get('task_id')
                if key == tid:
                    await front.send(result)
                    if data.get('is_final'):
                        if job['sent'] is not None:
                            node.complete(clock() - job['sent'])
                        return
                elif isinstance(key, str) and key.startswith(tid + '/preview/'):
                    # Preview packets also have is_final=true, but only for their own draft.
                    await front.send(result)
        except Exception as error:
            if front.close_code is None:
                node.fail()
                log.info('upstream ended %s', type(error).__name__)
                await front.close(1011, 'voice backend disconnected')
        finally:
            if jobs.get(tid) is job:
                jobs.pop(tid)
            node.inflight -= 1
            await backend.close()

    async def cancel(job):
        job['pump'].cancel()
        await asyncio.gather(job['pump'], return_exceptions=True)
        # A task cancelled before it runs won't execute its finally clause.
        if jobs.get(job['id']) is job:
            jobs.pop(job['id'])
            job['node'].inflight -= 1
            await job['ws'].close()

    try:
        async for raw in front:
            data = json.loads(raw)
            tid = data.get('task_id')
            if not isinstance(tid, str) or not tid:
                return
            job = jobs.get(tid)
            if job is None:
                for old in list(jobs.values()):
                    if old['sent'] is None:
                        await cancel(old)
                if len(jobs) >= 8:
                    await front.close(1013, 'too many pending utterances')
                    return
                for node in pool.order():
                    try:
                        backend = await open_asr(node.port)
                    except Exception:
                        node.fail()
                        continue
                    node.inflight += 1
                    job = dict(id=tid, node=node, ws=backend, sent=None)
                    jobs[tid] = job
                    job['pump'] = asyncio.create_task(receive(tid, job))
                    break
                if job is None:
                    await front.close(1011, 'no voice backend')
                    return
            if data.get('is_final'):
                job['sent'] = clock()
            try:
                await job['ws'].send(raw)
            except Exception:
                job['node'].fail()
                return
    except Exception as error:
        log.debug('front ended %s', type(error).__name__)
    finally:
        await asyncio.gather(*(cancel(job) for job in list(jobs.values())))


async def polish_client(front, sink, pool):
    # One HTTP exchange per socket, including streamed completions. Forward the
    # response as-is, keeping chunk framing. Never retry a submitted POST.
    upstream = node = None
    try:
        head = await asyncio.wait_for(front.readuntil(b'\r\n\r\n'), 12)
        lines = head[:-4].split(b'\r\n')
        method, path, _ = lines[0].split(b' ')
        if method not in (b'POST', b'GET', b'HEAD') or not path.startswith(b'/'):
            return
        headers = [line for line in lines[1:] if not line.lower().startswith(
            (b'connection:', b'proxy-connection:', b'keep-alive:'))]
        lengths = [int(line.split(b':',1)[1]) for line in headers if line.lower().startswith(b'content-length:')]
        if len(lengths) > 1 or any(line.lower().startswith(b'transfer-encoding:') for line in headers):
            sink.write(b'HTTP/1.1 400 Bad Request\r\nConnection: close\r\nContent-Length: 0\r\n\r\n')
            return
        size = lengths[0] if lengths else 0
        if not 0 <= size <= 16 << 20:
            return
        body = await asyncio.wait_for(front.readexactly(size), 30)
        for candidate in pool.order():
            try:
                src, upstream = await asyncio.wait_for(asyncio.open_connection(HOST, candidate.port), .8)
                node = candidate
                node.inflight += 1
                break
            except Exception:
                candidate.fail()
        if not upstream:
            sink.write(b'HTTP/1.1 503 Unavailable\r\nConnection: close\r\nContent-Length: 0\r\n\r\n')
            return
        started = clock()
        upstream.write(b'\r\n'.join([lines[0], *headers, b'Connection: close', b'', b'']) + body)
        await upstream.drain()
        first = True
        while block := await asyncio.wait_for(src.read(65536), 125):
            if first:
                first = False
                if block.startswith(b'HTTP/1.1 5'):
                    node.fail()
            sink.write(block)
            await sink.drain()
        if first:
            node.fail()
        elif method == b'POST':
            node.complete(clock() - started)
    except (OSError, ValueError, EOFError, asyncio.TimeoutError) as error:
        if node and not sink.is_closing():
            node.fail()
        log.debug('HTTP closed %s', type(error).__name__)
    finally:
        if upstream:
            upstream.close()
            node.inflight -= 1
        sink.close()


async def main(args):
    speech = Pool(args.local, args.peer)
    polish = Pool(args.local + 1, args.peer + 1)
    checks = [asyncio.create_task(health(n, p is speech)) for p in (speech, polish)
              for n in (p.local, p.peer)]
    async with serve(lambda ws: speech_client(ws, speech), HOST, args.listen,
                     compression=None, max_size=32 << 20, subprotocols=['binary'],
                     select_subprotocol=lambda _, offers: 'binary' if 'binary' in offers else None), \
            await asyncio.start_server(lambda r, w: polish_client(r, w, polish), HOST, args.listen + 1):
        log.info('ready loopback=%d local=%d peer=%d', args.listen, args.local, args.peer)
        await asyncio.gather(*checks)


if __name__ == '__main__':
    ap = argparse.ArgumentParser()
    ap.add_argument('--listen', type=int, default=6016)
    ap.add_argument('--local', type=int, default=6026)
    ap.add_argument('--peer', type=int, default=6036)
    args = ap.parse_args()
    handler = logging.handlers.RotatingFileHandler(ROOT / f'route-{args.listen}.log',
                                                  maxBytes=512000, backupCount=2)
    handler.setFormatter(logging.Formatter('%(asctime)s %(message)s'))
    log.addHandler(handler)
    log.setLevel(logging.INFO)
    asyncio.run(main(args))
