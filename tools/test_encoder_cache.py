"""Unit tests for Qwen3-ASR frontend window cache and idempotent installer."""
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "server"))
import encoder_cache as ec
import importlib.util


class FakeArray:
    def __init__(self, data, shape=(1, 128, 100), dtype_str="<f4"):
        self._data = data
        self.shape = shape
        self.dtype = type("DType", (), {"str": dtype_str})()

    def tobytes(self):
        return self._data


class FakeSession:
    def __init__(self):
        self.calls = 0

    def run(self, names, feed, opts=None):
        self.calls += 1
        return [feed["chunk_mel"].tobytes() + b":out"]

    def get_inputs(self):
        return ["input0"]


class EncoderCacheTests(unittest.TestCase):
    def test_cache_hits_and_lru_eviction(self):
        raw = FakeSession()
        sess = ec.CachedFrontendSession(raw, max_entries=2)
        a = FakeArray(b"chunk-a")
        b = FakeArray(b"chunk-b")
        c = FakeArray(b"chunk-c")

        self.assertEqual(sess.run(None, {"chunk_mel": a}), [b"chunk-a:out"])
        self.assertEqual(sess.run(None, {"chunk_mel": a}), [b"chunk-a:out"])
        self.assertEqual(raw.calls, 1)
        self.assertEqual((sess.hits, sess.misses), (1, 1))

        # Touch b, then refresh a so b is evicted when c arrives.
        sess.run(None, {"chunk_mel": b})
        sess.run(None, {"chunk_mel": a})
        sess.run(None, {"chunk_mel": c})
        self.assertEqual(raw.calls, 3)

        # a still cached, b was evicted
        sess.run(None, {"chunk_mel": a})
        self.assertEqual(raw.calls, 3)
        sess.run(None, {"chunk_mel": b})
        self.assertEqual(raw.calls, 4)
        self.assertEqual(sess.get_inputs(), ["input0"])

    def test_installer_is_idempotent_and_backs_up(self):
        spec = importlib.util.spec_from_file_location(
            "install_encoder_cache",
            Path(__file__).resolve().parents[1] / "server/install-encoder-cache.py",
        )
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            inf = root / "core/server/engines/qwen_asr_gguf/inference"
            inf.mkdir(parents=True)
            enc = inf / "encoder.py"
            orig = (
                "import onnxruntime as ort\r\n"
                "class QwenAudioEncoder:\r\n"
                "    def __init__(self, frontend_path, sess_opts, providers):\r\n"
                "        self.sess_fe = ort.InferenceSession(frontend_path, sess_options=sess_opts, providers=providers)\r\n"
            )
            enc.write_bytes(orig.encode("utf-8"))

            mod.install(root)
            patched = enc.read_text(encoding="utf-8")
            self.assertIn("from .encoder_cache import CachedFrontendSession", patched)
            self.assertIn("CachedFrontendSession(ort.InferenceSession(", patched)
            self.assertTrue((inf / "encoder_cache.py").exists())
            self.assertEqual((inf / "encoder.py.before-nb-encoder-cache").read_bytes(), orig.encode("utf-8"))

            # Second run should be a clean no-op
            mod.install(root)
            self.assertEqual(enc.read_text(encoding="utf-8"), patched)


if __name__ == "__main__":
    unittest.main()
