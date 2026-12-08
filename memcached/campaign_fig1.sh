#!/usr/bin/env bash
set -euo pipefail


SERVER_SSH=${SERVER_SSH:-user@SERVER_IP}   
SERVER_HOST=${SERVER_HOST:-SERVER_IP}          # adresse utilisée par memtier
PORT=${PORT:-11211}
MODES=${MODES:-"nopin pin"}
LOADS=${LOADS:-"0 25 50 75 100"}       # % Load -> 0..4 stresseurs (4 cœurs)
CLIENTS=${CLIENTS:-"1 10 100"}
PIPES=${PIPES:-"1 10 100"}
RUNS=${RUNS:-10}
TEST_TIME=${TEST_TIME:-30}             # secondes de mesure par point
STOP_K3S=${STOP_K3S:-1}                # 1 = arrêter k3s-agent/containerd sur le serveur
NCORES=4
MC_THREADS=3                           # 3 workers + thread principal = 4 cœurs en mode pin
KEYS=100000                            # 100 000 clés de 200 B (comme le papier)
KMAX=111111                            # GET uniformes sur 1..111111 -> ~90 % de hits au départ
OUT=${OUT:-results_fig1}
CSV=$OUT/p99.csv

mkdir -p "$OUT/json"
rs() { ssh -o BatchMode=yes "$SERVER_SSH" "$@"; }

# ---------- Vérifications ----------
for b in memtier_benchmark python3 shuf; do
  command -v "$b" >/dev/null || { echo "client : $b manquant" >&2; exit 1; }
done
rs 'for b in memcached stress-ng taskset; do command -v $b >/dev/null || { echo "serveur : $b manquant" >&2; exit 1; }; done; sudo -n true' \
  || { echo "serveur : outil manquant ou sudo sans mot de passe indisponible" >&2; exit 1; }

# ---------- Préparation du serveur (une fois) ----------
rs "sudo bash -s -- $STOP_K3S" <<'EOF'
set -e
if [ "$1" = 1 ]; then
  systemctl stop k3s-agent 2>/dev/null || true
  if [ -x /usr/local/bin/k3s-killall.sh ]; then /usr/local/bin/k3s-killall.sh >/dev/null 2>&1 || true; fi
fi
for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do echo performance > "$g"; done
pkill -x memcached || true
pkill stress-ng || true
sysctl -qw kernel.sched_llc_vs_sched=0
echo "[serveur] $(uname -r) | governor=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor)"
sysctl kernel.sched_llc_cache_miss_cost_cycles kernel.sched_llc_mig_latency_ns kernel.sched_llc_vs_sched
EOF

cleanup() {
  rs 'sudo pkill -x memcached; pkill stress-ng; sudo sysctl -qw kernel.sched_llc_vs_sched=0' >/dev/null 2>&1 || true
}
trap cleanup EXIT INT TERM

# ---------- Fonctions ----------
start_mc() {  # $1 = mode
  rs "sudo bash -s -- $1 $PORT $MC_THREADS" <<'EOF'
set -e
mode=$1; port=$2; nthr=$3
pkill -x memcached || true; sleep 0.5
if [ "$mode" = scam ]; then sysctl -qw kernel.sched_llc_vs_sched=1; else sysctl -qw kernel.sched_llc_vs_sched=0; fi
rm -f /tmp/mc.pid
memcached -d -u nobody -t "$nthr" -m 1024 -c 4096 -p "$port" -l 0.0.0.0 -P /tmp/mc.pid
sleep 1
pid=$(cat /tmp/mc.pid)
if [ "$mode" = pin ]; then
  taskset -pc 0 "$pid" >/dev/null            # thread principal (orchestrateur) -> cœur 0
  c=1
  for t in /proc/"$pid"/task/*; do
    tid=${t##*/}
    case "$(cat "$t/comm")" in
      *worker*) taskset -pc "$c" "$tid" >/dev/null; c=$((c+1)) ;;  # workers -> cœurs 1..3
    esac
  done
  if [ "$c" -ne $((nthr+1)) ]; then
    echo "pin : $((c-1)) threads worker trouvés au lieu de $nthr" >&2
    for t in /proc/"$pid"/task/*; do echo "  ${t##*/} $(cat "$t/comm")" >&2; done
    exit 1
  fi
fi
EOF
}

