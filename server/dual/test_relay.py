import asyncio
import json
import unittest
from unittest.mock import patch

import relay


class TestPolicy(unittest.TestCase):
    def setUp(self):
        self.pool = relay.Pool(6026, 6036)
        self.pool.local.ready = True
        self.pool.peer.ready = True
        self.memory = patch.object(relay, 'available_mb', return_value=7000)
        self.memory.start()
        self.addCleanup(self.memory.stop)

    def test_missing_peer(self):
        self.pool.peer.ready = False
        with patch.object(relay, 'available_mb', return_value=30):
            self.assertEqual(self.pool.order(), [self.pool.local])

    def test_pressure_and_hysteresis(self):
        self.assertIs(self.pool.order()[0], self.pool.local)
        with patch.object(relay, 'available_mb', return_value=800):
            self.assertIs(self.pool.order()[0], self.pool.peer)
        self.assertIs(self.pool.order()[0], self.pool.peer)
        self.pool.peer.fail()
        self.assertEqual(self.pool.order(), [self.pool.local])

    def test_slow_primary(self):
        self.pool.local.complete(3.5)
        self.assertIs(self.pool.order()[0], self.pool.peer)

    def test_offline_primary(self):
        self.pool.local.fail()
        self.assertIs(self.pool.order()[0], self.pool.peer)

    def test_slow_peer(self):
        self.pool.peer.complete(4)
        self.assertIs(self.pool.order()[0], self.pool.local)

    def test_pressure_does_not_promote_stale_slow_peer(self):
        self.pool.peer.latency = 3.2
        self.pool.peer.last = relay.clock() - 600
        with patch.object(relay, 'available_mb', return_value=350):
            self.assertIs(self.pool.order()[0], self.pool.local)
        self.pool.local.fail()
        self.assertIs(self.pool.order()[0], self.pool.peer)

    def test_concurrent(self):
        self.pool.local.inflight += 1
        self.assertIs(self.pool.order()[0], self.pool.peer)


class TestStream(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.received = []
        self.servers = []
        self.pool = relay.Pool(0, 0)
        for node in (self.pool.local, self.pool.peer):
            async def stub(ws, name=node.name):
                async for raw in ws:
                    m = json.loads(raw)
                    self.received.append((name, m['task_id']))
                    if m.get('nb_preview'):
                        m.update(task_id=m['nb_preview']['id'], is_final=True)
                    if m.get('delay'):
                        await asyncio.sleep(.3)
                    m['text'] = name
                    await ws.send(json.dumps(m))
            server = await relay.serve(stub, relay.HOST, 0, subprotocols=['binary'])
            self.servers.append(server)
            node.port = server.sockets[0].getsockname()[1]
            node.ready = True
        server = await relay.serve(lambda ws: relay.speech_client(ws, self.pool),
                                   relay.HOST, 0, subprotocols=['binary'])
        self.servers.append(server)
        self.ws = await relay.open_asr(server.sockets[0].getsockname()[1])
        self.memory = patch.object(relay, 'available_mb', return_value=7000)
        self.memory.start()

    async def asyncTearDown(self):
        await self.ws.close()
        for server in reversed(self.servers):
            server.close()
            await server.wait_closed()
        self.memory.stop()
        self.assertEqual(self.pool.local.inflight + self.pool.peer.inflight, 0)

    async def frame(self, tid, final):
        await self.ws.send(json.dumps(dict(task_id=tid, is_final=final)))
        reply = json.loads(await asyncio.wait_for(self.ws.recv(), 2))
        self.assertEqual((reply['task_id'], reply['is_final']), (tid, final))
        return reply['text']

    async def test_preview_is_not_final(self):
        await self.ws.send(json.dumps(dict(task_id='a', is_final=False,
                                           nb_preview=dict(id='a/preview/48000'))))
        draft = json.loads(await asyncio.wait_for(self.ws.recv(), 2))
        self.assertEqual(draft['task_id'], 'a/preview/48000')
        self.assertTrue(draft['is_final'])
        self.assertEqual(self.pool.local.inflight, 1)
        self.assertEqual(await self.frame('a', True), 'ITX')

    async def test_overlapping_finals(self):
        await self.ws.send(json.dumps(dict(task_id='a', is_final=True, delay=True)))
        await self.ws.send(json.dumps(dict(task_id='b', is_final=True)))
        ids = [json.loads(await asyncio.wait_for(self.ws.recv(), 2))['task_id'] for _ in range(2)]
        self.assertCountEqual(ids, ['a','b'])

    async def test_sticky_then_switch(self):
        self.assertEqual(await self.frame('a', False), 'ITX')
        self.pool.local.ready = False
        self.assertEqual(await self.frame('a', True), 'ITX')
        self.assertEqual(await self.frame('b', True), 'ROG')
        self.assertEqual(self.received, [('ITX','a'),('ITX','a'),('ROG','b')])

    async def test_cold_failure_before_first_byte(self):
        self.servers[0].close()
        await self.servers[0].wait_closed()
        self.assertEqual(await self.frame('a', True), 'ROG')
        self.assertEqual(self.received, [('ROG','a')])

    async def test_cancel(self):
        self.assertEqual(await self.frame('a', False), 'ITX')
        self.assertEqual(await self.frame('b', True), 'ITX')

    async def test_midstream_no_splice(self):
        await self.frame('a', False)
        self.servers[0].close()
        await self.servers[0].wait_closed()
        await asyncio.wait_for(self.ws.wait_closed(), 3)
        self.assertEqual(self.received, [('ITX','a')])


if __name__ == '__main__':
    unittest.main()
