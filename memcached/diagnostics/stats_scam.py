#!/usr/bin/env python3
"""stats_scam.py - Statistiques des décisions de SCAM à partir des traces (trace_mc.sh).
Usage : python3 stats_scam.py trace1.txt [trace2.txt ...]
Sorties, pour chaque trace T : T_processus.csv, T_coeurs.csv et T_stats.png, + résumé à l'écran.

Chaque ligne de trace = une migration proposée par Linux et la décision de SCAM :
  migrée            : SCAM a laissé passer ;
  bloquée (charge)  : le cœur proposé est déjà au moins aussi chargé (déséquilibre <= 0) ;
  bloquée (migr.)   : gain positif mais <= coût de migration seul ;
  bloquée (cache)   : gain positif, > coût de migration, mais <= coût de migration + coût de cache.

ATTENTION au nom de processus : si la ligne contient comm=/pid= (noyau patché), c'est le thread
sur lequel SCAM décide. Sinon, c'est la tâche qui tournait sur le cœur au moment de la décision
(le « contexte » : au réveil, celle qui réveille ; à l'équilibrage, celle qui tourne), PAS forcément
le thread déplacé. Le script l'écrit dans le résumé.
"""
import re, sys, os, collections
import pandas as pd, numpy as np, matplotlib
matplotlib.use("Agg"); import matplotlib.pyplot as plt

COL = {"migrée": "#2a78d6", "bloquée (charge)": "#eb6834", "bloquée (migr.)": "#9a9893", "bloquée (cache)": "#d55181"}
INK2, GRID = "#52514e", "#e4e3df"
plt.rcParams.update({"font.size": 10, "axes.edgecolor": GRID, "axes.labelcolor": INK2, "xtick.color": INK2, "ytick.color": INK2})
HEAD = re.compile(r"^\s*(?P<ctx>.+?)-(?P<ctxpid>\d+)\s+\[(?P<cpu>\d+)\].*?\s(?P<ts>\d+\.\d+):")

def parse(path):
    rows = []
    for line in open(path, errors="replace"):
        if "LLC vs Sched" not in line: continue
        v = dict(kv.split("=", 1) for kv in line.split() if "=" in kv)
        if "block_migration" not in v or v.get("src_cpu") == v.get("dst_cpu"): continue
        h = HEAD.match(line)
        if not h: continue
        im, cc, ml, b = int(v["imbalance"]), int(v["cache_cost"]), int(v["mig_lat_load"]), int(v["block_migration"])
        if not b: cat = "migrée"
        elif im <= 0: cat = "bloquée (charge)"
        elif im <= ml: cat = "bloquée (migr.)"
        else: cat = "bloquée (cache)"
        exact = "comm" in v
        name = v["comm"] if exact else re.sub(r"[-:/]\d+$", "", h["ctx"].strip())
        rows.append(dict(t=float(h["ts"]), proc=name, pid=int(v.get("pid", h["ctxpid"])), src=int(v["src_cpu"]),
                         dst=int(v["dst_cpu"]), imbalance=im, xhitm=int(v["xhitm"]), cache_cost=cc, mig=ml, cat=cat, exact=exact))
    return pd.DataFrame(rows)

for path in sys.argv[1:]:
    d = parse(path); base = os.path.splitext(path)[0]
    if d.empty: print(f"== {path} : aucune décision"); continue
    T = len(d); c = d.cat.value_counts()
    dur = d.t.max() - d.t.min()
    print(f"\n== {path}")
    print(f"{T} migrations proposées en {dur:.1f} s ({T / max(dur, 1e-9):.0f} par seconde), coût de migration = {d.mig.iloc[0]} unités")
    for k in COL: print(f"  {k:18s} {c.get(k, 0):6d}  ({100 * c.get(k, 0) / T:4.1f} %)")
    b = d[d.cat != "migrée"]
    print(f"  xhitm médian : migrées {d[d.cat == 'migrée'].xhitm.median():.0f}, bloquées {b.xhitm.median():.0f} ; "
          f"coût de cache médian {d.cache_cost.median():.0f} unités (max {d.cache_cost.max()})")
    print("  Processus : " + ("thread décidé (comm=/pid= dans la trace)." if d.exact.all() else
          "tâche en cours sur le cœur au moment de la décision (contexte), pas forcément le thread déplacé."))
    # par processus
    P = d.pivot_table(index="proc", columns="cat", values="t", aggfunc="count", fill_value=0).reindex(columns=list(COL), fill_value=0)
    P.insert(0, "proposées", P.sum(axis=1)); P["% bloquées"] = (100 * (1 - P["migrée"] / P["proposées"])).round(1)
    P["threads"] = d.groupby("proc").pid.nunique(); P = P.sort_values("proposées", ascending=False)
    P.to_csv(base + "_processus.csv"); print(P.head(12).to_string())
    # par paire de cœurs
    C = d.assign(bloq=d.cat != "migrée").groupby(["src", "dst"]).agg(proposées=("t", "count"), pct_bloquées=("bloq", "mean"))
    C["pct_bloquées"] = (100 * C.pct_bloquées).round(1); C.to_csv(base + "_coeurs.csv")
    # figure : par processus, matrice des cœurs, chronologie
    fig, ax = plt.subplots(1, 3, figsize=(15, 4.4), gridspec_kw={"width_ratios": [1.5, 0.9, 1.4]})
    top = P.head(8)[list(COL)][::-1]; left = np.zeros(len(top))
    for k in COL:
        ax[0].barh(top.index, top[k], left=left, color=COL[k], label=k); left += top[k].values
    ax[0].set_xlabel("migrations proposées"); ax[0].set_title("Décisions par processus" + ("" if d.exact.all() else " (contexte)"), fontsize=10)
    ax[0].legend(frameon=False, fontsize=8, loc="lower right")
    M = np.full((4, 4), np.nan)
    for (s, t), r in C.iterrows():
        if s < 4 and t < 4: M[s, t] = r.pct_bloquées
    im = ax[1].imshow(M, cmap="Oranges", vmin=0, vmax=100)
    for s in range(4):
        for t in range(4):
            if not np.isnan(M[s, t]): ax[1].text(t, s, f"{M[s, t]:.0f}%", ha="center", va="center", fontsize=9)
    ax[1].set_xticks(range(4)); ax[1].set_yticks(range(4)); ax[1].set_xlabel("cœur proposé"); ax[1].set_ylabel("cœur actuel")
    ax[1].set_title("% bloquées par paire de cœurs", fontsize=10)
    d["bin"] = ((d.t - d.t.min()) // 0.5) * 0.5
    Tl = d.pivot_table(index="bin", columns="cat", values="t", aggfunc="count", fill_value=0).reindex(columns=list(COL), fill_value=0)
    ax[2].stackplot(Tl.index, *[Tl[k] for k in COL], colors=[COL[k] for k in COL])
    ax[2].set_xlabel("temps (s)"); ax[2].set_ylabel("décisions par 0,5 s"); ax[2].set_title("Décisions dans le temps", fontsize=10)
    for a in (ax[0], ax[2]):
        a.grid(axis="x" if a is ax[0] else "y", color=GRID, lw=0.6); a.set_axisbelow(True)
        for sp in ("top", "right"): a.spines[sp].set_visible(False)
    fig.suptitle(f"SCAM : {T} migrations proposées, {100 * (1 - c.get('migrée', 0) / T):.0f} % bloquées — {os.path.basename(path)}", fontsize=10, color=INK2)
    fig.tight_layout(); fig.savefig(base + "_stats.png", dpi=160)
    print(f"  Écrit : {base}_processus.csv, {base}_coeurs.csv, {base}_stats.png")
