"""Evaluate ASR accuracy (CER), consistency, and latency over local NBIME edits/ recordings.

Usage:
  python3 tools/eval_edits.py --limit 25 --runs 2
  python3 tools/eval_edits.py --url ws://127.0.0.1:16016 --limit 30 --runs 2 --json /tmp/eval.json
"""
import argparse
from array import array
import json
from pathlib import Path
import re
import statistics
import sys
import time
import wave

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "server"))
import transcribe_api as api


def normalize_eval(text: str) -> str:
    return re.sub(r"[\s，,。\.！？!\?、；;：:\"'“”‘’()（）\[\]【】\-_]+", "", text).lower()


def edit_distance(a: str, b: str) -> int:
    if a == b:
        return 0
    if not a:
        return len(b)
    if not b:
        return len(a)
    prev = list(range(len(b) + 1))
    for i, ca in enumerate(a, 1):
        curr = [i] + [0] * len(b)
        for j, cb in enumerate(b, 1):
            cost = 0 if ca == cb else 1
            curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
        prev = curr
    return prev[-1]


def load_pcm_f32(wav_path: Path) -> bytes:
    with wave.open(str(wav_path), "rb") as w:
        if (w.getframerate(), w.getnchannels(), w.getsampwidth()) != (16000, 1, 2):
            raise ValueError(f"Expected 16kHz mono PCM16: {wav_path}")
        samples = array("h", w.readframes(w.getnframes()))
    return array("f", (v / 32768.0 for v in samples)).tobytes()


def load_hotwords(path: Path) -> str:
    if not path.exists():
        return ""
    words = []
    seen = set()
    for raw in path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        for sep in ("~=", "=>", "->", "→", "＝", "="):
            if sep in line:
                line = line.split(sep, 1)[1].strip()
                break
        if line and line not in seen:
            seen.add(line)
            words.append(line)
    return "，".join(words)


def load_samples(edits_dir: Path, limit: int, min_sec: float, max_sec: float):
    jsonl = edits_dir / "edits.jsonl"
    rows = []
    for raw in jsonl.read_text(encoding="utf-8").splitlines():
        if not raw.strip():
            continue
        row = json.loads(raw)
        audio = row.get("audio") or ""
        secs = float(row.get("seconds") or 0)
        final = (row.get("final") or "").strip()
        if not row.get("changed") or not audio or not final:
            continue
        if not (min_sec <= secs <= max_sec):
            continue
        wav = edits_dir / audio
        if wav.exists():
            rows.append((wav, secs, row.get("recognized", ""), final))
    return rows[-limit:] if limit > 0 else rows


def percentile(vals, p):
    if not vals:
        return 0.0
    s = sorted(vals)
    idx = min(len(s) - 1, max(0, int((len(s) - 1) * p)))
    return s[idx]


def main():
    default_dir = Path.home() / "Library/Application Support/NBIME"
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--data-dir", type=Path, default=default_dir)
    p.add_argument("--url", default="ws://127.0.0.1:16016")
    p.add_argument("--limit", type=int, default=20)
    p.add_argument("--runs", type=int, default=2)
    p.add_argument("--min-sec", type=float, default=0.8)
    p.add_argument("--max-sec", type=float, default=15.0)
    p.add_argument("--no-hotwords", action="store_true")
    p.add_argument("--json", type=Path)
    args = p.parse_args()

    api.args = argparse.Namespace(asr=args.url)
    context = "" if args.no_hotwords else load_hotwords(args.data_dir / "hotwords.txt")
    samples = load_samples(args.data_dir / "edits", args.limit, args.min_sec, args.max_sec)
    if not samples:
        print("No matching samples found.")
        return

    latencies = []
    total_dist = 0
    total_ref = 0
    consistent = 0
    slow_over_3s = 0
    details = []

    for idx, (wav, secs, _, ref) in enumerate(samples, 1):
        pcm = load_pcm_f32(wav)
        outputs = []
        run_ms = []
        for _ in range(args.runs):
            t0 = time.perf_counter()
            out = api.recognize(pcm, context, "auto")
            ms = (time.perf_counter() - t0) * 1000
            outputs.append(out)
            run_ms.append(round(ms, 1))
            latencies.append(ms)
            if ms >= 3000:
                slow_over_3s += 1
        same = len(set(outputs)) == 1
        if same:
            consistent += 1
        ref_norm = normalize_eval(ref)
        hyp_norm = normalize_eval(outputs[0])
        dist = edit_distance(ref_norm, hyp_norm)
        total_dist += dist
        total_ref += max(1, len(ref_norm))
        details.append(dict(
            audio=wav.name, secs=round(secs, 2), run_ms=run_ms,
            consistent=same, cer=round(dist / max(1, len(ref_norm)), 4),
        ))
        print(f"[{idx:02d}/{len(samples)}] {wav.name} ({secs:.1f}s) ms={run_ms} same={same} cer={dist/max(1,len(ref_norm)):.3f}", flush=True)

    summary = dict(
        samples=len(samples),
        runs_per_sample=args.runs,
        consistent_samples=consistent,
        consistency_rate=round(consistent / len(samples), 4),
        avg_cer=round(total_dist / max(1, total_ref), 4),
        p50_ms=round(statistics.median(latencies), 1),
        p95_ms=round(percentile(latencies, 0.95), 1),
        max_ms=round(max(latencies), 1),
        slow_over_3s=slow_over_3s,
    )
    print("SUMMARY:", json.dumps(summary, ensure_ascii=False))
    if args.json:
        args.json.write_text(json.dumps({"summary": summary, "details": details}, ensure_ascii=False, indent=2), encoding="utf-8")


if __name__ == "__main__":
    main()
