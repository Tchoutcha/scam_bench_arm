#!/usr/bin/env python3
"""analyse_gapbs.py - Résumé des campagnes GAPBS.
Usage : python3 analyse_gapbs.py results_gapbs_*
Pour chaque politique et chaque noyau : p50 et p99 des essais (ms), p50 par run (min–max), migrations par run (médiane)."""
import sys, re, glob, os, statistics as st

def pct(v, p):
    v = sorted(v); i = min(len(v) - 1, max(0, round(p / 100 * len(v) + 0.5) - 1))
    return v[i]

ORDRE = ["nopin", "pin", "scam", "scamv3", "scamreeval", "scamv3reeval"]
lignes = []
P50_RUNS = {}
P99_RUNS = {}
for d in sys.argv[1:]:
    m = re.search(r"results_gapbs_([a-z0-9]+)_", os.path.basename(d.rstrip("/")))
    if not m: continue
    mode = m.group(1)
    for k in ("bfs", "pr", "cc", "bc", "sssp", "tc"):
        essais, p50_runs, p99_runs, migs = [], [], [], []
        for log in sorted(glob.glob(f"{d}/{k}_run*.log")):
            t = [float(x) * 1000 for x in re.findall(r"Trial Time:\s*([\d.]+)", open(log).read())]
            if not t: continue
            essais += t; p50_runs.append(st.median(t)); p99_runs.append(pct(t, 99))
            perf = log[:-4] + ".perf"
            if os.path.exists(perf):
                for l in open(perf):
                    if "cpu-migrations" in l:
                        try: migs.append(float(l.split(",")[0]))
                        except ValueError: pass
        if essais:
            P50_RUNS[(k, mode)] = p50_runs
            P99_RUNS[(k, mode)] = p99_runs
            lignes.append((ORDRE.index(mode) if mode in ORDRE else 99, k, mode, len(p50_runs), len(essais),
                           pct(essais, 50), pct(essais, 99), st.median(p50_runs), min(p50_runs), max(p50_runs),
                           st.median(migs) if migs else float("nan")))

print(f"{'noyau':6} {'politique':11} {'runs':>4} {'essais':>6} {'p50 ms':>9} {'p99 ms':>9}   {'p50 par run (min–max)':24} {'migrations/run':>14}")
for l in sorted(lignes, key=lambda x: (x[1], x[0])):
    _, k, mode, n, ne, p50, p99, mr, mi, ma, mg = l
    print(f"{k:6} {mode:11} {n:4} {ne:6} {p50:9.2f} {p99:9.2f}   {mr:7.2f} ({mi:.2f}–{ma:.2f}){'':5} {mg:14.0f}")

# Comparaison avec nopin : Welch sur le log des valeurs par run, correction de Holm (par noyau)
try:
    from scipy import stats
    import math
    for nom, TAB in (("p50", P50_RUNS), ("p99", P99_RUNS)):
        print(f"\nÉcart avec nopin ({nom} par run, Welch sur log, correction de Holm) :")
        for k in ("bfs", "pr", "cc", "bc", "sssp", "tc"):
            ref = TAB.get((k, "nopin"))
            if not ref: continue
            res = []
            for mode in ORDRE[1:]:
                v = TAB.get((k, mode))
                if not v: continue
                t = stats.ttest_ind([math.log(x) for x in v], [math.log(x) for x in ref], equal_var=False)
                res.append([mode, 100 * (st.median(v) / st.median(ref) - 1), t.pvalue])
            res.sort(key=lambda r: r[2]); m = len(res); prev = 0
            for i, r in enumerate(res):
                prev = max(prev, min(1.0, (m - i) * r[2])); r.append(prev)
            for mode, ec, pv, ph in sorted(res, key=lambda r: ORDRE.index(r[0])):
                print(f"  {k:4} {mode:11} {ec:+6.1f} %   p={pv:.4f}   p_holm={ph:.4f}   {'significatif' if ph < 0.05 else 'non significatif'}")
    print("\n(p99 par run : avec 15 à 20 essais par run (pr), la p99 d'un run est son maximum : à lire avec prudence.)")
except ImportError:
    print("\n(scipy absent : pas de test statistique ; pip install scipy --break-system-packages)")
