"""Unit tests for DeepSeek Flash prompt construction and HTTPS keep-alive pooling."""
import http.client
import json
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "server"))
import transcribe_api as api


class FakeResponse:
    def __init__(self, status, body, will_close=False):
        self.status = status
        self._body = body
        self.will_close = will_close

    def read(self):
        return self._body


class FakeConn:
    def __init__(self, outcomes):
        self.outcomes = outcomes
        self.requests = []
        self.closed = False

    def request(self, method, path, body=None, headers=None):
        self.requests.append((method, path, body, headers))
        outcome = self.outcomes.pop(0)
        if isinstance(outcome, Exception):
            raise outcome
        self._next = outcome

    def getresponse(self):
        return self._next

    def close(self):
        self.closed = True


class TranscribeApiTests(unittest.TestCase):
    def test_flash_messages_include_hotwords_examples_and_scene(self):
        msgs = api.build_flash_messages(
            "嗯把 AppController 改一下",
            "mid",
            "mid",
            hotwords=["ClawChat", "AppController"],
            scene="当前在代码或开发工具中，保留英文技术词。",
        )
        self.assertEqual(msgs[0]["role"], "system")
        self.assertIn("ClawChat、AppController", msgs[0]["content"])
        self.assertGreaterEqual(len(msgs), 6)  # system + 2 examples (4 msgs) + user
        self.assertEqual(msgs[-1]["role"], "user")
        self.assertIn("<场景>当前在代码或开发工具中，保留英文技术词。</场景>", msgs[-1]["content"])
        self.assertIn("<原文>嗯把 AppController 改一下</原文>", msgs[-1]["content"])

    def test_flash_messages_without_optional_fields(self):
        msgs = api.build_flash_messages("测试文本", "strong", "off")
        self.assertNotIn("专有名词照原样写", msgs[0]["content"])
        self.assertEqual(msgs[-1]["content"], "<原文>测试文本</原文>")

    def test_flash_messages_puts_memory_in_system_prefix(self):
        msgs = api.build_flash_messages(
            "准备51版本预发布", "strong", "mid",
            hotwords=["Liveware"], scene="工作群", memory="近期版本 51/52/53 不加小数点",
        )
        self.assertIn("用户说话习惯与近期背景", msgs[0]["content"])
        self.assertIn("51/52/53", msgs[0]["content"])
        self.assertNotIn("51/52/53", msgs[-1]["content"])
        self.assertEqual(msgs[-1]["content"], "<场景>工作群</场景>\n<原文>准备51版本预发布</原文>")

    def test_keep_alive_reuses_connection_and_retries_stale_socket(self):
        created = []
        c1 = FakeConn([
            FakeResponse(200, json.dumps({"choices": [{"message": {"content": "ok1"}}]}).encode()),
            http.client.RemoteDisconnected("stale"),
        ])
        c2 = FakeConn([
            FakeResponse(200, json.dumps({"choices": [{"message": {"content": "ok2"}}]}).encode()),
        ])
        conns = [c1, c2]

        def factory():
            conn = conns.pop(0)
            created.append(conn)
            return conn

        pool = api.KeepAliveHTTPS("api.deepseek.com", factory=factory)
        r1 = pool.post_json("/chat/completions", {"a": 1}, {"Authorization": "Bearer k"})
        self.assertEqual(r1["choices"][0]["message"]["content"], "ok1")
        self.assertEqual(len(created), 1)
        self.assertFalse(c1.closed)

        # Second call reuses c1, hits RemoteDisconnected, transparently opens c2 and succeeds.
        r2 = pool.post_json("/chat/completions", {"a": 2}, {"Authorization": "Bearer k"})
        self.assertEqual(r2["choices"][0]["message"]["content"], "ok2")
        self.assertEqual(len(created), 2)
        self.assertTrue(c1.closed)
        self.assertFalse(c2.closed)

    def test_build_flash_payload_for_rewrite_messages(self):
        payload = api.build_flash_payload({
            "messages": [
                {"role": "system", "content": "你是智能选区编辑器"},
                {"role": "user", "content": "{\"selected\":\"原文\",\"speech\":\"更简洁\"}"},
            ],
            "temperature": 0,
            "max_tokens": 2048,
            "response_format": {"type": "json_object"},
        })
        self.assertEqual(payload["model"], "deepseek-flash")
        self.assertEqual(payload["thinking"], {"type": "disabled"})
        self.assertEqual(payload["max_tokens"], 2048)
        self.assertEqual(payload["response_format"], {"type": "json_object"})
        self.assertEqual(len(payload["messages"]), 2)

        with self.assertRaises(ValueError):
            api.build_flash_payload({"messages": [{"role": "user", "content": "only one"}]})
        with self.assertRaises(ValueError):
            api.build_flash_payload({
                "messages": [{"role": "system", "content": "s"}, {"role": "user", "content": "u"}],
                "response_format": {"type": "invalid"},
            })


if __name__ == "__main__":
    unittest.main()
