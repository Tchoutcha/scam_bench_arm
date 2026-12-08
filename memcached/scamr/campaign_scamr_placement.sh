#!/usr/bin/env bash
# campaign_scamr_placement.sh - SCAM vs SCAM-R sur Memcached, MÊME placement de départ pour les deux.
# Placement imposé au démarrage (workers et stresseurs épinglés), puis libéré (0-3) juste avant la mesure.
# PLACEMENTS : reparti (worker i -> cœur i) ; entasse (workers 0,1 -> cœur 0 ; 2,3 -> cœur 1). Un stresseur par cœur.
# Le cœur de chaque mc-worker est relevé chaque seconde pendant la mesure.
# (même serveur, mêmes stresseurs épinglés 0-3, même memtier), une configuration :
# charge 14/14 (100 % : 4 stresseurs), 100 clients, pipeline 100. Ordre alterné, RUNS répétitions.
# Pendant chaque mesure : trace SCAM sur worker4, comptée avec la même logique que pour GAPBS.
# Lancé depuis gamepc :  ./campaign_scamr_memcached.sh
set -euo pipefail
SERVER_SSH=${SERVER_SSH:-user@SERVER_IP}
SERVER_HOST=${SERVER_HOST:-SERVER_IP}
PORT=11211
LOAD=${LOAD:-14}; CL=${CL:-100}; P=${P:-100}
RUNS=${RUNS:-5}
TEST_TIME=${TEST_TIME:-60}
MT_THREADS=${MT_THREADS:-4}
NCORES=4
RPS=${RPS:-e}
PLACEMENTS=${PLACEMENTS:-"reparti entasse"}
OUT=${OUT:-results_scamr_placement_$(date +%Y%m%d_%H%M)}
RDIR=/home/worker4/$(basename "$OUT")          # traces côté worker4
CSV=$OUT/scamr.csv
mkdir -p "$OUT/json"
ulimit -n "$(ulimit -Hn)" 2>/dev/null || true
rs() { timeout 300 ssh -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=10 "$SERVER_SSH" "$@"; }

for b in memtier_benchmark python3; do command -v "$b" >/dev/null || { echo "client : $b manquant" >&2; exit 1; }; done
rs 'command -v memcached >/dev/null && command -v stress-ng >/dev/null && sudo -n true' || { echo "serveur : memcached, stress-ng ou sudo manquant" >&2; exit 1; }
rs "pgrep -af 'compter_scamr|ablation|campagne|lancer_' | grep -v pgrep" && { echo "serveur : une autre campagne tourne" >&2; exit 1; } || true

rs "sudo bash -s -- $RPS $RDIR" <<'EOF2' | tee "$OUT/meta.txt"
set -e
systemctl stop k3s-agent docker containerd 2>/dev/null || true
[ -x /usr/local/bin/k3s-killall.sh ] && /usr/local/bin/k3s-killall.sh >/dev/null 2>&1 || true
for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do echo performance > "$g"; done
pkill -x memcached || true; pkill -x redis-server || true; pkill stress-ng || true
echo "$1" > /sys/class/net/eth0/queues/rx-0/rps_cpus
sysctl -qw kernel.sched_llc_use_util_load=1 kernel.sched_llc_trace=0 kernel.sched_llc_cache_miss_cost_cycles=61 kernel.sched_llc_mig_latency_ns=182018
echo 65536 > /sys/kernel/tracing/buffer_size_kb
mkdir -p "$2"; chown worker4: "$2"
echo "[serveur] $(uname -r) | governor=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor) | rps=$(cat /sys/class/net/eth0/queues/rx-0/rps_cpus)"
sysctl kernel.sched_llc_cache_miss_cost_cycles kernel.sched_llc_mig_latency_ns kernel.sched_llc_use_util_load
memcached -V
EOF2
memtier_benchmark --version | head -1 | tee -a "$OUT/meta.txt"

cleanup() { rs 'sudo pkill -x memcached; sudo pkill stress-ng; sudo sysctl -qw kernel.sched_llc_trace=0 kernel.sched_llc_refus_max=0 kernel.sched_llc_vs_sched=0 kernel.sched_llc_vs_sched_enable=1' >/dev/null 2>&1 || true; }
trap cleanup EXIT
trap 'echo "Arrêt demandé." >&2; exit 130' INT TERM

