#!/usr/bin/env python3
"""Run Tsuzuri's self-comparison hard benchmark suite locally.

Usage:
  python3 benchmarks/run.py target/release/tsuzuri models/tsuzuri-v1.tsz
  python3 benchmarks/run.py target/release/tsuzuri models/tsuzuri-v1.tsz --json out_v1.json
  python3 benchmarks/run.py --compare out_v1.json out_v2.json
"""

import argparse
import collections
import json
import pathlib
import statistics
import subprocess
import sys
import time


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


def char_match_rate(expected: str, actual: str) -> float:
    if not expected:
        return 1.0 if not actual else 0.0
    dist = edit_distance(expected, actual)
    return max(0.0, 1.0 - dist / len(expected))


def load_suite(path: pathlib.Path):
    rows = []
    with path.open(encoding="utf-8") as f:
        header = f.readline().rstrip("\n").split("\t")
        assert header == ["id", "category", "mode", "context", "keys", "expected", "note"], f"unexpected header: {header}"
        for line in f:
            line = line.rstrip("\n")
            if not line or line.startswith("#"):
                continue
            parts = line.split("\t")
            assert len(parts) == 7, f"bad row ({len(parts)} cols): {line}"
            rows.append(dict(zip(header, parts)))
    return rows


def run_mode(binary: pathlib.Path, model: pathlib.Path, mode: str, items: list[dict]) -> list[tuple[str, float]]:
    if not items:
        return []
    stdin_lines = []
    for it in items:
        ctx = it["context"]
        keys = it["keys"]
        stdin_lines.append(f"{ctx}\t{keys}" if ctx else keys)
    p = subprocess.run(
        [str(binary), mode, str(model)],
        input="\n".join(stdin_lines) + "\n",
        capture_output=True,
        text=True,
        check=True,
    )
    out_lines = p.stdout.splitlines()
    assert len(out_lines) == len(items), f"line count mismatch: {len(out_lines)} != {len(items)}"
    results = []
    for line in out_lines:
        text, meta = line.rsplit("\t", 1)
        ms = 0.0
        if " ms)" in meta:
            try:
                ms = float(meta.rsplit(",", 1)[-1].replace("ms)", "").strip())
            except ValueError:
                ms = 0.0
        results.append((text, ms))
    return results


def evaluate(binary: pathlib.Path, model: pathlib.Path, suite_path: pathlib.Path) -> dict:
    rows = load_suite(suite_path)
    by_mode = collections.defaultdict(list)
    for idx, r in enumerate(rows):
        by_mode[r["mode"]].append((idx, r))

    outputs: dict[int, tuple[str, float]] = {}
    t0 = time.monotonic()
    for mode, indexed in by_mode.items():
        res = run_mode(binary, model, mode, [r for _, r in indexed])
        for (idx, _), val in zip(indexed, res):
            outputs[idx] = val
    elapsed = time.monotonic() - t0

    info_proc = subprocess.run([str(binary), "info", str(model)], capture_output=True, text=True, check=True)
    model_info = json.loads(info_proc.stdout)

    cat_stats = collections.OrderedDict()
    details = []
    all_ms = []
    total_exact = 0
    total_chars = 0
    total_dist = 0

    for idx, r in enumerate(rows):
        actual, ms = outputs[idx]
        expected = r["expected"]
        exact = actual == expected
        dist = edit_distance(expected, actual)
        cmr = char_match_rate(expected, actual)
        all_ms.append(ms)
        total_exact += int(exact)
        total_chars += len(expected)
        total_dist += dist

        cat = r["category"]
        if cat not in cat_stats:
            cat_stats[cat] = {"count": 0, "exact": 0, "chars": 0, "dist": 0, "ms": []}
        cs = cat_stats[cat]
        cs["count"] += 1
        cs["exact"] += int(exact)
        cs["chars"] += len(expected)
        cs["dist"] += dist
        cs["ms"].append(ms)

        details.append({
            "id": r["id"],
            "category": cat,
            "mode": r["mode"],
            "context": r["context"],
            "keys": r["keys"],
            "expected": expected,
            "actual": actual,
            "exact": exact,
            "char_match": round(cmr * 100, 1),
            "ms": ms,
            "note": r["note"],
        })

    summary_cats = []
    for cat, cs in cat_stats.items():
        exact_pct = 100.0 * cs["exact"] / cs["count"]
        char_pct = 100.0 * max(0.0, 1.0 - cs["dist"] / cs["chars"]) if cs["chars"] else 100.0
        summary_cats.append({
            "category": cat,
            "count": cs["count"],
            "exact": cs["exact"],
            "exact_pct": round(exact_pct, 1),
            "char_pct": round(char_pct, 1),
            "median_ms": round(statistics.median(cs["ms"]), 1),
        })

    overall = {
        "total": len(rows),
        "exact": total_exact,
        "exact_pct": round(100.0 * total_exact / len(rows), 1),
        "char_pct": round(100.0 * max(0.0, 1.0 - total_dist / total_chars), 1),
        "median_ms": round(statistics.median(all_ms), 1),
        "elapsed_s": round(elapsed, 2),
    }

    return {
        "suite": suite_path.name,
        "model": model.name,
        "model_info": {
            "file_bytes": model_info.get("file_bytes"),
            "layers": model_info.get("layers"),
            "d_model": model_info.get("d_model"),
            "vocab": model_info.get("vocab"),
            "engram_rows": model_info.get("engram_rows"),
        },
        "overall": overall,
        "categories": summary_cats,
        "details": details,
    }


