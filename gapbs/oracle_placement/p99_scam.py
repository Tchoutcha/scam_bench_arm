import csv, glob, os, statistics as st
from collections import defaultdict
def lire(f): return [int(r["ops"]) for r in csv.DictReader(open(f))]
def pct(v, p):
    v = sorted(v); k = (len(v) - 1) * p / 100; i = int(k); return v[i] + (v[min(i + 1, len(v) - 1)] - v[i]) * (k - i)
for nom, motif, suf in [("sans partage", "/home/worker4/omig2/ext_*", "_T.csv"),
                        ("partage (autre processus)", "/home/worker4/opart/part_*", "_T.csv"),
                        ("tampon partagé (2 threads)", "/home/worker4/oshared/shared_*", "_T2.csv")]:
    d = sorted(x for x in glob.glob(motif) if os.path.exists(x + "/resume.txt"))
    if not d: continue
    d = d[-1]; cfg = dict(x.split("=") for x in open(d + "/temps.txt").read().split())
    K0, NB = int(cfg["T0"]) * 10, int(cfg["DUREE"]) * 10
    runs = defaultdict(list)
    for r in csv.DictReader(open(d + "/runs.csv")):
        f = f'{d}/runs/{r["situation"]}_{r["version"]}_r{r["rep"]}{suf}'
        if os.path.exists(f): runs[(r["situation"], r["version"])].append(lire(f))
    def t_fin(T, N):
        c = 0
        for k in range(K0, NB):
            if T[k] and c + T[k] >= N: return (k - K0 + (N - c) / T[k]) / 10
            c += T[k]
        return None
    print(f"\n== {nom} ({os.path.basename(d)}) : latence de T normalisée par la médiane Linux de sa situation")
    print(f"   {'travail':>8} | {'Linux p50':>9} {'p90':>6} {'p99':>6} | {'SCAM p50':>9} {'p90':>6} {'p99':>6} | p99 SCAM / p99 Linux")
    sits = {s for s, v in runs}
    for c in (2, 10, 50):
        L, S = [], []
        for s in sits:
            if not runs.get((s, "migrer")) or not runs.get((s, "linux")) or not runs.get((s, "scam")): continue
            solo = st.median(sum(T[NB - 500:]) / 500 for T in runs[(s, "migrer")]); N = solo * c * 10
            tl = [t for t in (t_fin(T, N) for T in runs[(s, "linux")]) if t]; ts = [t for t in (t_fin(T, N) for T in runs[(s, "scam")]) if t]
            if not tl or not ts: continue
            m = st.median(tl); L += [t / m for t in tl]; S += [t / m for t in ts]
        print(f"   {c:>6} ms | {pct(L,50):9.2f} {pct(L,90):6.2f} {pct(L,99):6.2f} | {pct(S,50):9.2f} {pct(S,90):6.2f} {pct(S,99):6.2f} | {100*(pct(S,99)/pct(L,99)-1):+6.1f} %   (n = {len(L)} / {len(S)} runs)")
