#!/usr/bin/env python3
import csv, glob, math, os, re, statistics as st

def pct(v, p):
    v = sorted(v); k = (len(v) - 1) * p / 100; i = int(k)
    return v[i] + (v[min(i + 1, len(v) - 1)] - v[i]) * (k - i)

# ---- loi de Student (bêta incomplète régularisée, Numerical Recipes) ----
def _betacf(a, b, x):
    qab, qap, qam = a + b, a + 1, a - 1; c, d = 1.0, 1 - qab * x / qap
    d = 1 / (d if abs(d) > 1e-300 else 1e-300); h = d
    for m in range(1, 300):
        m2 = 2 * m; aa = m * (b - m) * x / ((qam + m2) * (a + m2))
        d = 1 + aa * d; d = 1 / (d if abs(d) > 1e-300 else 1e-300); c = 1 + aa / c if abs(1 + aa / c) > 1e-300 else 1e-300; h *= d * c
        aa = -(a + m) * (qab + m) * x / ((a + m2) * (qap + m2))
        d = 1 + aa * d; d = 1 / (d if abs(d) > 1e-300 else 1e-300); c = 1 + aa / c if abs(1 + aa / c) > 1e-300 else 1e-300
        de = d * c; h *= de
        if abs(de - 1) < 1e-12: break
    return h
def _ibeta(a, b, x):
    if x <= 0: return 0.0
    if x >= 1: return 1.0
    bt = math.exp(math.lgamma(a + b) - math.lgamma(a) - math.lgamma(b) + a * math.log(x) + b * math.log(1 - x))
    return bt * _betacf(a, b, x) / a if x < (a + 1) / (a + b + 2) else 1 - bt * _betacf(b, a, 1 - x) / b
def welch_p(x, y):
    x = [math.log(v) for v in x]; y = [math.log(v) for v in y]
    vx, vy = st.variance(x) / len(x), st.variance(y) / len(y)
    if vx + vy == 0: return 0.0 if st.mean(x) != st.mean(y) else 1.0
    t = (st.mean(x) - st.mean(y)) / math.sqrt(vx + vy)
    df = (vx + vy) ** 2 / (vx ** 2 / (len(x) - 1) + vy ** 2 / (len(y) - 1))
    return _ibeta(df / 2, 0.5, df / (df + t * t))

# ---- lecture d'une campagne ----
def campagne(d):
    R = {}
    for r in csv.DictReader(open(f"{d}/resultats.csv")):
        log = f'{d}/r{r["rep"]}_{r["config"]}.log'
        if not os.path.exists(log): continue
        tr = [float(m) for m in re.findall(r"Trial Time:\s+([0-9.eE+-]+)", open(log).read())]
        if not tr: continue
        R.setdefault(r["config"], []).append(dict(moy=float(r["temps_moyen_s"]) * 1e3, p99=pct(tr, 99) * 1e3,
            p50=pct(tr, 50) * 1e3, n=len(tr), cpu=3 * float(r["part_cpu_stresseur_moy"] or "nan"), verif=r["verif"]))
    return R
def trouver(var, cles):
    if os.environ.get(var): return os.path.expanduser(os.environ[var])
    cand = []
    for f in glob.glob(os.path.expanduser("~worker4/oracle/*/resultats.csv")) + glob.glob(os.path.expanduser("~/oracle/*/resultats.csv")):
        rs = list(csv.DictReader(open(f))); cfgs = {r["config"] for r in rs}
        if not all(k in cfgs for k in cles): continue
        d = os.path.dirname(f); log = f'{d}/r{rs[0]["rep"]}_{rs[0]["config"]}.log'
        # kron14 seulement (GAPBS écrit « Graph has 16384 nodes ») ; 3 stresseurs (placement : 3 cœurs listés ; politique : non vérifiable ici)
        txt = open(log).read() if os.path.exists(log) else ""
        if "Graph has" in txt and "16384 nodes" not in txt: continue
        if any(r["type"] == "placement" and len(r["stress_cpus"].split(",")) != 3 for r in rs): continue
        cand.append(d)
    cand = sorted(set(cand), key=os.path.getmtime)
    print(f"Candidats {var} : {[os.path.basename(c) for c in cand]}")
    if not cand: raise SystemExit(f"Aucune campagne avec {cles} ; donner {var}=dossier")
    return cand[-1]

# PLACEMENTS : placements de la campagne EV à mettre dans le tableau (défaut « PME01 PME06 ») ; PA=none : sans la campagne NE01
PLACEMENTS = os.environ.get("PLACEMENTS", "PME01 PME06").split()
EV = trouver("EV", [PLACEMENTS[0], "scam"]); E = campagne(EV)
PA = None if os.environ.get("PA", "") == "none" else trouver("PA", ["NE01", "scam"])
P = campagne(PA) if PA else {}
print(f"Campagne EV : {EV}\nCampagne PA : {PA or '(aucune)'}")
for nom, R in (("EV", E), ("PA", P)):
    for c, v in sorted(R.items()):
        ko = sum(1 for x in v if x["verif"] not in ("ok", "na"))
        print(f"  {nom} {c:6s}: {len(v)} runs, {v[0]['n']} trials/run" + (f", {ko} run(s) verif KO" if ko else ""))
