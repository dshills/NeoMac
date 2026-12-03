#!/usr/bin/env python3
"""Judges a measurement run against the PERF requirements of specs/SPEC.md.

Reads samples.csv and info.txt from the directory a run wrote (scripts/perf/collect.sh),
prints one row per requirement with the figure, the limit and whether it is met, and
exits 0 only if the run is valid and every requirement it measures is met.

Times in samples.csv are in nanoseconds. Percentiles are by nearest rank: the smallest
sample that at least that share of the samples do not exceed.

Usage: scripts/perf/percentiles.py <directory>
       scripts/perf/percentiles.py --self-test
"""
import collections
import math
import pathlib
import sys


def percentile(fraction, samples):
    if not samples:
        return None
    ordered = sorted(samples)
    rank = min(max(math.ceil(fraction * len(ordered)), 1), len(ordered))
    return ordered[rank - 1]


def ms(nanoseconds):
    return "none" if nanoseconds is None else f"{nanoseconds / 1e6:.2f} ms"


def load(directory):
    samples = collections.defaultdict(list)
    lines = (directory / "samples.csv").read_text().splitlines()
    for line in lines[1:]:
        phase, name, value = line.split(",")
        samples[(phase, name)].append(int(value))
    info = {}
    for line in (directory / "info.txt").read_text().splitlines():
        key, _, value = line.partition(": ")
        info[key] = value
    return samples, info


