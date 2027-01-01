#!/usr/bin/env python3
"""Run Tsuzuri's self-comparison hard benchmark suite locally.

Usage:
  python3 benchmarks/run.py target/release/tsuzuri models/tsuzuri-v1.tsz
  python3 benchmarks/run.py target/release/tsuzuri models/tsuzuri-v1.tsz --json out_v1.json
  python3 benchmarks/run.py --compare benchmarks/v1.json out_v2.json
"""

import argparse
import collections
import json
import pathlib
import re
import statistics
import subprocess
import sys
import time
import unicodedata

LFS_PREFIX = b"version https://git-lfs.github.com/spec/v1"
MS_RE = re.compile(r",\s*([0-9]+(?:\.[0-9]+)?)\s*ms\)\s*$")


def display_width(s: str) -> int:
    return sum(2 if unicodedata.east_asian_width(c) in ("W", "F") else 1 for c in s)


def pad_left(s: str, width: int) -> str:
    return s + " " * max(0, width - display_width(s))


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


def score_against_expected(expected_field: str, actual: str) -> tuple[bool, int, int, float]:
    """Support '||'-separated equivalent legal answers; pick the best match."""
    variants = [v for v in expected_field.split("||") if v != ""]
    if not variants:
        variants = [""]
    best_rank = None
    best = None
    for exp in variants:
        exact = actual == exp
        if not exp:
            if not actual:
                clamped, denom, cmr = 0, 0, 1.0
            else:
                # Non-zero weight so spurious output on empty expected penalizes micro char_pct too.
                clamped = denom = max(1, len(actual))
                cmr = 0.0
        else:
            dist = edit_distance(exp, actual)
            clamped = min(dist, len(exp))
            denom = len(exp)
            cmr = max(0.0, 1.0 - clamped / denom)
        rank = (not exact, -cmr, clamped, denom)
        if best_rank is None or rank < best_rank:
            best_rank = rank
            best = (exact, clamped, denom, cmr)
    assert best is not None
    return best


def check_inputs(binary: pathlib.Path, model: pathlib.Path) -> None:
    if not binary.is_file():
        sys.exit(
            f"error: tsuzuri binary not found at {binary}\n"
            f"hint: build it first with: cargo build --release -p tsuzuri-cli"
        )
    if not model.is_file():
        sys.exit(f"error: model file not found at {model}")
    head = model.read_bytes()[:64]
    if head.startswith(LFS_PREFIX):
        sys.exit(
            f"error: {model} is a Git LFS pointer file, not the actual model weights.\n"
            f"hint: run `git lfs install && git lfs pull` to download the weights first."
        )
    if not head.startswith(b"TSZM"):
        sys.exit(f"error: {model} is not a valid Tsuzuri model file (missing TSZM header).")


def load_suite(path: pathlib.Path) -> list[dict]:
    expected_hdr = ["id", "category", "mode", "context", "keys", "expected", "note"]
    rows = []
    try:
        with path.open(encoding="utf-8") as f:
            raw_hdr = f.readline()
            if not raw_hdr:
                sys.exit(f"error: benchmark suite is empty: {path}")
            header = raw_hdr.rstrip("\r\n").split("\t")
            if header != expected_hdr:
                sys.exit(f"error: unexpected TSV header in {path}: {header!r}")
            for lineno, line in enumerate(f, 2):
                line = line.rstrip("\r\n")
                if not line or line.startswith("#"):
                    continue
                parts = line.split("\t")
                if len(parts) != 7:
                    sys.exit(f"error: {path}:{lineno}: expected 7 tab-separated columns, got {len(parts)}")
                rows.append(dict(zip(header, parts)))
    except (OSError, UnicodeDecodeError) as e:
        sys.exit(f"error: failed to read suite {path}: {e}")
    return rows


def _cold_separator(ctx: str) -> str:
    """Pick a 1-char separator context guaranteed not to match any trimmed tail character of `ctx`."""
    tail = ctx.rstrip()[-32:]
    if not tail:
        return "Z\t-"
    used = set(tail)
    for ch in ("-", "=", "Z", "Q", "X", "J", "V", "K", "0", "9", "~", "!"):
        if ch not in used:
            return f"{ch}\t-"
    return "-\t-"