manque = [c for c in PLACEMENTS + ["scam", "nopin", "pin"] if c not in E]
if manque: raise SystemExit(f"Absent de la campagne EV : {manque}")

def m_sd(v, k): x = [r[k] for r in v]; return st.mean(x), (st.stdev(x) if len(x) > 1 else 0.0)
NOMS = ["Best fair placement", "Second-best fair placement", "Third-best fair placement"]
ORDRE = [(c, E, NOMS[i] if i < len(NOMS) else c) for i, c in enumerate(PLACEMENTS)]
if PA: ORDRE.append(("NE01", P, "BFS on one core, one stressor per core"))
ORDRE += [("scam", E, r"\solname{}"), ("nopin", E, "Linux (nopin)"), ("pin", E, "pin")]
print("\np99 run par run (ms) :")
for c in PLACEMENTS + ["scam", "nopin", "pin"]:
    print(f"  {c:6s}: " + " ".join(f"{r['p99']:.2f}" for r in E[c]))
ref_m, ref_p = m_sd(E[PLACEMENTS[0]], "moy")[0], m_sd(E[PLACEMENTS[0]], "p99")[0]
pv = {}
for c, R, _ in ORDRE:
    if c == "scam": continue
    for k in ("moy", "p99"): pv[(c, k)] = welch_p([r[k] for r in R["scam"]], [r[k] for r in R[c]])
adj = {}
for k in ("moy", "p99"):          # Holm, séparément pour la moyenne et pour le p99
    cs = sorted((pv[(c, k)], c) for c, _, _ in ORDRE if c != "scam"); run = 0; m = len(cs)
    for i, (p, c) in enumerate(cs): run = max(run, min(1, (m - i) * p)); adj[(c, k)] = run
print("\np corrigés (Holm) vs SCAM :")
for c, _, _ in ORDRE:
    if c != "scam": print(f"  {c:6s}: moyenne p = {adj[(c, 'moy')]:.4f}   p99 p = {adj[(c, 'p99')]:.4f}")

print(f"\n{'config':<40} {'moyenne (ms)':>16} {'p99 (ms)':>16} {'moy vs SCAM':>12} {'p99 vs SCAM':>12} {'CPU stress':>10}")
lignes = []
for c, R, lab in ORDRE:
    mm, ms = m_sd(R[c], "moy"); pm, ps = m_sd(R[c], "p99"); cpu = st.mean(r["cpu"] for r in R[c])
    sm, sp = st.mean(r["moy"] for r in R["scam"]), st.mean(r["p99"] for r in R["scam"])   # SCAM de la même campagne
    vm, vp = 100 * (mm / sm - 1), 100 * (pm / sp - 1)
    et = lambda k: "" if c == "scam" else ("$^{*}$" if adj[(c, k)] < 0.05 else "")
    print(f"{lab.replace(chr(92)+'solname{}','SCAM'):<40} {mm:8.3f} ± {ms:5.3f} {pm:8.3f} ± {ps:5.3f} {vm:+11.1f}% {vp:+11.1f}% {cpu:10.2f}")
    lignes.append(f"{lab} & {mm:.3f} $\\pm$ {ms:.3f} & {pm:.3f} $\\pm$ {ps:.3f} & {100*(mm/ref_m-1):+.1f}\\% & "
                  f"{vm:+.1f}\\%{et('moy')} & {vp:+.1f}\\%{et('p99')} & {cpu:.2f} \\\\")

tex = r"""\begin{table*}[t]
\centering
\caption{GAPBS BFS (kron14, 4 threads, 3 CPU stressors): \solname{} and the best static placements. Mean is the
average time per trial; p99 is the 99th percentile of the trial times of a run (8\,000 trials per run); both are
given as mean $\pm$ standard deviation over runs. Stressor CPU is the total CPU time received by the three stressors,
in cores. Each configuration is compared with interleaved \solname{} runs. $^{*}$: significant difference with
\solname{} (Welch test on log values, Holm correction, $p<0.05$).}
\label{tab:oracle}
\small
\begin{tabular}{lrrrrrr}
\toprule
Configuration & Mean (ms) & p99 (ms) & Mean vs.\ fair oracle & Mean vs.\ \solname{} & p99 vs.\ \solname{} & Stressor CPU (cores) \\
\midrule
""" + "\n".join(lignes) + r"""
\bottomrule
\end{tabular}
\end{table*}
"""
open("table_oracle_p99.tex", "w").write(tex)
print("\nÉcrit : table_oracle_p99.tex   (positif = plus lent que SCAM)")