def judge(samples, info):
    """Returns (rows, problems): a row per requirement, and what makes the run unusable."""
    def named(name, phases=None):
        return [value for (phase, sample), values in samples.items()
                if sample == name and (phases is None or phase in phases) for value in values]

    def one(name, default=None):
        values = named(name)
        return values[-1] if values else default

    problems = []
    refresh = float(info.get("refresh_hz", "0") or 0)
    if refresh <= 0:
        problems.append("the display's refresh rate is not known")
        refresh = 60.0
    frame = 1e9 / refresh
    if info.get("build") != "release":
        problems.append(f"this is a {info.get('build', 'unknown')} build; the limits are for release")
    if "partial" in info:
        problems.append(f"only some scenarios were run ({info['partial']})")
    if "error" in info:
        problems.append(info["error"])
    if info.get("valid") != "true":
        problems.append("the run reports itself invalid (its clock check failed)")
    if one("FlushTimesDropped", 0):
        problems.append(f"{one('FlushTimesDropped')} flush timings were dropped")
    # A frame the system never showed is not timed; what it held is timed to the next
    # frame. A few are normal. Many mean the window was not really on the screen.
    unshown = len(named("FrameNotShown"))
    shown = len(named("DrawToPresent"))
    if unshown > max(5, shown // 50):
        problems.append(f"{unshown} of {unshown + shown} frames were never shown by the system")

    # A frame that could not be drawn, or that the system reports it did not carry out
    # (REND-17), is drawn again at a later refresh. What it would have shown is late by
    # that much, and an idle window presents frames it otherwise would not. Such a run
    # measures the failure and not NeoMac (SPEC.md section 17).
    failed = len(named("FrameFailed"))
    if failed:
        problems.append(
            f"{failed} frames could not be drawn (REND-17); this run is not a measurement")

    rows = []

    def row(requirement, what, figure, limit, met, count=None):
        rows.append((requirement, what, figure, limit, met, count))

    frames = one("IdleFrames")
    cpu = one("IdleCPUMicroseconds")
    row("PERF-1", "frames presented in 10 s idle", "none" if frames is None else str(frames),
        "0", frames == 0)
    row("PERF-1", "CPU time in 10 s idle", "none" if cpu is None else f"{cpu / 1000:.1f} ms",
        "< 50 ms", cpu is not None and cpu < 50_000)

    sends = named("KeySend")
    p95 = percentile(0.95, sends)
    row("PERF-2", "key send, p95", ms(p95), "1.00 ms",
        p95 is not None and p95 <= 1_000_000 and len(sends) >= 1000, len(sends))

    flushes = named("FlushToPresent", {"keys"})
    p99 = percentile(0.99, flushes)
    row("PERF-3", "flush to present while typing, p99", ms(p99), ms(2 * frame),
        p99 is not None and p99 <= 2 * frame and len(flushes) >= 1000, len(flushes))

    echoes = named("KeyToPresent", {"keys"})
    p95 = percentile(0.95, echoes)
    never = one("KeysNeverEchoed", 0)
    row("PERF-4", "key to the frame showing it, p95", ms(p95), ms(2 * frame + 2e6),
        p95 is not None and p95 <= 2 * frame + 2e6 and len(echoes) >= 1000 and never == 0,
        len(echoes))
    if never:
        problems.append(f"{never} typed character(s) never appeared where expected")

    scrolls = named("FlushToPresent", {"scroll"})
    p99 = percentile(0.99, scrolls)
    row("PERF-6", "flush to present while scrolling, p99", ms(p99), ms(2 * frame),
        p99 is not None and p99 <= 2 * frame and len(scrolls) >= 100, len(scrolls))
    posted, sent, scrolled = (one("ScrollKeysPosted"), one("ScrollKeysSent"),
                              one("ScrollLinesScrolled"))
    row("PERF-6", "keys held / inputs sent / lines Neovim scrolled",
        f"{posted} / {sent} / {scrolled}", "all equal",
        posted is not None and posted == sent == scrolled)

    opens = named("FirstFileFrame")
    p95 = percentile(0.95, opens)
    row("PERF-7", "neomac to the file's first frame, p95", ms(p95), "400.00 ms",
        p95 is not None and p95 <= 400_000_000 and len(opens) >= 20, len(opens))

    footprint = one("FootprintBytes")
    row("PERF-8", "footprint after scrolling the reference file",
        "none" if footprint is None else f"{footprint / 1048576:.1f} MB", "200 MB",
        footprint is not None and 0 < footprint <= 200 * 1048576)
    return rows, problems


def report(rows, problems, info):
    lines = [
        f"Measured on {info.get('model', '?')} ({info.get('cpu', '?')}), "
        f"{info.get('macos', '?')}, display at {info.get('refresh_hz', '?')} Hz, "
        f"{info.get('build', '?')} build, grid {info.get('grid', '?')}, "
        f"{info.get('font', '?')}, multigrid {info.get('multigrid', '?')}, "
        f"frames drawn {info.get('drawing', 'at once')}.",
        "",
        "| Requirement | What | Result | Limit | Samples | Met |",
        "|---|---|---|---|---|---|",
    ]
    for requirement, what, figure, limit, met, count in rows:
        lines.append(f"| {requirement} | {what} | {figure} | {limit} | "
                     f"{'' if count is None else count} | {'yes' if met else '**no**'} |")
    if problems:
        lines += ["", "This run cannot be used as it stands:"]
        lines += [f"- {problem}" for problem in problems]
    return "\n".join(lines)


def self_test():
    assert percentile(0.95, list(range(1, 101))) == 95
    assert percentile(0.99, list(range(1, 101))) == 99
    assert percentile(0.95, [10 * n for n in range(1, 21)]) == 190
    assert percentile(0.95, [7]) == 7
    assert percentile(0.95, []) is None
    samples = collections.defaultdict(list)
    samples[("idle", "IdleFrames")] = [0]
    samples[("idle", "IdleCPUMicroseconds")] = [12_000]
    samples[("keys", "KeySend")] = [200_000] * 1100
    samples[("keys", "FlushToPresent")] = [9_000_000] * 1000
    samples[("keys", "KeyToPresent")] = [20_000_000] * 1000
    samples[("scroll", "FlushToPresent")] = [15_000_000] * 500
    for name, value in (("ScrollKeysPosted", 1333), ("ScrollKeysSent", 1333),
                        ("ScrollLinesScrolled", 1333)):
        samples[("scroll-check", name)] = [value]
    samples[("open", "FirstFileFrame")] = [150_000_000] * 20
    samples[("memory", "FootprintBytes")] = [90 * 1048576]
    info = {"refresh_hz": "60", "build": "release", "valid": "true"}
    rows, problems = judge(samples, info)
    assert not problems, problems
    assert all(row[4] for row in rows), rows
    # One requirement over its limit, and one thing that spoils the run.
    samples[("keys", "KeySend")] = [200_000] * 1000 + [5_000_000] * 100
    samples[("end", "FlushTimesDropped")] = [3]
    rows, problems = judge(samples, info)
    assert [row[0] for row in rows if not row[4]] == ["PERF-2"], rows
    assert any("dropped" in problem for problem in problems), problems
    # A frame that could not be drawn spoils the run too.
    failed = dict(samples)
    failed[("scroll", "FrameFailed")] = [1, 1]
    _, problems = judge(failed, info)
    assert any("2 frames could not be drawn" in problem for problem in problems), problems
    # At 120 Hz the limits are half as long: 20 ms from key to frame is now too slow.
    rows, _ = judge(samples, dict(info, refresh_hz="120"))
    assert "PERF-4" in [row[0] for row in rows if not row[4]]
    print("percentiles.py: self-test passed")


def main():
    if sys.argv[1:] == ["--self-test"]:
        self_test()
        return 0
    if len(sys.argv) != 2:
        print(__doc__, file=sys.stderr)
        return 64
    samples, info = load(pathlib.Path(sys.argv[1]))
    rows, problems = judge(samples, info)
    print(report(rows, problems, info))
    return 0 if not problems and all(row[4] for row in rows) else 1


if __name__ == "__main__":
    sys.exit(main())
