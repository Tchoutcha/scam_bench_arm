#!/usr/bin/env python3
"""parse_trace.py - Résume les décisions SCAM d'une ou plusieurs traces.
Usage : python3 parse_trace.py diag/trace_bad.txt diag/trace_good.txt
Ne considère que les vraies propositions de migration (src_cpu != dst_cpu).
"""
import re
import sys
import statistics as st

PAT = re.compile(r"(\S+)-\d+\s+\[\d+\].*?src_cpu=(\d+) dst_cpu=(\d+) src_load=(\d+) dst_load=(\d+) "
                 r"xhitm=(\d+) imbalance=(-?\d+) cache_cost=(\d+) mig_lat_load=(\d+) "
                 r"mig_overhead=(\d+) block_migration=(\d+)")


def pct(xs, q):
    if not xs:
        return float("nan")
    xs = sorted(xs)
    return xs[min(len(xs) - 1, int(q * len(xs)))]


def summary(path):
    rows = []
    for line in open(path):
        m = PAT.search(line)
        if not m:
            continue
        task = m.group(1)
        v = list(map(int, m.groups()[1:]))
        src, dst, sl, dl, xh, imb, cc, ml, mo, blk = v
        if src == dst:
            continue
        rows.append(dict(task=task, src=src, dst=dst, sl=sl, dl=dl, xh=xh, imb=imb, cc=cc, mo=mo, blk=blk))

    mc = [r for r in rows if r["task"].startswith("mc-") or r["task"] == "memcached"]
    print(f"\n=== {path} ===")
    print(f"propositions de migration (src != dst) : {len(rows)}, dont Memcached : {len(mc)}")
    for label, sub in [("Memcached", mc), ("toutes tâches", rows)]:
        if not sub:
            continue
        allowed = [r for r in sub if r["blk"] == 0]
        blocked = [r for r in sub if r["blk"] == 1]
        print(f"\n[{label}] autorisées : {len(allowed)}  bloquées : {len(blocked)}  "
              f"(taux de blocage {100 * len(blocked) / len(sub):.1f} %)")
        for name, grp in [("autorisées", allowed), ("bloquées", blocked)]:
            if not grp:
                continue
            for key, desc in [("xh", "xhitm (évts 0x48)"), ("cc", "cache_cost"), ("mo", "mig_overhead"),
                              ("imb", "gain (imbalance)"), ("dl", "charge du cœur de destination")]:
                xs = [r[key] for r in grp]
                print(f"  {name:10s} {desc:32s} médiane {st.median(xs):8.0f}   p90 {pct(xs, .9):8.0f}")
        if allowed:
            busy = sum(1 for r in allowed if r["dl"] >= 512)
            print(f"  migrations autorisées vers un cœur déjà chargé (dst_load >= 512) : "
                  f"{busy} / {len(allowed)} ({100 * busy / len(allowed):.1f} %)")
            needed = [r["imb"] / r["cc"] * r["xh"] for r in allowed if r["cc"] > 0]
            if needed:
                print(f"  xhitm qu'il aurait fallu pour bloquer (médiane) : {st.median(needed):.0f} évts")


for p in sys.argv[1:]:
    summary(p)