# Serveur : identique à campaign_paper.sh (stresseurs d'abord, puis memcached), modes scam / scamr
start_server() {  # $1 = mode, $2 = placement
  rs "sudo bash -s -- $1 $2 $NCORES" <<'EOF2'
set -e
mode=$1; pl=$2; ncores=$3
pkill -x memcached || true; pkill stress-ng || true
for k in $(seq 1 50); do pgrep -x memcached >/dev/null || pgrep stress-ng >/dev/null || break; sleep 0.1; done
case "$mode" in
  scam)  sysctl -qw kernel.sched_llc_vs_sched=1 kernel.sched_llc_vs_sched_enable=1 kernel.sched_llc_refus_max=0 kernel.sched_llc_refus_jiffies=0 ;;
  scamr) sysctl -qw kernel.sched_llc_vs_sched=1 kernel.sched_llc_vs_sched_enable=1 kernel.sched_llc_refus_max=3 kernel.sched_llc_refus_jiffies=2 ;;
  *) echo "mode inconnu $mode" >&2; exit 1 ;;
esac
case "$pl" in reparti) cw=(0 1 2 3) ;; entasse) cw=(0 0 1 1) ;; *) echo "placement inconnu $pl" >&2; exit 1 ;; esac
for k in $(seq 0 $((ncores-1))); do nohup stress-ng --cpu 1 --taskset "$k" >/dev/null 2>&1 </dev/null & done
memcached -d -u nobody -t "$ncores" -c 100000 -p 11211 -l 0.0.0.0 -P /tmp/mc.pid
for k in $(seq 1 30); do [ -s /tmp/mc.pid ] && break; sleep 0.1; done
sleep 1
pid=$(cat /tmp/mc.pid); n=0
for t in /proc/"$pid"/task/*; do
  case "$(cat "$t/comm")" in mc-worker*) taskset -pc "${cw[$n]}" "${t##*/}" >/dev/null; n=$((n+1));; esac
done
[ "$n" -eq "$ncores" ] || { echo "placement : $n mc-worker au lieu de $ncores" >&2; exit 1; }
echo "    $mode / $pl : workers -> ${cw[*]} | vs_sched=$(sysctl -n kernel.sched_llc_vs_sched) enable=$(sysctl -n kernel.sched_llc_vs_sched_enable) refus_max=$(sysctl -n kernel.sched_llc_refus_max) jiffies=$(sysctl -n kernel.sched_llc_refus_jiffies)" >&2
EOF2
}
# Libère tout le monde sur 0-3 et lance le relevé du placement des mc-worker (1 échantillon / s)
liberer() {  # $1 = fichier de relevé
  rs "sudo bash -s -- $RDIR/$1 $TEST_TIME" <<'EOF2'
pid=$(cat /tmp/mc.pid)
for t in /proc/"$pid"/task/*; do taskset -pc 0-3 "${t##*/}" >/dev/null; done
for p in $(pgrep stress-ng); do taskset -apc 0-3 "$p" >/dev/null 2>&1 || true; done
cat > /tmp/releve.sh <<'EOS'
#!/bin/bash
# $1 = pid memcached, $2 = durée (s), $3 = fichier
for i in $(seq 1 "$2"); do
  ps -L -o tid=,comm=,psr= -p "$1" | awk -v i="$i" '/mc-worker/ {print i, $1, $3}'
  sleep 1
