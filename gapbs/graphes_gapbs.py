#!/usr/bin/env python3
"""
Usage : python3 graphes_gapbs.py "étiquette:motif_des_dossiers" ...
Exemple :
  python3 graphes_gapbs.py "g=20, 4 fils + charge:ordre1/results_gapbs_*" \
                           "g=16, 8 fils:results_gapbs_*_20261120_155035" \
                           "g=18, 8 fils:results_gapbs_*_20261120_161422"
Barres = p50 : médiane des p50 par run ; p99 : sur tous les essais ; migrations : médiane par run.
Figures : gapbs_p50.png, gapbs_p99.png, gapbs_migrations.png"""
import sys, re, glob, os, statistics as st
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt

MODES = [("nopin", "Linux", "#8c8b86"), ("pin", "pin", "#6250d6"), ("scam", "SCAM", "#2a78d6"),
         ("scamv3", "SCAM v3", "#eb6834"), ("scamreeval", "SCAM réévaluation", "#1baf7a"), ("scamv3reeval", "SCAM v3 réévaluation", "#7a5bd6")]

def pct(v, p):
    v = sorted(v); i = min(len(v) - 1, max(0, round(p / 100 * len(v) + 0.5) - 1)); return v[i]

groupes = []          # (titre, {mode: {"p50":..., "p99":..., "mig":...}})
for arg in sys.argv[1:]:
    etiquette, motif = arg.split(":", 1)
    dossiers = sorted(glob.glob(motif))
    for k in ("bfs", "pr", "cc", "bc", "sssp", "tc"):
        val = {}
        for d in dossiers:
            m = re.search(r"results_gapbs_([a-z0-9]+)_", os.path.basename(d.rstrip("/")))
            if not m: continue
            essais, p50s, migs = [], [], []
            for log in sorted(glob.glob(f"{d}/{k}_run*.log")):
                t = [float(x) * 1000 for x in re.findall(r"Trial Time:\s*([\d.]+)", open(log).read())]
                if not t: continue
                essais += t; p50s.append(st.median(t))
                perf = log[:-4] + ".perf"
                if os.path.exists(perf):
                    for l in open(perf):
                        if "cpu-migrations" in l:
                            try: migs.append(float(l.split(",")[0]))
                            except ValueError: pass
            if essais:
                val[m.group(1)] = {"p50": st.median(p50s), "p99": pct(essais, 99),
                                   "mig": st.median(migs) if migs else 0}
        if val:
            groupes.append((f"{k}\n{etiquette}", val))

if not groupes:
    sys.exit("Aucun résultat trouvé : vérifie les motifs de dossiers.")

FIGS = [("p50", "Latence P50 (ms)", "gapbs_p50.png"), ("p99", "Latence P99 (ms)", "gapbs_p99.png"),
        ("mig", "Migrations par run", "gapbs_migrations.png")]
for cle, titre, fichier in FIGS:
    fig, axes = plt.subplots(1, len(groupes), figsize=(3.2 * len(groupes), 3.6), squeeze=False)
    for ax, (nom, val) in zip(axes[0], groupes):
        presents = [x for x in MODES if x[0] in val]
        for i, (m, lab, coul) in enumerate(presents):
            y = val[m][cle]
            ax.bar(i, y, 0.75, color=coul, label=lab, zorder=2)
            ax.text(i, y, f"{y:.0f}" if cle == "mig" or y >= 100 else f"{y:.2f}",
                    ha="center", va="bottom", fontsize=7)
        ax.set_xticks([])
        ax.set_title(nom, fontsize=9)
        ax.grid(axis="y", color="#e4e3df", zorder=1)
        ax.spines[["top", "right"]].set_visible(False)
        ax.margins(y=0.12)
    h = [plt.Rectangle((0, 0), 1, 1, color=c) for _, _, c in MODES]
    fig.legend(h, [l for _, l, _ in MODES], loc="upper center", ncol=len(MODES), frameon=False)
    fig.suptitle(titre, x=0.01, y=0.9, ha="left", fontsize=10)
    fig.tight_layout(rect=(0, 0, 1, 0.86))
    fig.savefig(fichier, dpi=200)
    print("Figure :", fichier)
