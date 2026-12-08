#!/usr/bin/env python3
"""plot_fig1.py - Figure 1 (p99 Memcached, pin vs nopin) et carte du gain du pinning.
Usage : python3 plot_fig1.py p99.csv
Sorties : fig1_memcached_c100.png, fig_pin_gain_all.png, table_pin_gain.csv
"""
import sys
import numpy as np
import pandas as pd
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.colors import LinearSegmentedColormap

C_NOPIN, C_PIN = "#2a78d6", "#eb6834"
INK, INK2, GRID = "#0b0b0b", "#52514e", "#e4e3df"
plt.rcParams.update({"font.size": 10, "axes.edgecolor": GRID, "axes.labelcolor": INK2,
                     "xtick.color": INK2, "ytick.color": INK2, "text.color": INK})

d = pd.read_csv(sys.argv[1] if len(sys.argv) > 1 else "p99.csv")
g = (d.groupby(["load_pct", "clients", "pipeline", "mode"])["p99_ms"]
       .agg(["mean", "std", "count"]).unstack("mode"))
m, s = g["mean"], g["std"]
# Convention du papier : gain > 0 => pin réduit le p99 par rapport à nopin
gain = (m["nopin"] - m["pin"]) / m["nopin"] * 100
out = pd.DataFrame({"nopin_ms": m["nopin"], "nopin_std": s["nopin"],
                    "pin_ms": m["pin"], "pin_std": s["pin"],
                    "pin_gain_pct": gain, "runs": g["count"]["pin"]}).round(3)
out.to_csv("table_pin_gain.csv")

# ---------- Figure 1 : 100 clients, pipelines 1/10/100 ----------
loads = sorted(d.load_pct.unique())
fig, axes = plt.subplots(1, 3, figsize=(12, 3.6))
x = np.arange(len(loads)); w = 0.36
for ax, p in zip(axes, [1, 10, 100]):
    sub = out.xs((100, p), level=("clients", "pipeline"))
    ax.bar(x - w/2 - 0.01, sub.nopin_ms, w, yerr=sub.nopin_std, color=C_NOPIN,
           label="nopin", capsize=2, error_kw={"ecolor": INK2, "lw": 0.8})
    ax.bar(x + w/2 + 0.01, sub.pin_ms, w, yerr=sub.pin_std, color=C_PIN,
           label="pin", capsize=2, error_kw={"ecolor": INK2, "lw": 0.8})
    top = max(sub.nopin_ms.max(), sub.pin_ms.max())
    for i, gv in enumerate(sub.pin_gain_pct):
        y = max(sub.nopin_ms.iloc[i], sub.pin_ms.iloc[i]) + top * 0.06
        ax.text(x[i], y, f"{gv:+.0f}%", ha="center", fontsize=8.5,
                color=INK if abs(gv) >= 10 else INK2,
                fontweight="bold" if abs(gv) >= 10 else "normal")
    ax.set_ylim(0, top * 1.25)
    ax.set_xticks(x, [f"{l}" for l in loads])
    ax.set_xlabel("charge de fond (%)")
    ax.set_title(f"client=100 pipe={p}", fontsize=10)
    ax.grid(axis="y", color=GRID, lw=0.6); ax.set_axisbelow(True)
    for sp in ("top", "right"): ax.spines[sp].set_visible(False)
axes[0].set_ylabel("latence p99 (ms)")
axes[0].legend(frameon=False, loc="upper left")
fig.suptitle("Memcached sur Raspberry Pi 5 : p99 pin vs nopin (moyenne ± écart-type, 3 runs).\n"
             "Étiquette = gain du pinning sur nopin (positif = pin meilleur)", fontsize=10, color=INK2)
fig.tight_layout()
fig.savefig("fig1_memcached_c100.png", dpi=160)

# ---------- Carte du gain : toutes les configurations (façon Figure 5) ----------
cmap = LinearSegmentedColormap.from_list("div", ["#e34948", "#f0efec", "#2a78d6"])
rows = [(c, p) for c in [1, 10, 100] for p in [1, 10, 100]]
M = np.array([[gain.loc[(l, c, p)] for l in loads] for (c, p) in rows])
fig, ax = plt.subplots(figsize=(7, 5.2))
ax.imshow(np.clip(M, -100, 100), cmap=cmap, vmin=-100, vmax=100, aspect="auto")
for i in range(M.shape[0]):
    for j in range(M.shape[1]):
        ax.text(j, i, f"{M[i, j]:+.0f}", ha="center", va="center", fontsize=9,
                color="white" if abs(M[i, j]) > 60 else INK)
ax.set_xticks(range(len(loads)), [f"{l} %" for l in loads])
ax.set_yticks(range(len(rows)), [f"{c}c/{p}p" for c, p in rows])
ax.set_xlabel("charge de fond")
ax.set_title("Gain du pinning sur nopin, p99 (%)\nbleu = pin meilleur, rouge = pin pire",
             fontsize=10, color=INK2)
for sp in ax.spines.values(): sp.set_visible(False)
fig.tight_layout()
fig.savefig("fig_pin_gain_all.png", dpi=160)
print(out.to_string())
