"""Configure Qwen3-ASR decode_stream default temperature in CapsWriter v2.6 while stopped."""
import argparse
from pathlib import Path
import re


def install(root: Path, temperature: float):
    path = root / "core/server/engines/qwen_asr_gguf/asr_engine.py"
    old = path.read_bytes()
    src = old.decode("utf-8")
    pattern = re.compile(r"(temperature:\s*float\s*=\s*)([0-9.]+)")
    matches = list(pattern.finditer(src))
    if len(matches) != 1:
        raise ValueError(f"Expected 1 temperature default in {path}, found {len(matches)}")
    updated = pattern.sub(rf"\g<1>{temperature}", src, count=1)
    compile(updated, str(path), "exec")
    backup = path.with_suffix(".py.before-nb-temp")
    if not backup.exists():
        backup.write_bytes(old)
    if updated.encode("utf-8") != old:
        tmp = path.with_suffix(".pending")
        tmp.write_bytes(updated.encode("utf-8"))
        tmp.replace(path)
    print(f"Set Qwen3-ASR temperature default -> {temperature}")


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("capswriter", type=Path)
    p.add_argument("--temperature", type=float, default=0.0)
    args = p.parse_args()
    install(args.capswriter, args.temperature)
