#!/usr/bin/env bash
# place_diag.sh - Diagnostic de placement sur le point bimodal : 75 % de charge, 10 clients, pipeline 100.
# Lancé depuis worker3. 10 runs mélangés : 6 scamv2, 2 nopin, 2 pin (~8 minutes).
# Pendant chaque mesure, relève chaque seconde, pour chaque thread Memcached et chaque stress-ng :
#   le cœur où il tourne (psr), son nombre de migrations, son temps d'attente en file (schedstat).
# Sorties : diag_place/p99_<n>_<mode>.json et diag_place/place_<n>_<mode>.csv
# Analyse : python3 parse_place.py diag_place
set -euo pipefail

SERVER_SSH=${SERVER_SSH:-user@SERVER_IP}
SERVER_HOST=${SERVER_HOST:-SERVER_IP}
PORT=11211
NSTRESS=3          # 75 % de 4 cœurs
TEST_TIME=30
ORDER=${ORDER:-"scamv2 nopin scamv2 pin scamv2 scamv2 nopin scamv2 pin scamv2"}
OUT=${OUT:-diag_place}
mkdir -p "$OUT"
rs() { ssh -o BatchMode=yes "$SERVER_SSH" "$@"; }

cleanup() {
  rs 'sudo pkill -x memcached; pkill stress-ng; sudo sysctl -qw kernel.sched_llc_vs_sched=0; sudo sysctl -qw kernel.sched_llc_use_util_load=1' >/dev/null 2>&1 || true
}
trap cleanup EXIT INT TERM

# Gouverneur et état propre (même préparation que la campagne)
rs 'sudo bash -s' <<'EOF'
for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do echo performance > "$g"; done
pkill -x memcached || true; pkill stress-ng || true
sysctl -qw kernel.sched_llc_vs_sched=0; sysctl -qw kernel.sched_llc_use_util_load=1
echo "[serveur] $(uname -r) | governor=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor)"
EOF

# Échantillonneur exécuté sur worker4 : une ligne par thread et par seconde
SAMPLER='
pid=$(cat /tmp/mc.pid); T=$1
for i in $(seq 1 "$T"); do
  for t in /proc/$pid/task/*; do
    tid=${t##*/}; comm=$(cat $t/comm 2>/dev/null) || continue
    psr=$(ps -o psr= -L -p $pid | sed -n "$(ls /proc/$pid/task | grep -n "^$tid$" | cut -d: -f1)p" | tr -d " ")
    mig=$(awk "/nr_migrations/{print \$NF}" $t/sched 2>/dev/null)
    wait=$(awk "{print \$2}" $t/schedstat 2>/dev/null)
    echo "$i,mc,$comm,$tid,$psr,$mig,$wait"
  done
  ps -e -L -o tid=,psr=,comm= | awk -v i=$i "\$3 ~ /^stress-ng/ {print i\",stress,\"\$3\",\"\$1\",\"\$2\",,\"}"
  sleep 1
done'

start_mc() {  # $1 = mode
  rs "sudo bash -s -- $1 $PORT" <<'EOF'
set -e
mode=$1; port=$2
pkill -x memcached || true; sleep 0.5
case "$mode" in
  scamv2) sysctl -qw kernel.sched_llc_vs_sched=2; sysctl -qw kernel.sched_llc_use_util_load=1 ;;
  *)      sysctl -qw kernel.sched_llc_vs_sched=0; sysctl -qw kernel.sched_llc_use_util_load=1 ;;
esac
rm -f /tmp/mc.pid
memcached -d -u nobody -t 3 -m 1024 -c 4096 -p "$port" -l 0.0.0.0 -P /tmp/mc.pid
sleep 1
pid=$(cat /tmp/mc.pid)
if [ "$mode" = pin ]; then
  taskset -pc 0 "$pid" >/dev/null
  c=1
  for t in /proc/"$pid"/task/*; do
    case "$(cat "$t/comm")" in *worker*) taskset -pc "$c" "${t##*/}" >/dev/null; c=$((c+1)) ;; esac
  done
fi
EOF
}

n=0
for mode in $ORDER; do
  n=$((n+1))
  echo "[$n] mode=$mode"
  start_mc "$mode"
  memtier_benchmark -s "$SERVER_HOST" -p $PORT -P memcache_text --ratio=1:0 \
    --key-pattern=P:P --key-minimum=1 --key-maximum=100000 --data-size=200 \
    --requests=allkeys -t 1 -c 1 --pipeline=50 --hide-histogram >/dev/null 2>&1 || true
  rs "nohup stress-ng --cpu $NSTRESS >/dev/null 2>&1 </dev/null &"; sleep 2

  # Échantillonneur en arrière-plan pendant la mesure
  rs "sudo bash -c '$SAMPLER' -- $TEST_TIME" > "$OUT/place_${n}_${mode}.csv" 2>/dev/null &
  spid=$!
  memtier_benchmark -s "$SERVER_HOST" -p $PORT -P memcache_text --ratio=1:9 \
    --key-pattern=R:R --key-minimum=1 --key-maximum=111111 --data-size=200 \
    -t 2 -c 5 --pipeline=100 --test-time="$TEST_TIME" --print-percentiles=50,99,99.9 \
    --json-out-file="$OUT/p99_${n}_${mode}.json" --hide-histogram >/dev/null 2>&1 || true
  wait $spid || true
  rs 'pkill stress-ng || true'; sleep 1
  python3 -c "import json;print('    p99 =',json.load(open('$OUT/p99_${n}_${mode}.json'))['ALL STATS']['Totals']['Percentile Latencies']['p99.00'],'ms')" || true
done
echo "Terminé. Analyse : python3 parse_place.py $OUT"
