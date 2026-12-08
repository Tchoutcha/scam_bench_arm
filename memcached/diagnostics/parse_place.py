#!/usr/bin/env python3
"""parse_place.py - Résume le placement des threads Memcached pour chaque run de place_diag.sh.
Usage : python3 parse_place.py diag_place
Une ligne par run :
  p99           latence p99 (ms)
  mig_workers   migrations des 3 mc-worker pendant la mesure (somme)
  wait_ms       temps passé à attendre en file par les 3 mc-worker (somme, ms)
  coeurs_w      nombre moyen de cœurs distincts occupés par les 3 workers (3 = séparés)
  empil_%       % des secondes où au moins 2 workers sont sur le même cœur
  w+stress      nombre moyen de stress-ng sur les cœurs des workers
  places        placement le plus fréquent des workers (cœur de chacun)
"""
import collections
import glob
import json
import os
import re
import sys

d = sys.argv[1] if len(sys.argv) > 1 else "diag_place"
rows = []
for f in sorted(glob.glob(os.path.join(d, "place_*.csv")), key=lambda p: int(re.search(r"place_(\d+)_", p).group(1))):
    n, mode = re.search(r"place_(\d+)_(\w+)\.csv", f).groups()
    try:
        p99 = json.load(open(os.path.join(d, f"p99_{n}_{mode}.json")))["ALL STATS"]["Totals"]["Percentile Latencies"]["p99.00"]
    except Exception:
        p99 = float("nan")
    samples = collections.defaultdict(lambda: {"w": {}, "s": []})
    first, last = {}, {}
    for line in open(f):
        parts = line.strip().split(",")
        if len(parts) < 7 or not parts[0].isdigit():
            continue
        i, kind, comm, tid, psr = int(parts[0]), parts[1], parts[2], parts[3], parts[4]
        if not psr.isdigit():
            continue
        if kind == "mc" and "worker" in comm:
            samples[i]["w"][tid] = int(psr)
            mig, wait = int(parts[5] or 0), int(parts[6] or 0)
            first.setdefault(tid, (mig, wait))
            last[tid] = (mig, wait)
        elif kind == "stress":
            samples[i]["s"].append(int(psr))
    if not samples:
        print(f"[{n}] {mode}: pas de données")
        continue
    mig = sum(last[t][0] - first[t][0] for t in last)
    wait = sum(last[t][1] - first[t][1] for t in last) / 1e6
    ncores, stack, wstress, layouts = [], 0, [], collections.Counter()
    for i, s in samples.items():
        cores = list(s["w"].values())
        if not cores:
            continue
        ncores.append(len(set(cores)))
        stack += len(set(cores)) < len(cores)
        wstress.append(sum(s["s"].count(c) for c in set(cores)))
        layouts[tuple(sorted(cores))] += 1
    k = len(ncores)
    rows.append((int(n), mode, p99, mig, wait, sum(ncores) / k, 100 * stack / k, sum(wstress) / k,
                 layouts.most_common(1)[0][0]))

print(f"{'run':>3} {'mode':7} {'p99':>7} {'mig_workers':>11} {'wait_ms':>8} {'coeurs_w':>8} {'empil_%':>7} {'w+stress':>8}  places")
for r in sorted(rows, key=lambda r: (r[1], r[2])):
    print(f"{r[0]:>3} {r[1]:7} {r[2]:7.2f} {r[3]:11d} {r[4]:8.0f} {r[5]:8.2f} {r[6]:7.0f} {r[7]:8.2f}  {r[8]}")
