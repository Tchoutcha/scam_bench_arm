#!/usr/bin/env bash
# campaign_paper.sh - Table 2 du papier SCAM (Memcached), avec LEUR protocole, adapté aux 4 cœurs du Pi 5.
# Lancé depuis worker3 (client). Le serveur worker4 est piloté en SSH.
#
# Ce qui vient de leurs scripts (dépôt du papier) :
#   client  (remote_memcached.sh) : memtier -t 14 -c {1,10,100} --pipeline {1,10,100} --data-size 200
#            --key-pattern Z:Z --key-minimum 1 --key-maximum 100000 -P memcache_binary --test-time 60,
#            ratio memtier par défaut, AUCUN préremplissage ; les 9 configurations à la suite sur le même serveur.
#   serveur (start-kv.sh, appelé avec nthreads = nombre de CPU, bgtype = CPU-intensive) :
#            memcached -t <nb de CPU> -c 100000 ; pin = chaque mc-worker sur un CPU, thread principal libre ;
#            stresseurs stress-ng priorité normale, épinglés sur les CPU du serveur ;
#            SCAM : sched_llc_vs_sched=1 partout ; _enable=0 (pin, nopin) ou 1 (SCAM).
#   charges  (remote_launch_kv.sh / run_all) : 0, 4, 7, 10, 14 stresseurs sur 14 cœurs
#            = 0 ; 28,6 % ; 50 % ; 71,4 % ; 100 % de la capacité -> sur 4 cœurs : 0 ; 1 + 1 à 14 % ; 2 ; 2 + 1 à 86 % ; 4.
# Ce qui est à nous : ordre des modes tiré au hasard, mode scamv3 en plus, RUNS (eux : 1) ;
#   relevé du CPU du client et de worker4 (total, par cœur, part de memcached) AVANT et APRÈS chaque mesure
#   (lecture de /proc/stat, sans rien lancer pendant la mesure).
# Modes : nopin, pin, scam (SCAM d'origine), scamv3 (notre version).
# Reprise : relancer le script saute les points déjà présents dans le CSV.
set -euo pipefail

SERVER_SSH=${SERVER_SSH:-user@SERVER_IP}
SERVER_HOST=${SERVER_HOST:-SERVER_IP}
PORT=11211
MODES=${MODES:-"pin nopin scam scamv3"}   # ordre de leur script : pin, nopin, custnopin (SCAM), puis le nôtre
LOADS=${LOADS:-"0 4 7 10 14"}          # stresseurs sur 14 cœurs, comme le papier
CLIENTS=${CLIENTS:-"1 10 100"}
PIPES=${PIPES:-"1 10 100"}
RUNS=${RUNS:-1}                        # eux : 1 run
TEST_TIME=${TEST_TIME:-60}
MT_THREADS=${MT_THREADS:-14}           # memtier -t 14, comme leur client
ORDER=${ORDER:-paper}                  # paper = comme eux : mode -> charge -> 9 configs ; mix = modes mélangés par charge
DEADLINE=${DEADLINE:-}                 # ex. "2026-11-05 08:45" : aucun nouveau bloc ne démarre après cette heure
GAP=${GAP:-11}                         # pause après chaque config : eux attendent DURATION+10 s puis 1 s
NCORES=4
RPS=${RPS:-e}
STOP_K3S=${STOP_K3S:-1}
OUT=${OUT:-results_paper}
CSV=$OUT/p99.csv
mkdir -p "$OUT/json"
ulimit -n "$(ulimit -Hn)" 2>/dev/null || true
rs() { timeout 120 ssh -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=10 "$SERVER_SSH" "$@"; }

for b in memtier_benchmark python3 shuf; do command -v "$b" >/dev/null || { echo "client : $b manquant" >&2; exit 1; }; done
[ "$(ulimit -n)" -gt 3000 ] || { echo "client : ulimit -n trop bas ($(ulimit -n)) pour 1 400 connexions" >&2; exit 1; }
rs 'command -v memcached >/dev/null && command -v stress-ng >/dev/null && sudo -n true' \
  || { echo "serveur : memcached, stress-ng ou sudo manquant" >&2; exit 1; }

