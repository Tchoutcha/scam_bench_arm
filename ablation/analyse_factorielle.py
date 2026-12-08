#!/usr/bin/env python3
"""analyse_factorielle.py - Ablation factorielle du modèle de coût de SCAM (GAPBS BFS). Usage : python3 analyse_factorielle.py <dossier>
Facteurs : A = coût froid, B = overhead de migration, C = pénalité de partage ; E0..E7 = toutes les combinaisons,
avec le même mécanisme de décision SCAM. Effets exprimés en % du temps de E0 (modèle sans coût), IC 95 % par bootstrap
(rééchantillonnage des runs à l'intérieur de chaque variante). Effet négatif = bfs plus rapide."""
import csv, sys, statistics as st, random
from collections import defaultdict
OUT = sys.argv[1]
T = defaultdict(list); C = defaultdict(list)
ecartes = 0
for r in csv.DictReader(open(f"{OUT}/temps.csv")):
    if r.get("stress_ok") == "0": ecartes += 1; continue      # stresseurs morts pendant le run
    k = (r["kron"], r["fils"], r["stresseurs"])
    if r["temps_moyen_s"]: T[(k, r["variante"])].append(float(r["temps_moyen_s"]))
    if r["cpu_stresseurs_pct"] not in ("NA", ""): C[(k, r["variante"])].append(float(r["cpu_stresseurs_pct"]))
D = {((r["kron"], r["fils"], r["stresseurs"]), r["variante"]): r for r in csv.DictReader(open(f"{OUT}/decisions.csv"))}
P = {}
for l in open(f"{OUT}/parametres.txt"):
    if " : mig_latency_ns=" in l:
        v, reste = l.split(" : "); a, b = reste.split(); P[v] = (int(a.split("=")[1]), int(b.split("=")[1]))
print(f"Runs écartés (stresseurs morts pendant le run) : {ecartes}")
cfgs = sorted({k for k, _ in T}, key=lambda k: (int(k[0]), -int(k[1])))
HITM = "WORKLOAD=hitm" in open(f"{OUT}/parametres.txt").read()
def titre(k): return (f"hitm : travail {k[0]}, {k[1]} threads, {k[2]} stresseur(s)" if HITM else f"kron{k[0]}, {k[1]} fils, {k[2]} stresseur(s)")
NOMS = {"E0": "E0 aucun coût", "E1": "E1 froid", "E2": "E2 overhead", "E3": "E3 partage", "E4": "E4 froid+overhead",
        "E5": "E5 froid+partage", "E6": "E6 overhead+partage", "E7": "E7 SCAM complet"}
def nom(v):
    if v == "linux": return "Linux"
    if v in NOMS: return NOMS[v]
    m, c = P.get(v, (0, 0)); return f"C_mig {m / 1000:.0f} µs, partage {'ON' if c else 'OFF'}"
rnd = random.Random(1)
def boot(k, vars_, f, n=2000):
    """IC 95 % d'une fonction f des médianes par variante (rééchantillonnage des runs dans chaque variante)."""
    if any(len(T.get((k, v), [])) < 2 for v in vars_): return None, None, None
    m0 = {v: st.median(T[(k, v)]) for v in vars_}; x0 = f(m0); vals = []
    for _ in range(n):
        m = {v: st.median([rnd.choice(T[(k, v)]) for _ in T[(k, v)]]) for v in vars_}; vals.append(f(m))
    vals.sort(); return x0, vals[int(.025 * n)], vals[int(.975 * n) - 1]
E = [f"E{i}" for i in range(8)]
pct = lambda d, m: 100 * d / m["E0"]
CONTRASTES = [
    ("Q1 froid seul (E1 - E0)", lambda m: pct(m["E1"] - m["E0"], m)),
    ("Q2 overhead seul (E2 - E0)", lambda m: pct(m["E2"] - m["E0"], m)),
    ("Q3 partage seul (E3 - E0)", lambda m: pct(m["E3"] - m["E0"], m)),
    ("Q4 partage en plus du coût de migration (E7 - E4)", lambda m: pct(m["E7"] - m["E4"], m)),
    ("Q5 interaction froid x partage ((E5-E1) - (E3-E0))", lambda m: pct((m["E5"] - m["E1"]) - (m["E3"] - m["E0"]), m)),
    ("Effet principal A (froid)", lambda m: pct(st.mean([m[e] for e in ("E1", "E4", "E5", "E7")]) - st.mean([m[e] for e in ("E0", "E2", "E3", "E6")]), m)),
    ("Effet principal B (overhead)", lambda m: pct(st.mean([m[e] for e in ("E2", "E4", "E6", "E7")]) - st.mean([m[e] for e in ("E0", "E1", "E3", "E5")]), m)),
    ("Effet principal C (partage)", lambda m: pct(st.mean([m[e] for e in ("E3", "E5", "E6", "E7")]) - st.mean([m[e] for e in ("E0", "E1", "E2", "E4")]), m)),
]
for k in cfgs:
    print(f"\n==================== {titre(k)} ====================")
    lin = st.median(T[(k, "linux")]) if T.get((k, "linux")) else None
    print(f"{'variante':34s} | {('ns par opér.' if HITM else 'temps bfs (s)'):>13} | {'vs Linux':>8} | {'CPU stress.':>11} | refus | autor. | migr. bfs | cache_cost moy. (non nul) | mig_lat_load")
    ordre = ["linux"] + E + sorted([v for (kk, v) in T if kk == k and v.startswith("S")], key=lambda v: (P.get(v, (0, 0))[1], P.get(v, (0, 0))[0]))
    for v in ordre:
        x = T.get((k, v))
        if not x: continue
        m = st.median(x); d = D.get((k, v), {})
        cs = f"{st.median(C[(k, v)]):.0f} %" if C.get((k, v)) else "-"
        vl = f"{100 * (m / lin - 1):+7.1f} %" if lin else "-"
        cc = f"{d.get('cache_cost_moyen', '-')} ({d.get('part_cache_cost_non_nul', '-')})" if d else "-"
        print(f"{nom(v):34s} | {(m * 1e9 if HITM else m):13.5f} | {vl:>8} | {cs:>11} | {d.get('decisions_refus', '-'):>5} | {d.get('decisions_autorisees', '-'):>6} | "
              f"{d.get('migrations_bfs', '-'):>9} | {cc:>25} | {d.get('mig_lat_load_moyen', '-')}")
    if all(T.get((k, e)) for e in E):
        print(f"\n  Effets du modèle de coût (en % du temps de E0 ; négatif = plus rapide ; IC 95 % par bootstrap) :")
        for lab, fn in CONTRASTES:
            x, lo, hi = boot(k, E, fn)
            if x is None: continue
            sig = "significatif" if lo > 0 or hi < 0 else "non significatif (IC contient 0)"
            print(f"    {lab:52s} : {x:+6.2f} %  [{lo:+6.2f} ; {hi:+6.2f}]  {sig}")