start_stress() {  # $1 = nombre de stresseurs
  [ "$1" -gt 0 ] || return 0
  rs "nohup stress-ng --cpu $1 >/dev/null 2>&1 </dev/null &"
  sleep 2
}
stop_stress() { rs 'pkill stress-ng || true'; sleep 1; }

populate() {
  memtier_benchmark -s "$SERVER_HOST" -p "$PORT" -P memcache_text \
    --ratio=1:0 --key-pattern=P:P --key-minimum=1 --key-maximum=$KEYS \
    --data-size=200 --requests=allkeys -t 1 -c 1 --pipeline=50 \
    --hide-histogram >/dev/null 2>&1 || true
}

split_clients() {  # C clients -> "threads clients_par_thread"
  local c=$1 t
  for t in 4 2 1; do
    if (( c >= t && c % t == 0 )); then echo "$t $((c/t))"; return; fi
  done
}

parse_json() {  # -> ops,p50,p99,p999,hit_ratio
  python3 - "$1" <<'EOF'
import json, sys
s = json.load(open(sys.argv[1]))["ALL STATS"]
tot, gets = s["Totals"], s.get("Gets", {})
pl = tot.get("Percentile Latencies", {})
def p(prefixes):
    for pre in prefixes:
        for k, v in pl.items():
            if k.lower().startswith(pre):
                return v
    return ""
h, m = gets.get("Hits/sec", 0), gets.get("Misses/sec", 0)
hr = round(h / (h + m), 4) if (h + m) else ""
print(f'{tot.get("Ops/sec","")},{p(["p50"])},{p(["p99.0"])},{p(["p99.9"])},{hr}')
EOF
}

# ---------- Campagne ----------
[ -f "$CSV" ] || echo "run,mode,load_pct,stressors,clients,pipeline,threads,conns_per_thread,ops_sec,p50_ms,p99_ms,p999_ms,get_hit_ratio,throttled,temp_mC,timestamp" > "$CSV"

n_modes=$(wc -w <<<"$MODES"); n_loads=$(wc -w <<<"$LOADS")
n_cl=$(wc -w <<<"$CLIENTS");  n_p=$(wc -w <<<"$PIPES")
total=$((RUNS * n_loads * n_cl * n_p * n_modes)); i=0
echo "Points de mesure : $total (~$(( total * (TEST_TIME + 15) / 3600 )) h)"

# Ordre : run -> point -> modes mélangés, pour que la dérive (température, réseau)
# touche tous les modes de la même façon.
for r in $(seq 1 "$RUNS"); do
  for load in $LOADS; do
    ns=$(( load * NCORES / 100 ))
    for cl in $CLIENTS; do
      read -r th cpt <<<"$(split_clients "$cl")"
      for p in $PIPES; do
        for mode in $(tr ' ' '\n' <<<"$MODES" | shuf); do
          i=$((i+1))
          key="$r,$mode,$load,"
          if grep -q "^$key$ns,$cl,$p," "$CSV"; then continue; fi
          echo "[$i/$total] run=$r mode=$mode load=$load% ($ns stress) clients=$cl pipe=$p"

          start_mc "$mode"
          populate
          start_stress "$ns"

          json="$OUT/json/r${r}_${mode}_l${load}_c${cl}_p${p}.json"
          memtier_benchmark -s "$SERVER_HOST" -p "$PORT" -P memcache_text \
            --ratio=1:9 --key-pattern=R:R --key-minimum=1 --key-maximum=$KMAX \
            --data-size=200 -t "$th" -c "$cpt" --pipeline="$p" \
            --test-time="$TEST_TIME" --print-percentiles=50,99,99.9 \
            --json-out-file="$json" --hide-histogram >/dev/null 2>&1 || true

          stop_stress
          if [ ! -s "$json" ]; then echo "  ERREUR : pas de JSON memtier, point ignoré" >&2; continue; fi
          stats=$(parse_json "$json")
          thr=$(rs 'sudo vcgencmd get_throttled 2>/dev/null | cut -d= -f2' || echo NA)
          tmp=$(rs 'cat /sys/class/thermal/thermal_zone0/temp' || echo NA)
          echo "$r,$mode,$load,$ns,$cl,$p,$th,$cpt,$stats,$thr,$tmp,$(date -Iseconds)" >> "$CSV"
          [ "$thr" = "0x0" ] || echo "  ATTENTION throttling=$thr" >&2
        done
      done
    done
  done
done
echo "Terminé : $CSV"
echo "Pour relancer k3s sur le serveur : ssh $SERVER_SSH sudo systemctl start k3s-agent"