rs "sudo bash -s -- $STOP_K3S $RPS" <<'EOF' | tee "$OUT/meta.txt"
set -e
if [ "$1" = 1 ]; then systemctl stop k3s-agent 2>/dev/null || true
  [ -x /usr/local/bin/k3s-killall.sh ] && /usr/local/bin/k3s-killall.sh >/dev/null 2>&1 || true; fi
for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do echo performance > "$g"; done
pkill -x memcached || true; pkill -x redis-server || true; pkill -x nginx || true; pkill stress-ng || true
echo "$2" > /sys/class/net/eth0/queues/rx-0/rps_cpus
sysctl -qw kernel.sched_llc_use_util_load=1 kernel.sched_llc_trace=0
echo "[serveur] $(uname -r) | governor=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor) | rps=$(cat /sys/class/net/eth0/queues/rx-0/rps_cpus)"
sysctl kernel.sched_llc_cache_miss_cost_cycles kernel.sched_llc_mig_latency_ns
echo "napi_threaded=$(cat /sys/class/net/eth0/threaded 2>/dev/null || echo absent) | throttled=$(vcgencmd get_throttled 2>/dev/null || echo ?)"
for i in $(awk -F: '/eth0/{gsub(/ /,"",$1); print $1}' /proc/interrupts); do echo "irq $i ($(awk -v i="$i:" '$1==i{print $NF}' /proc/interrupts)) -> cpus $(cat /proc/irq/$i/smp_affinity_list)"; done
memcached -V
EOF
memtier_benchmark --version | head -1 | tee -a "$OUT/meta.txt"
echo "client : $(hostname), $(nproc) CPU" | tee -a "$OUT/meta.txt"
echo "aller-retour réseau client -> serveur : $(ping -c 200 -i 0.05 -q "$SERVER_HOST" | tail -1)" | tee -a "$OUT/meta.txt"

cleanup() { rs 'sudo pkill -x memcached; sudo pkill stress-ng; sudo sysctl -qw kernel.sched_llc_vs_sched=0 kernel.sched_llc_vs_sched_enable=1' >/dev/null 2>&1 || true; }
trap cleanup EXIT
trap 'echo "Arrêt demandé." >&2; exit 130' INT TERM

# Serveur pour un (mode, charge) : comme start-kv.sh (stresseurs d'abord, puis memcached, puis pin)
start_server() {  # $1 = mode, $2 = stresseurs sur 14
  rs "sudo bash -s -- $1 $2 $NCORES" <<'EOF'
set -e
mode=$1; s14=$2; ncores=$3
pkill -x memcached || true; pkill stress-ng || true
for k in $(seq 1 50); do pgrep -x memcached >/dev/null || pgrep stress-ng >/dev/null || break; sleep 0.1; done
case "$mode" in
  scam)   sysctl -qw kernel.sched_llc_vs_sched=1 kernel.sched_llc_vs_sched_enable=1 ;;
  scamv3) sysctl -qw kernel.sched_llc_vs_sched=3 kernel.sched_llc_vs_sched_enable=1 ;;
  *)      sysctl -qw kernel.sched_llc_vs_sched=1 kernel.sched_llc_vs_sched_enable=0 ;;   # calcule, ne bloque jamais
esac
# Charge : s14/14 de la capacité des ncores cœurs = F stresseurs pleins + 1 partiel (centièmes de cœur)
t=$(( s14 * ncores * 100 / 14 )); full=$(( t / 100 )); part=$(( t % 100 ))
cpus="0-$((ncores-1))"
if (( full > 0 )); then nohup stress-ng --cpu "$full" --taskset "$cpus" >/dev/null 2>&1 </dev/null & fi
if (( part > 0 )); then nohup stress-ng --cpu 1 --cpu-load "$part" --taskset "$cpus" >/dev/null 2>&1 </dev/null & fi
echo "    charge : $full stresseur(s) plein(s) + partiel $part %" >&2
memcached -d -u nobody -t "$ncores" -c 100000 -p 11211 -l 0.0.0.0 -P /tmp/mc.pid
for k in $(seq 1 30); do [ -s /tmp/mc.pid ] && break; sleep 0.1; done
sleep 1
pid=$(cat /tmp/mc.pid)
if [ "$mode" = pin ]; then
  n=0
  for t in /proc/"$pid"/task/*; do
    case "$(cat "$t/comm")" in mc-worker*) taskset -pc $(( n % ncores )) "${t##*/}" >/dev/null; n=$((n+1));; esac
  done
  [ "$n" -eq "$ncores" ] || { echo "pin : $n mc-worker trouvés au lieu de $ncores" >&2;
    for t in /proc/"$pid"/task/*; do echo "  ${t##*/} $(cat "$t/comm")" >&2; done; exit 1; }
