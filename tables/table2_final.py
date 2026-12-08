#!/usr/bin/env python3
"""table2_final.py - Table 2 finale (style du papier SCAM) à partir de table2_memcached_fusion.md.
Usage : python3 table2_final.py table2_memcached_fusion.md  -> table2_final.tex (+ table2_final_standalone.tex)"""
import re, sys
src = sys.argv[1] if len(sys.argv) > 1 else "table2_memcached_fusion.md"
rows = []
for l in open(src):
    f = [x.strip() for x in l.strip().strip("|").split("|")]
    if len(f) != 7 or not re.match(r"\d+ %", f[0]): continue
    rows.append(f)
def cell(s):
    b = s.startswith("**")
    if b: s = s[2:]; s = s[:-2] if s.endswith("**") else s
    star = s.endswith("*"); s = s.rstrip("*")
    v = float(s); return v, b, star
def fmt(v, b, star):
    t = f"{v:.2f}"
    if b: t = r"\textbf{" + t + "}"
    if star: t += r"$^{*}$"
    return t
L = [r"\begin{table}[t]", r"\centering", r"\small", r"\setlength{\tabcolsep}{4pt}",
     r"\caption{Latence P99 (ms) de Memcached sur Raspberry Pi~5 (4 cœurs Cortex-A76), protocole du papier SCAM "
     r"(memtier, 4 threads). Moyenne géométrique de 8 runs (deux campagnes, corrigée de l'effet campagne). "
     r"\textbf{Gras} : meilleure politique. $^{*}$ : écart $>10\,\%$ avec Linux, significatif (modèle politique + campagne, "
     r"correction de Holm). $^{\dagger}$ : configuration limitée par le réseau (non testée).}",
     r"\label{tab:memcached-p99}",
     r"\begin{tabular}{rrr rrrr r}", r"\toprule",
     r"Charge & Clients & Pipeline & pin & Linux & SCAM & SCAM v3 & v3 vs Linux \\", r"\midrule"]
prev = None
for f in rows:
    load = f[0].replace(" %", r"\,\%"); pipe = f[2]; net = "†" in pipe; pipe = pipe.replace("†", "")
    vals = [cell(x) for x in f[3:]]
    d = (vals[3][0] / vals[1][0] - 1) * 100
    d = round(d); dtxt = ("$-$" if d < 0 else ("+" if d > 0 else "")) + f"{abs(d)}\\,\\%"
    if vals[3][2]: dtxt = r"\textbf{" + dtxt + "}"
    if prev is not None and f[0] != prev: L.append(r"\midrule")
    first = f[0] != prev; prev = f[0]
    L.append(f"{load if first else ''} & {f[1]} & {pipe}{'$^{\\dagger}$' if net else ''} & " +
             " & ".join(fmt(*v) for v in vals) + f" & {dtxt} \\\\")
L += [r"\bottomrule", r"\end{tabular}", r"\end{table}"]
open("table2_final.tex", "w").write("\n".join(L) + "\n")
open("table2_final_standalone.tex", "w").write(
    "\\documentclass{article}\n\\usepackage[T1]{fontenc}\n\\usepackage[utf8]{inputenc}\n\\usepackage[french]{babel}\n"
    "\\usepackage{booktabs}\n\\usepackage[margin=1.5cm]{geometry}\n\\pagestyle{empty}\n\\begin{document}\n"
    + "\n".join(L).replace(r"\begin{table}[t]", r"\begin{table}[h]") + "\n\\end{document}\n")
print("Écrit : table2_final.tex (à inclure dans le papier) et table2_final_standalone.tex (à compiler seul)")
