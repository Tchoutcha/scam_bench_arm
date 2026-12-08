#!/usr/bin/env python3
""""""
import sys, pandas as pd
COLS = ["nopin", "pin", "scam", "scamreeval", "scamv3", "scamv3reeval"]
NOMS = ["nopin", "pin", "SCAM", "SCAM opt.", "SCAM v3", "SCAM v3 opt."]
lire = lambda f: pd.read_csv(f).set_index(["load_pct", "clients", "pipeline"])
mc = lire(sys.argv[1]); rd = lire(sys.argv[2]) if len(sys.argv) > 2 else None
def vals(d, k):
    if d is None or k not in d.index: return ["--"] * len(COLS)
    return [f"{d.loc[k, m]:.2f}" if m in d.columns else "--" for m in COLS]
n = len(COLS)
L = [r"\begin{table*}[t]", r"\centering", r"\footnotesize", r"\setlength{\tabcolsep}{3.5pt}",
     r"\caption{P99 tail latency (ms) for Memcached and Redis on a Raspberry Pi~5 (4 Cortex-A76 cores) "
     r"across load levels, client counts, and pipeline depths. For each, we report results for nopin, pin, SCAM and SCAM v3, "
     r"without and with refusal memory (opt.).}",
     r"\label{tab:p99-arm}",
     r"\begin{tabular}{rrr " + "r" * n + " " + "r" * n + "}", r"\toprule",
     rf" & & & \multicolumn{{{n}}}{{c}}{{Memcached}} & \multicolumn{{{n}}}{{c}}{{Redis}} \\",
     rf"\cmidrule(lr){{4-{3+n}}}\cmidrule(lr){{{4+n}-{3+2*n}}}",
     r"Load (\%) & Clients & Pipeline & " + " & ".join(NOMS) + " & " + " & ".join(NOMS) + r" \\", r"\midrule"]
for i, load in enumerate([0, 28, 50, 71, 100]):
    if i: L.append(r"\midrule")
    j = 0
    for c in (1, 10, 100):
        for p in (1, 10, 100):
            k = (load, c, p); lab = rf"\multirow{{9}}{{*}}{{{load}}}" if j == 0 else ""; j += 1
            L.append(f"{lab} & {c} & {p} & " + " & ".join(vals(mc, k)) + " & " + " & ".join(vals(rd, k)) + r" \\")
L += [r"\bottomrule", r"\end{tabular}", r"\end{table*}"]
open("table2_papier.tex", "w").write("\n".join(L) + "\n")
open("table2_papier_standalone.tex", "w").write(
    "\\documentclass{article}\n\\usepackage{booktabs,multirow}\n\\usepackage[margin=1cm,landscape]{geometry}\n"
    "\\pagestyle{empty}\n\\begin{document}\n" + "\n".join(L).replace("table*}[t]", "table*}[h]") + "\n\\end{document}\n")
print("Écrit : table2_papier.tex (\\usepackage{booktabs,multirow}) et table2_papier_standalone.tex")