def run_mode(binary: pathlib.Path, model: pathlib.Path, mode: str, items: list[dict], timeout: int = 300) -> list[tuple[str, float]]:
    if not items:
        return []
    stdin_lines: list[str] = []
    keep_mask: list[bool] = []
    for i, it in enumerate(items):
        # Flush KV-cache prefix between every two cases so timing is strictly cold-start
        # regardless of key rewrites, leaked() fallbacks, or truncated >32-char contexts.
        if i > 0:
            stdin_lines.append(_cold_separator(it["context"]))
            keep_mask.append(False)
        ctx, keys = it["context"], it["keys"]
        stdin_lines.append(f"{ctx}\t{keys}" if ctx else keys)
        keep_mask.append(True)

    try:
        p = subprocess.run(
            [str(binary), mode, str(model)],
            input="\n".join(stdin_lines) + "\n",
            capture_output=True,
            text=True,
            encoding="utf-8",
            timeout=timeout,
            check=True,
        )
    except subprocess.TimeoutExpired:
        sys.exit(f"error: `{binary} {mode} {model}` timed out after {timeout}s")
    except subprocess.CalledProcessError as e:
        err = (e.stderr or "").strip()
        sys.exit(f"error: `{binary} {mode} {model}` failed (exit {e.returncode})" + (f":\n{err}" if err else ""))
    except OSError as e:
        sys.exit(f"error: could not execute `{binary}`: {e}")

    out_lines = p.stdout.splitlines()
    if len(out_lines) != len(stdin_lines):
        sys.exit(f"error: output line count mismatch ({len(out_lines)} != {len(stdin_lines)})")

    results: list[tuple[str, float]] = []
    for line, keep in zip(out_lines, keep_mask):
        if not keep:
            continue
        if "\t" not in line:
            sys.exit(f"error: unexpected CLI output line (missing tab): {line!r}")
        text, meta = line.rsplit("\t", 1)
        m = MS_RE.search(meta)
        if not m:
            sys.exit(f"error: could not parse elapsed ms from CLI metadata: {meta!r}")
        results.append((text, float(m.group(1))))
    return results