fi
echo "    sysctl vs_sched=$(cat /proc/sys/kernel/sched_llc_vs_sched) enable=$(cat /proc/sys/kernel/sched_llc_vs_sched_enable)" >&2
EOF
}

srv_snap() { rs 'grep "^cpu" /proc/stat; echo "MC $(cut -d" " -f14,15 /proc/$(cat /tmp/mc.pid)/stat 2>/dev/null)"' 2>/dev/null || true; }
srv_cpu() {  # avant/après -> "total,c0..c3,memcached, puis temps réseau (irq+softirq) : total,c0..c3" (en %)
  python3 - "$1" "$2" <<'PY'
import sys
def parse(t):
    c, mc = {}, 0
    for l in t.splitlines():
        f = l.split()
        if not f: continue
        if f[0].startswith("cpu"):
            v = list(map(int, f[1:8])); c[f[0]] = (v[0]+v[1]+v[2]+v[5]+v[6], sum(v), v[5]+v[6])   # occupé, total, irq+softirq
        elif f[0] == "MC" and len(f) == 3: mc = int(f[1]) + int(f[2])
    return c, mc
(a, ma), (b, mb) = parse(sys.argv[1]), parse(sys.argv[2])
if "cpu" not in a or "cpu" not in b: print(",,,,,,,,,,"); sys.exit()
pct = lambda k, i=0: round(100 * (b[k][i]-a[k][i]) / max(1, b[k][1]-a[k][1]), 1)
cores = sorted(k for k in b if k != "cpu")
print(",".join([str(pct("cpu"))] + [str(pct(k)) for k in cores[:4]] +
               [str(round(100 * (mb-ma) / max(1, b["cpu"][1]-a["cpu"][1]), 1))] +
               [str(pct("cpu", 2))] + [str(pct(k, 2)) for k in cores[:4]]))
PY
}
cpu_snap() { awk '/^cpu /{print $2+$3+$4+$7+$8, $2+$3+$4+$5+$6+$7+$8}' /proc/stat; }   # occupé, total
parse_json() {
  python3 - "$1" <<'EOF'
import json, sys
s = json.load(open(sys.argv[1]))["ALL STATS"]; tot = s["Totals"]; g = s.get("Gets", {})
pl = tot.get("Percentile Latencies", {})
def p(pre):
    for k, v in pl.items():
        if k.lower().startswith(pre): return v
    return ""
h, m = g.get("Hits/sec", 0), g.get("Misses/sec", 0)
print(f'{tot.get("Ops/sec","")},{p("p50")},{p("p99.0")},{p("p99.9")},{round(h/(h+m),4) if h+m else ""}')
EOF
}

[ -f "$CSV" ] || echo "run,mode,load14,load_pct,clients,pipeline,mt_threads,conns_total,ops_sec,p50_ms,p99_ms,p999_ms,get_hit_ratio,client_cpu_pct,srv_cpu_pct,srv_cpu0,srv_cpu1,srv_cpu2,srv_cpu3,srv_memcached_pct,srv_net_pct,net_cpu0,net_cpu1,net_cpu2,net_cpu3,throttled,temp_mC,timestamp" > "$CSV"
total=$(( RUNS * $(wc -w <<<"$MODES") * $(wc -w <<<"$LOADS") * $(wc -w <<<"$CLIENTS") * $(wc -w <<<"$PIPES") )); i=0
echo "Points : $total (~$(( total * (TEST_TIME + GAP + 8) / 3600 )) h), ordre : $ORDER"

