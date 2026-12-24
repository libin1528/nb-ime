"""Exercise both real backends on isolated ephemeral ports, without disconnecting any users."""
import asyncio
from unittest.mock import patch

import relay
import verify


async def check(local=6016):
    audio = verify.sample()
    speech = relay.Pool(local, 6036)
    polish = relay.Pool(local + 1, 6037)
    for pool in (speech, polish):
        pool.local.ready = pool.peer.ready = True
    async with relay.serve(lambda ws: relay.speech_client(ws, speech), relay.HOST, 0,
                           subprotocols=['binary']) as server, \
               await asyncio.start_server(lambda r,w: relay.polish_client(r,w,polish), relay.HOST, 0) as http:
        port = server.sockets[0].getsockname()[1]
        hp = http.sockets[0].getsockname()[1]
        ws = await asyncio.to_thread(verify.WS, f'ws://127.0.0.1:{port}', 25)
        try:
            with patch.object(relay, 'available_mb', return_value=512):
                text = await asyncio.to_thread(verify.recognize, ws, audio)
                await asyncio.to_thread(verify.polish, hp)
                for pool in (speech, polish):
                    assert pool.peer.last > 0 and not pool.local.last, 'peer was not used'
                    pool.peer.ready = False
                print('pressure -> ROG OK')
                other = await asyncio.to_thread(verify.recognize, ws, audio)
                await asyncio.to_thread(verify.polish, hp)
                assert other == text, 'different result'
                for pool in (speech, polish):
                    assert pool.local.last > pool.peer.last, 'fallback did not run'
                print('peer unavailable -> ITX OK')
        finally:
            ws.close()


if __name__ == '__main__':
    import sys
    asyncio.run(check(int(sys.argv[1]) if len(sys.argv) == 2 else 6016))
