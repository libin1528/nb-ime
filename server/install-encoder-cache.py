"""Install the Qwen3-ASR frontend window cache into CapsWriter v2.6 while stopped."""
import argparse
from pathlib import Path
import shutil


def install(root):
    folder = root / "core/server/engines/qwen_asr_gguf/inference"
    path = folder / "encoder.py"
    old = path.read_bytes()
    src = old.decode("utf-8")
    if "from .encoder_cache import CachedFrontendSession" not in src:
        edits = [
            (
                "import onnxruntime as ort",
                "import onnxruntime as ort\nfrom .encoder_cache import CachedFrontendSession",
            ),
            (
                "self.sess_fe = ort.InferenceSession(frontend_path, sess_options=sess_opts, providers=providers)",
                "self.sess_fe = CachedFrontendSession(ort.InferenceSession(frontend_path, sess_options=sess_opts, providers=providers))",
            ),
        ]
        for before, after in edits:
            if src.count(before) != 1:
                raise ValueError(f"Unrecognized CapsWriter encoder.py snippet: {before}")
            src = src.replace(before, after.replace("\n", "\r\n" if "\r\n" in src else "\n"))
        backup = path.with_suffix(".py.before-nb-encoder-cache")
        if not backup.exists():
            backup.write_bytes(old)
    compile(src, str(path), "exec")
    module = folder / "encoder_cache.py"
    shutil.copyfile(Path(__file__).with_name(module.name), module.with_suffix(".pending"))
    module.with_suffix(".pending").replace(module)
    if src.encode("utf-8") != old:
        temp = path.with_suffix(".pending")
        temp.write_bytes(src.encode("utf-8"))
        temp.replace(path)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("capswriter", type=Path)
    install(parser.parse_args().capswriter)
