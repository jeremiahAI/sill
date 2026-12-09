#!/usr/bin/env python3
"""Evaluate ltr.sh's fake-token pacing runs. No network or encoder calls here."""
import os
import re
from pathlib import Path

runs = Path(os.environ.get("PACING_RUNS", ".build/pacing/runs"))
failed = False

def totals(mode):
    log = (runs / f"ltr-{mode}.host.out").read_text()
    seconds = []
    for line in log.splitlines():
        if "[1s]" in line:
            seconds.append({key: int(value) for key, value in re.findall(r"([a-zA-Z]+\.[a-zA-Z]+) (\d+)", line)})
    return {key: sum(row.get(key, 0) for row in seconds) for key in {k for row in seconds for k in row}}, log

normal, _ = totals("normal")
low, _ = totals("low-latency")
for ok, name in [
    (normal.get("net.dropped", 0) > 0 and low.get("net.dropped", 0) > 0, "both cases exercise pacing drops"),
    (normal.get("hx.ask", 0) > 0 and normal.get("hx.key", 0) > 1, "normal still recovers by keyframe"),
    (normal.get("net.refresh", 0) == 0, "normal sends no recovery frame"),
    (low.get("net.refresh", 0) > 0 and low.get("hx.refresh", 0) > 0, "low-latency sends delta recovery frames"),
    (low.get("hx.ask", 0) == 0 and 1 <= low.get("hx.key", 0) <= 2, "low-latency needs only startup/joining keyframes"),
    (low.get("hx.ack", 0) > 0, "delivered fake tokens are acknowledged"),
    (low.get("net.waitKey", 0) < normal.get("net.waitKey", 0), "fewer withheld frames after drops"),
]:
    print(f"{'ok' if ok else 'FAIL'} {name}")
    failed |= not ok
print("normal:", normal)
print("low-latency:", low)
raise SystemExit(1 if failed else 0)