# Ordre des blocs (mode, charge) : comme eux (tous les blocs d'un mode, puis le mode suivant) ou mélangé
blocks() {
  if [ "$ORDER" = paper ]; then for m in $MODES; do for l in $LOADS; do echo "$m $l"; done; done
  else for l in $LOADS; do for m in $(tr ' ' '\n' <<<"$MODES" | shuf); do echo "$m $l"; done; done; fi
}
for r in $(seq 1 "$RUNS"); do
  while read -r mode load; do
    case $load in 0) pct=0;; 4) pct=28;; 7) pct=50;; 10) pct=71;; 14) pct=100;; *) pct=$(( load * 100 / 14 ));; esac   # étiquettes du papier
    {
      todo=0
      for cl in $CLIENTS; do for p in $PIPES; do
        grep -q "^$r,$mode,$load,$pct,$cl,$p," "$CSV" || todo=1; done; done
      [ "$todo" = 1 ] || { i=$(( i + $(wc -w <<<"$CLIENTS") * $(wc -w <<<"$PIPES") )); continue; }
      if [ -n "$DEADLINE" ] && [ "$(date +%s)" -ge "$(date -d "$DEADLINE" +%s)" ]; then
        echo "Heure limite ($DEADLINE) atteinte : arrêt propre avant le bloc run=$r mode=$mode charge=$load"; exit 0
      fi
      echo "== run=$r charge=$load/14 ($pct %) mode=$mode"
      if ! start_server "$mode" "$load"; then echo "  ERREUR : serveur, bloc ignoré" >&2; continue; fi
      sleep 5                                   # warmup=5 comme leur run_all
      for cl in $CLIENTS; do
        for p in $PIPES; do
          i=$((i+1))
          grep -q "^$r,$mode,$load,$pct,$cl,$p," "$CSV" && continue
          json="$OUT/json/r${r}_${mode}_l${load}_c${cl}_p${p}.json"; rm -f "$json"
          s0=$(srv_snap); read -r b0 t0 < <(cpu_snap)
          timeout $((TEST_TIME + 90)) memtier_benchmark -h "$SERVER_HOST" -p $PORT -P memcache_binary \
            -t "$MT_THREADS" -c "$cl" --pipeline="$p" --data-size=200 --key-pattern=Z:Z \
            --key-minimum=1 --key-maximum=100000 --test-time="$TEST_TIME" -x 1 \
            --print-percentiles=50,99,99.9 --json-out-file="$json" --hide-histogram >/dev/null 2>&1 || true
          read -r b1 t1 < <(cpu_snap); s1=$(srv_snap)
          scpu=$(srv_cpu "$s0" "$s1")
          ccpu=$(( (b1 - b0) * 100 / (t1 - t0 > 0 ? t1 - t0 : 1) ))
          if [ ! -s "$json" ]; then echo "  [$i/$total] ERREUR : pas de JSON (c=$cl p=$p)" >&2; continue; fi
          stats=$(parse_json "$json")
          thr=$(rs 'sudo vcgencmd get_throttled 2>/dev/null | cut -d= -f2' || echo NA)
          tmp=$(rs 'cat /sys/class/thermal/thermal_zone0/temp' || echo NA)
          echo "$r,$mode,$load,$pct,$cl,$p,$MT_THREADS,$(( MT_THREADS * cl )),$stats,$ccpu,$scpu,$thr,$tmp,$(date -Iseconds)" >> "$CSV"
          echo "  [$i/$total] c=$cl p=$p -> $stats | CPU client ${ccpu} % | CPU worker4 (total,c0..c3,memcached | réseau total,c0..c3) ${scpu} %"
          [ "$ccpu" -lt 90 ] || echo "  ATTENTION : client à ${ccpu} % de CPU, il peut être la limite" >&2
          sleep "$GAP"
        done
      done
    } </dev/null
  done < <(blocks)
done
echo "Terminé : $CSV"