def print_report(data: dict) -> None:
    ov = data["overall"]
    print(f"Model: {data['model']} | Suite: {data['suite']} ({ov['total']} cases, {ov['elapsed_s']} s)")
    print(f"Overall: exact {ov['exact']}/{ov['total']} ({ov['exact_pct']:.1f}%) | char match {ov['char_pct']:.1f}% | median {ov['median_ms']:.1f} ms")
    print()
    print(f"{'Category':<18} {'Exact':>10} {'Exact %':>8} {'Char %':>8} {'Median ms':>10}")
    print("-" * 58)
    for c in data["categories"]:
        ex = f"{c['exact']}/{c['count']}"
        print(f"{c['category']:<18} {ex:>10} {c['exact_pct']:7.1f}% {c['char_pct']:7.1f}% {c['median_ms']:9.1f}")


def compare_reports(base_path: pathlib.Path, cand_path: pathlib.Path) -> None:
    base = json.loads(base_path.read_text(encoding="utf-8"))
    cand = json.loads(cand_path.read_text(encoding="utf-8"))
    bo, co = base["overall"], cand["overall"]
    print(f"Self-comparison: {base['model']} -> {cand['model']}")
    print(f"Overall exact: {bo['exact_pct']:.1f}% -> {co['exact_pct']:.1f}% ({co['exact_pct'] - bo['exact_pct']:+.1f} pp)")
    print(f"Overall char : {bo['char_pct']:.1f}% -> {co['char_pct']:.1f}% ({co['char_pct'] - bo['char_pct']:+.1f} pp)")
    print()
    bmap = {c["category"]: c for c in base["categories"]}
    print(f"{'Category':<18} {'Base Exact':>11} {'New Exact':>11} {'Delta':>8} {'Base Char':>10} {'New Char':>10} {'Delta':>8}")
    print("-" * 82)
    for c in cand["categories"]:
        b = bmap.get(c["category"], {"exact_pct": 0.0, "char_pct": 0.0})
        de = c["exact_pct"] - b["exact_pct"]
        dc = c["char_pct"] - b["char_pct"]
        print(f"{c['category']:<18} {b['exact_pct']:10.1f}% {c['exact_pct']:10.1f}% {de:+7.1f} {b['char_pct']:9.1f}% {c['char_pct']:9.1f}% {dc:+7.1f}")


def main() -> int:
    ap = argparse.ArgumentParser(description="Tsuzuri self-comparison hard benchmark runner")
    ap.add_argument("binary", nargs="?", help="Path to tsuzuri CLI binary")
    ap.add_argument("model", nargs="?", help="Path to .tsz model file")
    ap.add_argument("--suite", default=str(pathlib.Path(__file__).with_name("hard-suite.tsv")), help="Path to TSV suite")
    ap.add_argument("--json", dest="json_out", help="Write full JSON snapshot to path")
    ap.add_argument("--compare", nargs=2, metavar=("BASE_JSON", "NEW_JSON"), help="Compare two saved JSON snapshots")
    args = ap.parse_args()

    if args.compare:
        compare_reports(pathlib.Path(args.compare[0]), pathlib.Path(args.compare[1]))
        return 0

    if not args.binary or not args.model:
        ap.error("provide <binary> <model>, or use --compare <base.json> <new.json>")

    data = evaluate(pathlib.Path(args.binary), pathlib.Path(args.model), pathlib.Path(args.suite))
    print_report(data)
    if args.json_out:
        pathlib.Path(args.json_out).write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
