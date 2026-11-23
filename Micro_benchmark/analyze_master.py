import csv
import numpy as np
import matplotlib.pyplot as plt
from collections import Counter

def get_percentile(sorted_data, p):
    idx = int(round((p / 100.0) * (len(sorted_data) - 1)))
    return sorted_data[idx]

data = {}
with open("master_20runs_results.csv") as f:
    for row in csv.DictReader(f):
        key = (row["Workload"], row["Load_Level"], row["Policy"])
        if key not in data:
            data[key] = {"lat": [], "pmig": [], "kmig": [], "ctx": [], "l2": [], "traces": []}
        data[key]["lat"].append(float(row["Latency_ns"]))
        data[key]["pmig"].append(int(row["Prog_Migrations"]))
        data[key]["kmig"].append(int(row["Perf_CPU_Migrations"]))
        data[key]["ctx"].append(int(row["Perf_Ctx_Switches"]))
        data[key]["l2"].append(int(row["Perf_L2_Refills"]) / 1e6)
        data[key]["traces"].append(row["Core_Trace"])

levels = ["0%", "28%", "50%", "71%", "100%"]
policies = ["Pin", "NoPin", "SCAM", "SCAM_v3", "SCAM_Optimise_mem"]

for wl in ["Cache-Sensitive", "Non-Cache-Sensitive"]:
    print("\n" + "=" * 115)
    print(f"BILAN COMPLET SUR 20 RUNS : {wl.upper()} (2.40 GHz fixes)")
    print("=" * 115)
    print(f"{'Charge':<6} | {'Politique':<18} | {'Lat p50':<8} | {'Lat p99':<8} | {'Mig Prog (p50/Tot)':<18} | {'Mig Perf (Tot)':<14} | {'L2 Miss p50':<11} | {'Exemple Trajectoire'}")
    print("-" * 115)

    for lvl in levels:
        for pol in policies:
            d = data[(wl, lvl, pol)]
            lats = sorted(d["lat"])
            pmigs = sorted(d["pmig"])
            kmigs = d["kmig"]
            l2s = sorted(d["l2"])

            lat50, lat99 = get_percentile(lats, 50), get_percentile(lats, 99)
            pmig50, pmigtot = get_percentile(pmigs, 50), sum(pmigs)
            kmigtot = sum(kmigs)
            l2_50 = get_percentile(l2s, 50)
            [(trace_str, _)] = Counter(d["traces"]).most_common(1)

            print(f"{lvl:<6} | {pol:<18} | {lat50:6.2f}ns | {lat99:6.2f}ns | {pmig50:4d} / {pmigtot:<9d} | {kmigtot:<14d} | {l2_50:8.2f} M | {trace_str}")
        print("-" * 115)

# Génération des deux  graphiques (une par workload)
styles = {
    "Pin":               {"color": "#ff7f0e", "label": "Pin"},
    "NoPin":             {"color": "#4A4A4A", "label": "NoPin"},
    "SCAM":              {"color": "#1f77b4", "label": "SCAM"},
    "SCAM_v3":           {"color": "#2ca02c", "label": "SCAM v3"},
    "SCAM_Optimise_mem": {"color": "#d62728", "label": "SCAM Optimise_mem"}
}

x = np.arange(len(levels))
width = 0.16

for wl, filename in [("Cache-Sensitive", "final_cache_sensitive.png"), ("Non-Cache-Sensitive", "final_non_cache_sensitive.png")]:
    fig, axes = plt.subplots(2, 2, figsize=(17, 10))
    panels = [
        (0, 0, "lat",  50, "Latence accès mémoire p50 (ns)", "{:.1f}"),
        (0, 1, "lat",  99, "Latence accès mémoire p99 (ns)", "{:.1f}"),
        (1, 0, "l2",   50, "Défauts Cache L2 p50 (Millions)", "{:.1f}"),
        (1, 1, "pmig", 50, "Migrations pendant le programme (p50)", "{:.0f}")
    ]

    for r, c, mkey, pct, ylabel, fmt in panels:
        ax = axes[r][c]
        for idx, pol in enumerate(policies):
            vals = [get_percentile(sorted(data[(wl, lvl, pol)][mkey]), pct) for lvl in levels]
            offset = (idx - 2.0) * width
            bars = ax.bar(x + offset, vals, width, label=styles[pol]["label"], color=styles[pol]["color"], edgecolor="white", linewidth=0.6)
            for bar in bars:
                h = bar.get_height()
                if h > 0:
                    ax.annotate(fmt.format(h),
                                xy=(bar.get_x() + bar.get_width() / 2, h),
                                xytext=(0, 3), textcoords="offset points",
                                ha="center", va="bottom", fontsize=6.5, rotation=90)

        ax.set_ylabel(ylabel, fontsize=10, fontweight="bold")
        ax.set_xlabel("Load (--cache)", fontsize=10)
        ax.set_xticks(x)
        ax.set_xticklabels(levels, fontsize=9.5)
        _, ymax = ax.get_ylim()
        ax.set_ylim(0, ymax * 1.20 if ymax > 0 else 1)
        ax.grid(axis="y", linestyle=":", alpha=0.6)
        if r == 0 and c == 0:
            ax.legend(fontsize=8.5, loc="upper left")

    plt.tight_layout()
    plt.savefig(filename, dpi=300)
    print(f"Graphique généré : {filename}")
