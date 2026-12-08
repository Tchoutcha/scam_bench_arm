#!/usr/bin/env python3
"""table2_gapbs.py - GAPBS présenté comme la Table 2 du papier SCAM : valeurs absolues (temps moyen par essai, ms),
BFS et PR côte à côte, 6 politiques : nopin | pin | SCAM | SCAM opt. | SCAM v3 | SCAM v3 opt. (opt. = mémoire des refus).
À lancer dans le dossier qui contient les results_gapbs_* et les logs de la campagne harmonisée.
Usage : python3 table2_gapbs.py harmonisee_k14.log harmonisee_k16.log harmonisee.log
Sorties : table2_gapbs.tex (+ _standalone.tex), table2_gapbs.csv (moyennes + tests vs nopin, Welch sur log, Holm par config)"""
import sys, re, glob, os, math, statistics as st, datetime as dt
from scipy import stats
MODES = ["nopin", "pin", "scam", "scamreeval", "scamv3", "scamv3reeval"]
NOMS = ["nopin", "pin", "SCAM", "SCAM opt.", "SCAM v3", "SCAM v3 opt."]
NOYAUX = ["bfs", "pr"]
# 1. Dates des campagnes (DATE = nom des dossiers results_gapbs_<mode>_<DATE>)
dates = sorted({re.search(r"_(\d{8}_\d{6})$", d).group(1) for d in glob.glob("results_gapbs_*_*") if re.search(r"_(\d{8}_\d{6})$", d)})
quand = {d: dt.datetime.strptime(d, "%Y%m%d_%H%M%S") for d in dates}
# 2. Configurations lues dans les logs ; chacune est associée au dossier créé dans les 15 s qui suivent sa ligne « configuration : »
configs = []
for log in sys.argv[1:]:
    for l in open(log):
        m = re.search(r"=== (\d\d:\d\d:\d\d) configuration : kron(\d+)\.sg, (\d+) fils, (\d+) stresseurs", l)
        if not m: continue
        h = dt.datetime.strptime(m[1], "%H:%M:%S").time()
        cand = [d for d in dates if quand[d].time() >= h and
                (dt.datetime.combine(quand[d].date(), quand[d].time()) - dt.datetime.combine(quand[d].date(), h)).total_seconds() <= 15]
        if len(cand) != 1:
            print(f"ATTENTION : {log} {m[1]} kron{m[2]} {m[3]} fils {m[4]} stress -> dossiers {cand}", file=sys.stderr); continue
        configs.append(dict(graphe=int(m[2]), fils=int(m[3]), stress=int(m[4]), date=cand[0]))
print(f"{len(configs)} configurations associées à leurs dossiers")
# 3. Temps par run (moyenne des essais du run, ms)
def runs(mode, date, k):
    out = []
    for f in sorted(glob.glob(f"results_gapbs_{mode}_{date}/{k}_run*.log")):
        t = [float(x) * 1000 for x in re.findall(r"Trial Time:\s*([\d.]+)", open(f).read())]
        if t: out.append(st.mean(t))
    return out
def holm(p):
    o = sorted(range(len(p)), key=lambda i: p[i]); adj = [1.0] * len(p); run = 0
    for r, i in enumerate(o): run = max(run, min(1, (len(p) - r) * p[i])); adj[i] = run
    return adj
rows = []
for c in sorted(configs, key=lambda c: (c["graphe"], c["fils"], c["stress"])):
    for k in NOYAUX:
        R = {m: runs(m, c["date"], k) for m in MODES}
        ref = R["nopin"]; tests = []
        for m in MODES[1:]:
            v = R[m]
            if len(v) > 1 and len(ref) > 1 and (st.pstdev(v) > 0 or st.pstdev(ref) > 0):
                p = stats.ttest_ind([math.log(x) for x in v], [math.log(x) for x in ref], equal_var=False).pvalue
            else: p = 1.0
            tests.append(p if p == p else 1.0)
        adj = holm(tests)
        r = dict(c, noyau=k, **{f"{m}_ms": (st.mean(R[m]) if R[m] else float("nan")) for m in MODES},
                 **{f"{m}_runs": len(R[m]) for m in MODES})
        for m, p, a in zip(MODES[1:], tests, adj):
            r[f"{m}_ecart_pct"] = 100 * (r[f"{m}_ms"] / r["nopin_ms"] - 1) if r["nopin_ms"] else float("nan")
            r[f"{m}_p_holm"] = a
        rows.append(r)
