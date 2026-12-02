"""Bounded LRU cache for Qwen3-ASR ONNX frontend 100-frame mel chunks.

During live dictation preview, earlier 1-second mel windows are already encoded.
Reusing their bit-identical frontend outputs avoids re-running ONNX CPU conv layers
when finalizing the full utterance.
"""
from collections import OrderedDict
import threading


class CachedFrontendSession:
    """Drop-in wrapper around onnxruntime.InferenceSession for chunk_mel caching."""

    def __init__(self, session, max_entries=128):
        self._session = session
        self._max_entries = max(1, int(max_entries))
        self._cache = OrderedDict()
        self._lock = threading.Lock()
        self.hits = 0
        self.misses = 0

    def run(self, output_names, input_feed, run_options=None):
        chunk = input_feed.get("chunk_mel") if isinstance(input_feed, dict) else None
        if output_names is not None or run_options is not None or chunk is None:
            return self._session.run(output_names, input_feed, run_options)
        key = (chunk.shape, chunk.dtype.str, chunk.tobytes())
        with self._lock:
            cached = self._cache.get(key)
            if cached is not None:
                self._cache.move_to_end(key)
                self.hits += 1
                return cached
        out = self._session.run(None, input_feed)
        with self._lock:
            self._cache[key] = out
            self._cache.move_to_end(key)
            self.misses += 1
            while len(self._cache) > self._max_entries:
                self._cache.popitem(last=False)
        return out

    def __getattr__(self, name):
        return getattr(self._session, name)