def evaluate(binary: pathlib.Path, model: pathlib.Path, suite_path: pathlib.Path, timeout: int = 300) -> dict:
    check_inputs(binary, model)
    rows = load_suite(suite_path)
    if not rows:
        sys.exit(f"error: benchmark suite is empty: {suite_path}")
    by_mode: dict[str, list[tuple[int, dict]]] = collections.defaultdict(list)
    for idx, r in enumerate(rows):
        by_mode[r["mode"]].append((idx, r))

    outputs: dict[int, tuple[str, float]] = {}
    t0 = time.monotonic()
    for mode, indexed in by_mode.items():
        res = run_mode(binary, model, mode, [r for _, r in indexed], timeout=timeout)
        for (idx, _), val in zip(indexed, res):
            outputs[idx] = val
    elapsed = time.monotonic() - t0

    try:
        info_proc = subprocess.run(
            [str(binary), "info", str(model)],
            capture_output=True,
            text=True,
            encoding="utf-8",
            timeout=30,
            check=True,
        )
    except subprocess.CalledProcessError as e:
        err = (e.stderr or "").strip()
        sys.exit(f"error: `{binary} info {model}` failed (exit {e.returncode})" + (f":\n{err}" if err else ""))
    except OSError as e:
        sys.exit(f"error: could not execute `{binary}`: {e}")
    model_info = json.loads(info_proc.stdout)

    cat_stats: collections.OrderedDict[str, dict] = collections.OrderedDict()
    details = []
    conv_ms: list[float] = []
    type_ms: list[float] = []
    cmr_list: list[float] = []
    total_exact = 0
    total_chars = 0
    total_dist = 0

    for idx, r in enumerate(rows):
        actual, ms = outputs[idx]
        expected_field = r["expected"]
        exact, clamped_dist, exp_len, cmr = score_against_expected(expected_field, actual)
        if r["mode"] == "convert":
            conv_ms.append(ms)
        else:
            type_ms.append(ms)
        cmr_list.append(cmr)
        total_exact += int(exact)
        total_chars += exp_len
        total_dist += clamped_dist

        cat = r["category"]
        if cat not in cat_stats:
            cat_stats[cat] = {
                "count": 0,
                "exact": 0,
                "chars": 0,
                "dist": 0,
                "cmr": [],
                "conv_ms": [],
                "type_ms": [],
            }
        cs = cat_stats[cat]
        cs["count"] += 1
        cs["exact"] += int(exact)
        cs["chars"] += exp_len
        cs["dist"] += clamped_dist
        cs["cmr"].append(cmr)
        if r["mode"] == "convert":
            cs["conv_ms"].append(ms)
        else:
            cs["type_ms"].append(ms)

        details.append({
            "id": r["id"],
            "category": cat,
            "mode": r["mode"],
            "context": r["context"],
            "keys": r["keys"],
            "expected": expected_field,
            "actual": actual,
            "exact": exact,
            "char_match": round(cmr * 100, 1),
            "ms": ms,
            "note": r["note"],
        })

    summary_cats = []
    for cat, cs in cat_stats.items():
        exact_pct = 100.0 * cs["exact"] / cs["count"]
        macro_char_pct = 100.0 * sum(cs["cmr"]) / len(cs["cmr"]) if cs["cmr"] else 100.0
        char_pct = 100.0 * max(0.0, 1.0 - cs["dist"] / cs["chars"]) if cs["chars"] else macro_char_pct
        summary_cats.append({
            "category": cat,
            "count": cs["count"],
            "exact": cs["exact"],
            "exact_pct": round(exact_pct, 1),
            "char_pct": round(char_pct, 1),
            "macro_char_pct": round(macro_char_pct, 1),
            "convert_count": len(cs["conv_ms"]),
            "convert_median_ms": round(statistics.median(cs["conv_ms"]), 1) if cs["conv_ms"] else None,
            "type_count": len(cs["type_ms"]),
            "type_median_ms": round(statistics.median(cs["type_ms"]), 1) if cs["type_ms"] else None,
        })

    macro_all = 100.0 * sum(cmr_list) / len(cmr_list) if cmr_list else 100.0
    overall = {
        "total": len(rows),
        "exact": total_exact,
        "exact_pct": round(100.0 * total_exact / len(rows), 1) if rows else 0.0,
        "char_pct": round(100.0 * max(0.0, 1.0 - total_dist / total_chars), 1) if total_chars else round(macro_all, 1),
        "macro_char_pct": round(macro_all, 1),
        "convert_count": len(conv_ms),
        "convert_median_ms": round(statistics.median(conv_ms), 1) if conv_ms else None,
        "convert_min_ms": round(min(conv_ms), 1) if conv_ms else None,
        "convert_max_ms": round(max(conv_ms), 1) if conv_ms else None,
        "type_count": len(type_ms),
        "type_median_ms": round(statistics.median(type_ms), 1) if type_ms else None,
        "type_min_ms": round(min(type_ms), 1) if type_ms else None,
        "type_max_ms": round(max(type_ms), 1) if type_ms else None,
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
    print(
        f"Overall: exact {ov['exact']}/{ov['total']} ({ov['exact_pct']:.1f}%) | "
        f"char micro {ov['char_pct']:.1f}% (macro {ov['macro_char_pct']:.1f}%)"
    )
    lat_parts = []
    if ov.get("convert_count"):
        lat_parts.append(
            f"convert ({ov['convert_count']}): median {ov['convert_median_ms']:.1f} ms "
            f"[{ov['convert_min_ms']:.1f}-{ov['convert_max_ms']:.1f}]"
        )
    if ov.get("type_count"):
        lat_parts.append(
            f"type ({ov['type_count']}, cumulative): median {ov['type_median_ms']:.1f} ms "
            f"[{ov['type_min_ms']:.1f}-{ov['type_max_ms']:.1f}]"
        )
    if lat_parts:
        print("Latency: " + " | ".join(lat_parts))
    print()
    col_w = max(24, max(display_width(c["category"]) for c in data["categories"]) + 2)
    hdr = f"{pad_left('Category', col_w)} {'Exact':>7} {'Exact %':>8} {'Char %':>8} {'Conv ms':>9} {'Type ms':>9}"
    print(hdr)
    print("-" * len(hdr))
    for c in data["categories"]:
        ex = f"{c['exact']}/{c['count']}"
        cm = f"{c['convert_median_ms']:.1f}" if c.get("convert_median_ms") is not None else "-"
        tm = f"{c['type_median_ms']:.1f}" if c.get("type_median_ms") is not None else "-"
        print(f"{pad_left(c['category'], col_w)} {ex:>7} {c['exact_pct']:7.1f}% {c['char_pct']:7.1f}% {cm:>9} {tm:>9}")


def compare_reports(base_path: pathlib.Path, cand_path: pathlib.Path) -> None:
    try:
        base = json.loads(base_path.read_text(encoding="utf-8"))
        cand = json.loads(cand_path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as e:
        sys.exit(f"error: failed to load comparison JSON: {e}")
    if "overall" not in base or "overall" not in cand or "categories" not in base or "categories" not in cand:
        sys.exit("error: comparison JSON is missing required 'overall' or 'categories' fields")
    if base.get("suite") != cand.get("suite"):
        print(f"warning: suite names differ ({base.get('suite')} vs {cand.get('suite')})", file=sys.stderr)
    b_ids = [r["id"] for r in base.get("details", [])]
    c_ids = [r["id"] for r in cand.get("details", [])]
    if b_ids != c_ids:
        print(f"warning: case ID sets differ ({len(b_ids)} vs {len(c_ids)})", file=sys.stderr)

    bo, co = base["overall"], cand["overall"]
    b_ex_pct = (100.0 * bo["exact"] / bo["total"]) if bo.get("total") else 0.0
    c_ex_pct = (100.0 * co["exact"] / co["total"]) if co.get("total") else 0.0
    print(f"Self-comparison: {base['model']} -> {cand['model']}")
    print(f"Overall exact: {bo['exact']}/{bo['total']} ({b_ex_pct:.1f}%) -> {co['exact']}/{co['total']} ({c_ex_pct:.1f}%) ({c_ex_pct - b_ex_pct:+.1f} pp)")
    print(f"Overall char : {bo['char_pct']:.1f}% -> {co['char_pct']:.1f}% ({co['char_pct'] - bo['char_pct']:+.1f} pp)")
    if bo.get("convert_median_ms") is not None and co.get("convert_median_ms") is not None:
        print(f"Convert med  : {bo['convert_median_ms']:.1f} ms -> {co['convert_median_ms']:.1f} ms ({co['convert_median_ms'] - bo['convert_median_ms']:+.1f} ms)")
    if bo.get("type_median_ms") is not None and co.get("type_median_ms") is not None:
        print(f"Type med     : {bo['type_median_ms']:.1f} ms -> {co['type_median_ms']:.1f} ms ({co['type_median_ms'] - bo['type_median_ms']:+.1f} ms)")
    print()

    bmap = {c["category"]: c for c in base["categories"]}
    cmap = {c["category"]: c for c in cand["categories"]}
    all_cats = list(dict.fromkeys([c["category"] for c in cand["categories"]] + [c["category"] for c in base["categories"]]))
    col_w = max(24, max((display_width(cat) for cat in all_cats), default=0) + 2)
    hdr = f"{pad_left('Category', col_w)} {'Base Ex':>8} {'New Ex':>8} {'Delta':>7} {'Base Ch':>8} {'New Ch':>8} {'Delta':>7}"
    print(hdr)
    print("-" * len(hdr))
    for cat in all_cats:
        b = bmap.get(cat)
        c = cmap.get(cat)
        be = (100.0 * b["exact"] / b["count"]) if b else 0.0
        ce = (100.0 * c["exact"] / c["count"]) if c else 0.0
        bc = b["char_pct"] if b else 0.0
        cc = c["char_pct"] if c else 0.0
        print(f"{pad_left(cat, col_w)} {be:7.1f}% {ce:7.1f}% {ce - be:+6.1f} {bc:7.1f}% {cc:7.1f}% {cc - bc:+6.1f}")

    # Per-case flips
    bdet = {r["id"]: r for r in base.get("details", [])}
    cdet = {r["id"]: r for r in cand.get("details", [])}
    gained = [cid for cid in cdet if cid in bdet and not bdet[cid]["exact"] and cdet[cid]["exact"]]
    regressed = [cid for cid in cdet if cid in bdet and bdet[cid]["exact"] and not cdet[cid]["exact"]]
    print()
    print(f"Case flips: +{len(gained)} gained, -{len(regressed)} regressed")
    if gained:
        print("  FAIL -> PASS:", ", ".join(gained))
    if regressed:
        print("  PASS -> FAIL:", ", ".join(regressed))


def main() -> int:
    ap = argparse.ArgumentParser(description="Tsuzuri self-comparison hard benchmark runner")
    ap.add_argument("binary", nargs="?", help="Path to tsuzuri CLI binary")
    ap.add_argument("model", nargs="?", help="Path to .tsz model file")
    ap.add_argument("--suite", default=str(pathlib.Path(__file__).with_name("hard-suite.tsv")), help="Path to TSV suite")
    ap.add_argument("--timeout", type=int, default=300, help="Per-mode CLI timeout in seconds (default: 300)")
    ap.add_argument("--json", dest="json_out", help="Write full JSON snapshot to path")
    ap.add_argument("--compare", nargs=2, metavar=("BASE_JSON", "NEW_JSON"), help="Compare two saved JSON snapshots")
    args = ap.parse_args()

    if args.compare:
        if args.binary or args.model or args.json_out:
            ap.error("--compare cannot be combined with <binary>, <model>, or --json; run evaluation first, then compare two JSON files")
        compare_reports(pathlib.Path(args.compare[0]), pathlib.Path(args.compare[1]))
        return 0

    if not args.binary or not args.model:
        ap.error("provide <binary> <model>, or use --compare <base.json> <new.json>")

    data = evaluate(pathlib.Path(args.binary), pathlib.Path(args.model), pathlib.Path(args.suite), timeout=args.timeout)
    print_report(data)
    if args.json_out:
        pathlib.Path(args.json_out).write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
