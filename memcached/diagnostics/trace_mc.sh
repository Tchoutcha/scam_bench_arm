#!/usr/bin/env bash
# trace_mc.sh - Trace des décisions SCAM pendant Memcached, sur un point de la grille.
# Lancé depuis worker3, quand AUCUNE campagne ne tourne.
# Paramètres : SCAM=3 (v3) ou 1 (d'origine) ; LOAD=71 (charge de fond, % des 4 cœurs) ;
#              CLIENTS=100 ; PIPE=1 ; TEST_TIME=10 (court : la trace grossit vite).
# Sortie : diag_mc/trace_v<SCAM>_l<LOAD>_c<CLIENTS>_p<PIPE>.txt + le JSON memtier.
# Analyse : bash blocage_scam.sh diag_mc/trace_*.txt
set -euo pipefail
SERVER_SSH=${SERVER_SSH:-user@SERVER_IP}
SERVER_HOST=${SERVER_HOST:-SERVER_IP}
SCAM=${SCAM:-3}; LOAD=${LOAD:-71}; CLIENTS=${CLIENTS:-100}; PIPE=${PIPE:-1}; TEST_TIME=${TEST_TIME:-10}
OUT=diag_mc; mkdir -p "$OUT"
tag="v${SCAM}_l${LOAD}_c${CLIENTS}_p${PIPE}"
rs() { timeout 120 ssh -o BatchMode=yes "$SERVER_SSH" "$@"; }

cleanup() { rs 'sudo sh -c "echo 0 > /proc/sys/kernel/sched_llc_trace"; sudo sysctl -qw kernel.sched_llc_vs_sched=0; sudo pkill -x memcached; pkill stress-ng' >/dev/null 2>&1 || true; }
trap cleanup EXIT
trap 'echo "Arrêt demandé." >&2; exit 130' INT TERM

pgrep -f campaign_ >/dev/null && { echo "Une campagne tourne encore : attends qu'elle finisse." >&2; exit 1; }

# Load : x % des 4 cœurs = F stresseurs pleins + 1 partiel
t=$(( LOAD * 4 )); full=$(( t / 100 )); part=$(( t % 100 ))
case $CLIENTS in 1) th=1; cpt=1;; 10) th=2; cpt=5;; 100) th=4; cpt=25;; *) echo "CLIENTS = 1, 10 ou 100" >&2; exit 1;; esac

echo "== Memcached, SCAM=$SCAM, charge $LOAD % ($full plein(s) + $part %), $CLIENTS clients, pipeline $PIPE"
rs "sudo bash -s -- $SCAM" <<'EOF'
set -e
for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do echo performance > "$g"; done
pkill -x memcached || true; sleep 0.5
sysctl -qw kernel.sched_llc_vs_sched="$1" kernel.sched_llc_use_util_load=1
rm -f /tmp/mc.pid
memcached -d -u nobody -t 3 -m 1024 -c 4096 -p 11211 -l 0.0.0.0 -P /tmp/mc.pid
sleep 1
echo 65536 > /sys/kernel/tracing/buffer_size_kb
EOF
memtier_benchmark -s "$SERVER_HOST" -p 11211 -P memcache_text --ratio=1:0 --key-pattern=P:P \
  --key-minimum=1 --key-maximum=100000 --data-size=200 --requests=allkeys -t 1 -c 1 --pipeline=50 \
  --hide-histogram >/dev/null 2>&1 || true
(( full > 0 )) && rs "nohup stress-ng --cpu $full >/dev/null 2>&1 </dev/null &"
(( part > 0 )) && rs "nohup stress-ng --cpu 1 --cpu-load $part >/dev/null 2>&1 </dev/null &"
sleep 2
rs 'sudo sh -c "echo > /sys/kernel/tracing/trace; echo 1 > /proc/sys/kernel/sched_llc_trace"'
memtier_benchmark -s "$SERVER_HOST" -p 11211 -P memcache_text --ratio=1:9 --key-pattern=R:R \
  --key-minimum=1 --key-maximum=111111 --data-size=200 -t $th -c $cpt --pipeline=$PIPE \
  --test-time=$TEST_TIME --print-percentiles=50,99,99.9 --json-out-file="$OUT/p99_$tag.json" \
  --hide-histogram >/dev/null 2>&1 || true
rs 'sudo sh -c "echo 0 > /proc/sys/kernel/sched_llc_trace"'
rs 'sudo grep "LLC vs Sched" /sys/kernel/tracing/trace' > "$OUT/trace_$tag.txt" || true
echo "décisions capturées : $(wc -l < "$OUT/trace_$tag.txt")"
python3 -c "import json;print('p99 =',json.load(open('$OUT/p99_$tag.json'))['ALL STATS']['Totals']['Percentile Latencies']['p99.00'],'ms')" || true
echo "Analyse : bash blocage_scam.sh $OUT/trace_$tag.txt"