done > "$3"
EOS
chmod +x /tmp/releve.sh
nohup /tmp/releve.sh "$pid" "$2" "$1" >/dev/null 2>&1 </dev/null &
EOF2
}
# Résumé du relevé : cœurs distincts moyens occupés par les 4 workers, % d'échantillons avec 2+ workers sur un cœur, changements de cœur
placement_resume() {  # $1 = fichier de relevé
  rs "bash -s -- $RDIR/$1" <<'EOF2'
awk '{ c[$1" "$3]++; if (($2 in prec) && prec[$2]!=$3) mv++; prec[$2]=$3; ech[$1]=1 }
  END { for (k in c) { split(k,a," "); d[a[1]]++; if (c[k]>=2) m[a[1]]=1 }
        n=0; s=0; e=0; for (i in ech) { n++; s+=d[i]; if (i in m) e++ }
        printf "%.2f,%.0f,%d\n", (n?s/n:0), (n?100*e/n:0), mv }' "$1" 2>/dev/null || echo ",,"
EOF2
}
trace_on()  { rs 'sudo bash -c "echo > /sys/kernel/tracing/trace; sysctl -qw kernel.sched_llc_trace=1"'; }
# Arrête la trace, la sauvegarde, et renvoie : E,R,A,Q,M,EB,RB,MB,LOST,premieres_activ,activ_totales,taches_activees,activ_bench
trace_off() {  # $1 = nom du fichier
  rs "sudo bash -s -- $RDIR/$1" <<'EOF2'
sysctl -qw kernel.sched_llc_trace=0
cp /sys/kernel/tracing/trace "$1"; chown worker4: "$1"
awk '
  /LLC vs Sched/ { delete f; for(i=1;i<=NF;i++){ split($i,a,"="); f[a[1]]=a[2] }
    p=f["pid"]; b=(f["comm"] ~ /^(mc-|memcached)/)
    if (f["block_migration"]==1) { n[p]++; if (n[p]>=3) { AT++; T[p]=1; if (b) AB++ }; if (n[p]==3) A3++ } else n[p]=0
    if (f["src_cpu"]==f["dst_cpu"]) next
    E++; if (f["block_migration"]==1) R++; else A++
    if (f["src_load"]+0 <= f["mig_overhead"]+0) Q++
    if (b) { EB++; if (f["block_migration"]==1) RB++ } }
  /SCAM memoire/ { M++; if ($0 ~ /comm=(mc-|memcached)/) MB++ }
  /LOST/ { L++ }
  END { nt=0; for (p in T) nt++; printf "%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d\n", E,R,A,Q,M,EB,RB,MB,L,A3,AT,nt,AB }' "$1"
EOF2
}
pause() { rs 'sleep 20; t=20; while [ $t -lt 240 ] && [ $(cat /sys/class/thermal/thermal_zone0/temp) -gt 58000 ]; do sleep 10; t=$((t+10)); done'; }
parse_json() {
  python3 - "$1" <<'EOF2'
import json, sys
s = json.load(open(sys.argv[1]))["ALL STATS"]; tot = s["Totals"]
pl = tot.get("Percentile Latencies", {})
def p(pre):
    for k, v in pl.items():
        if k.lower().startswith(pre): return v
    return ""
print(f'{tot.get("Ops/sec","")},{p("p50")},{p("p99.0")},{p("p99.9")}')
EOF2
}

echo "politique,placement,rep,charge14,clients,pipeline,mt_threads,ops_sec,p50_ms,p99_ms,p999_ms,eval_calculees,refusees,acceptees,sortie_rapide_possible,evitees_memoire,eval_bench,refusees_bench,evitees_bench,perdues,premieres_activations,activations_totales,taches_activees,activ_bench,coeurs_distincts_moy,pct_ech_partage,changements_coeur,temp_mC,throttled,timestamp" > "$CSV"
for r in $(seq 1 "$RUNS"); do
 for pl in $PLACEMENTS; do
  for mode in $( [ $((r % 2)) = 1 ] && echo "scam scamr" || echo "scamr scam" ); do
    echo "== rep=$r placement=$pl mode=$mode"
    start_server "$mode" "$pl"
    sleep 5
    json="$OUT/json/r${r}_${pl}_${mode}.json"; rm -f "$json"
    liberer "place_${mode}_${pl}_r${r}.txt"
    trace_on
    timeout $((TEST_TIME + 90)) memtier_benchmark -h "$SERVER_HOST" -p $PORT -P memcache_binary \
      -t "$MT_THREADS" -c "$CL" --pipeline="$P" --data-size=200 --key-pattern=Z:Z \
      --key-minimum=1 --key-maximum=100000 --test-time="$TEST_TIME" -x 1 \
      --print-percentiles=50,99,99.9 --json-out-file="$json" --hide-histogram >/dev/null 2>&1 || true
    cpt=$(trace_off "${mode}_${pl}_r${r}.trace")
    plc=$(placement_resume "place_${mode}_${pl}_r${r}.txt")
    [ -s "$json" ] && stats=$(parse_json "$json") || { echo "  ERREUR : pas de JSON" >&2; stats=",,,"; }
    tmp=$(rs 'cat /sys/class/thermal/thermal_zone0/temp'); thr=$(rs 'sudo vcgencmd get_throttled | cut -d= -f2')
    echo "$mode,$pl,$r,$LOAD,$CL,$P,$MT_THREADS,$stats,$cpt,$plc,$tmp,$thr,$(date -Iseconds)" >> "$CSV"
    echo "  $stats | $cpt | placement $plc"
    rs 'sudo pkill -x memcached; sudo pkill stress-ng' || true
    pause
  done
 done
done
column -s, -t < "$CSV"
echo "Terminé : $CSV (traces sur worker4 : $RDIR)"
