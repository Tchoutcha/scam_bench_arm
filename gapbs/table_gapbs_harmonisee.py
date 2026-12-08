#!/usr/bin/env python3
"""table_gapbs_harmonisee.py - GAPBS, plan harmonisé : temps normalisé par Linux (nopin = 1,00), par graphe x fils x stresseurs.
Entrée : resume_gapbs.txt (lignes « configuration : » et tests des journaux). Sorties : .csv, .md, .tex, figure PNG/PDF.
Usage : python3 table_gapbs_harmonisee.py resume_gapbs.txt"""
import re, sys, pandas as pd, matplotlib
matplotlib.use("Agg"); import matplotlib.pyplot as plt
rows, cur = [], None
for l in open(sys.argv[1] if len(sys.argv) > 1 else "resume_gapbs.txt"):
    m = re.search(r"configuration : kron(\d+)\.sg, (\d+) fils, (\d+) stresseurs", l)
    if m: cur = tuple(map(int, m.groups())); continue
    m = re.match(r"\s+(bfs|pr)\s+(\w+)\s+([+-][\d.]+) %\s+p=(\S+)\s+p_holm=(\S+)\s+(non significatif|significatif)", l)
    if m and cur:
        rows.append(dict(graphe=cur[0], fils=cur[1], stress=cur[2], noyau=m[1], politique=m[2],
                         ecart=float(m[3]), p_holm=float(m[5]), sig=(m[6] == "significatif")))
d = pd.DataFrame(rows); d.to_csv("gapbs_harmonisee.csv", index=False)
POL = ["pin", "scam", "scamreeval", "scamv3"]; NOM = {"pin": "pin", "scam": "SCAM", "scamreeval": "SCAM+mém.", "scamv3": "SCAM v3"}
def cell(r, tex):
    v = f"{1 + r.ecart / 100:.3f}" if abs(r.ecart) < 100 else f"{1 + r.ecart / 100:.2f}"
    if r.sig: v = (r"\textbf{" + v + r"}$^{*}$") if tex else f"**{v}**\\*"
    return v
md = ["| Graphe | Fils | Stress. | " + " | ".join(f"bfs {NOM[p]}" for p in POL) + " | " + " | ".join(f"pr {NOM[p]}" for p in POL) + " |",
      "|" + "---|" * (3 + 2 * len(POL))]
tex = [r"\begin{table*}[t]", r"\centering", r"\footnotesize",
       r"\caption{GAPBS on a Raspberry Pi~5: execution time normalized to Linux (nopin~=~1.00; lower is better), "
       r"for each graph size, thread count and number of CPU stressors. Mean of 10 interleaved runs. "
       r"\textbf{Bold}$^{*}$: significant difference with Linux (Welch test on per-run times, Holm correction).}",
       r"\label{tab:gapbs}", r"\begin{tabular}{rrr rrrr rrrr}", r"\toprule",
       r" & & & \multicolumn{4}{c}{BFS} & \multicolumn{4}{c}{PR} \\", r"\cmidrule(lr){4-7}\cmidrule(lr){8-11}",
       r"Graph & Threads & Stressors & " + " & ".join(NOM[p] for p in POL) * 1 + " & " + " & ".join(NOM[p] for p in POL) + r" \\", r"\midrule"]
for (g, f), sub in d.groupby(["graphe", "fils"]):
    for s in sorted(sub.stress.unique()):
        x = sub[sub.stress == s].set_index(["noyau", "politique"])
        get = lambda n, p, t: cell(x.loc[(n, p)], t) if (n, p) in x.index else "--"
        md.append(f"| kron{g} | {f} | {s} | " + " | ".join(get("bfs", p, 0) for p in POL) + " | " + " | ".join(get("pr", p, 0) for p in POL) + " |")
        tex.append((rf"\multirow{{4}}{{*}}{{kron{g}}} & \multirow{{4}}{{*}}{{{f}}}" if s == 0 else " & ") +
                   f" & {s} & " + " & ".join(get("bfs", p, 1) for p in POL) + " & " + " & ".join(get("pr", p, 1) for p in POL) + r" \\")
    tex.append(r"\midrule")
tex[-1] = r"\bottomrule"; tex += [r"\end{tabular}", r"\end{table*}"]
open("table_gapbs_harmonisee.md", "w").write("\n".join(md) + "\n\nGras\\* : écart significatif avec Linux (Holm).\n")
open("table_gapbs_harmonisee.tex", "w").write("\n".join(tex) + "\n")
# Bilan
print("Victoires / défaites significatives contre Linux (24 configurations par noyau) :")
for n in ["bfs", "pr"]:
    for p in POL:
        x = d[(d.noyau == n) & (d.politique == p)]
        print(f"  {n:3s} {NOM[p]:10s} victoires {int((x.sig & (x.ecart < 0)).sum()):2d}  défaites {int((x.sig & (x.ecart > 0)).sum()):2d}  "
              f"pire {x.ecart.max():+7.1f} %  meilleur {x.ecart.min():+6.1f} %")
# Figure : effet de la charge (sans pin, hors échelle), un panneau par noyau x graphe, un trait par nombre de fils
C = {"scam": "#2a78d6", "scamreeval": "#1baf7a", "scamv3": "#eb6834"}
fig, ax = plt.subplots(2, 3, figsize=(11, 5.6), sharex=True)
for i, n in enumerate(["bfs", "pr"]):
    for j, g in enumerate([14, 16, 18]):
        a = ax[i, j]; a.axhline(0, color="#888", lw=1)
        for p in ["scam", "scamreeval", "scamv3"]:
            for f, ls in [(4, "-"), (8, "--")]:
                x = d[(d.noyau == n) & (d.graphe == g) & (d.fils == f) & (d.politique == p)].sort_values("stress")
                a.plot(x.stress, x.ecart, ls, color=C[p], lw=2, marker="o", ms=4,
                       label=f"{NOM[p]}, {f} fils" if (i, j) == (0, 0) else None)
                s = x[x.sig]; a.scatter(s.stress, s.ecart, s=70, facecolors="none", edgecolors=C[p], lw=1.5)
        a.set_title(f"{n.upper()}, kron{g}", fontsize=10); a.grid(alpha=.25)
        if j == 0: a.set_ylabel("temps vs Linux (%)\n(< 0 = plus rapide)")
        if i == 1: a.set_xlabel("stresseurs CPU"); a.set_xticks([0, 1, 2, 3])
fig.legend(loc="lower center", ncol=6, fontsize=8, frameon=False)
fig.suptitle("GAPBS : écart de temps par rapport à Linux selon la charge (cercle = significatif, Holm)", fontsize=11)
fig.tight_layout(rect=(0, .06, 1, .96)); fig.savefig("figure_gapbs_charge.png", dpi=160); fig.savefig("figure_gapbs_charge.pdf")
print("Écrit : gapbs_harmonisee.csv, table_gapbs_harmonisee.md/.tex, figure_gapbs_charge.png/.pdf")