import csv
with open("table2_gapbs.csv", "w", newline="") as f:
    w = csv.DictWriter(f, fieldnames=list(rows[0])); w.writeheader(); w.writerows(rows)
# 4. Table au format du papier (valeurs absolues seules)
idx = {(r["graphe"], r["fils"], r["stress"], r["noyau"]): r for r in rows}
fmt = lambda v: "--" if v != v else (f"{v:.3f}" if v < 10 else f"{v:.1f}" if v < 1000 else f"{v:.0f}")
n = len(MODES)
L = [r"\begin{table*}[t]", r"\centering", r"\footnotesize", r"\setlength{\tabcolsep}{3.5pt}",
     r"\caption{GAPBS execution time per trial (ms) on a Raspberry Pi~5 (4 Cortex-A76 cores) across graph sizes, "
     r"thread counts, and background loads (CPU stressors). For each, we report results for nopin, pin, SCAM and SCAM v3, "
     r"without and with refusal memory (opt.). Mean of 10 interleaved runs.}",
     r"\label{tab:gapbs-arm}", r"\begin{tabular}{rrr " + "r" * n + " " + "r" * n + "}", r"\toprule",
     rf" & & & \multicolumn{{{n}}}{{c}}{{BFS}} & \multicolumn{{{n}}}{{c}}{{PR}} \\",
     rf"\cmidrule(lr){{4-{3+n}}}\cmidrule(lr){{{4+n}-{3+2*n}}}",
     r"Graph & Threads & Stressors & " + " & ".join(NOMS) + " & " + " & ".join(NOMS) + r" \\", r"\midrule"]
groupes = sorted({(r["graphe"], r["fils"]) for r in rows})
for gi, (g, fi) in enumerate(groupes):
    if gi: L.append(r"\midrule")
    st_list = sorted({r["stress"] for r in rows if (r["graphe"], r["fils"]) == (g, fi)})
    for j, s in enumerate(st_list):
        lab = (rf"\multirow{{{len(st_list)}}}{{*}}{{kron{g}}} & \multirow{{{len(st_list)}}}{{*}}{{{fi}}}" if j == 0 else " & ")
        cells = [fmt(idx[(g, fi, s, k)][f"{m}_ms"]) if (g, fi, s, k) in idx else "--" for k in NOYAUX for m in MODES]
        L.append(f"{lab} & {s} & " + " & ".join(cells) + r" \\")
L += [r"\bottomrule", r"\end{tabular}", r"\end{table*}"]
open("table2_gapbs.tex", "w").write("\n".join(L) + "\n")
open("table2_gapbs_standalone.tex", "w").write(
    "\\documentclass{article}\n\\usepackage{booktabs,multirow}\n\\usepackage[margin=1cm,landscape]{geometry}\n"
    "\\pagestyle{empty}\n\\begin{document}\n" + "\n".join(L).replace("table*}[t]", "table*}[h]") + "\n\\end{document}\n")
# 5. Bilan pour le texte
print("\nVictoires / défaites significatives contre nopin (Holm < 0,05) :")
for k in NOYAUX:
    for m, nom in zip(MODES[1:], NOMS[1:]):
        x = [r for r in rows if r["noyau"] == k]
        v = sum(r[f"{m}_p_holm"] < .05 and r[f"{m}_ecart_pct"] < 0 for r in x)
        d_ = sum(r[f"{m}_p_holm"] < .05 and r[f"{m}_ecart_pct"] > 0 for r in x)
        print(f"  {k:3s} {nom:13s} victoires {v:2d}  défaites {d_:2d}  (sur {len(x)} configurations)")
print("Écrit : table2_gapbs.tex, table2_gapbs_standalone.tex, table2_gapbs.csv")
