#!/usr/bin/env bash
# trace_diag.sh - Capture les décisions SCAM (trace noyau) sur deux points :
#   - "bad"  : 75 % de charge, 100 clients, pipeline 1 (SCAM perd contre pin)
#   - "good" : 25 % de charge, 100 clients, pipeline 1 (SCAM suit le meilleur)
# Lancé depuis worker3. Ne touche pas aux constantes de SCAM.
# Sorties : diag/trace_bad.txt, diag/trace_good.txt, diag/p99_<nom>.json
set -euo pipefail

SERVER_SSH=${SERVER_SSH:-user@SERVER_IP}
SERVER_HOST=${SERVER_HOST:-SERVER_IP}
PORT=11211
TEST_TIME=${TEST_TIME:-10}   # court : la trace grossit vite (~5 000 décisions/s)
OUT=diag
mkdir -p "$OUT"
rs() { ssh -o BatchMode=yes "$SERVER_SSH" "$@"; }

cleanup() {
  rs 'sudo sh -c "echo 0 > /proc/sys/kernel/sched_llc_trace; echo 0 > /proc/sys/kernel/sched_llc_vs_sched"; sudo pkill -x memcached; pkill stress-ng' >/dev/null 2>&1 || true
}
trap cleanup EXIT INT TERM

run_point() {  # $1 = nom, $2 = nombre de stresseurs
  local name=$1 ns=$2
  echo "== $name : $ns stresseurs, 100 clients, pipeline 1, SCAM actif =="
  # Memcached sans pin, SCAM activé
  rs "sudo bash -s" <<'EOF'
set -e
pkill -x memcached || true; sleep 0.5
echo 1 > /proc/sys/kernel/sched_llc_vs_sched
rm -f /tmp/mc.pid
memcached -d -u nobody -t 3 -m 1024 -c 4096 -p 11211 -l 0.0.0.0 -P /tmp/mc.pid
sleep 1
echo 65536 > /sys/kernel/tracing/buffer_size_kb
EOF
  # Remplissage (100 000 clés de 200 B)
  memtier_benchmark -s "$SERVER_HOST" -p $PORT -P memcache_text --ratio=1:0 \
    --key-pattern=P:P --key-minimum=1 --key-maximum=100000 --data-size=200 \
    --requests=allkeys -t 1 -c 1 --pipeline=50 --hide-histogram >/dev/null 2>&1 || true
  # Charge de fond
  [ "$ns" -gt 0 ] && rs "nohup stress-ng --cpu $ns >/dev/null 2>&1 </dev/null &" && sleep 2
  # Trace allumée seulement pendant la mesure
  rs 'sudo sh -c "echo > /sys/kernel/tracing/trace; echo 1 > /proc/sys/kernel/sched_llc_trace"'
  memtier_benchmark -s "$SERVER_HOST" -p $PORT -P memcache_text --ratio=1:9 \
    --key-pattern=R:R --key-minimum=1 --key-maximum=111111 --data-size=200 \
    -t 4 -c 25 --pipeline=1 --test-time="$TEST_TIME" --print-percentiles=50,99,99.9 \
    --json-out-file="$OUT/p99_$name.json" --hide-histogram >/dev/null 2>&1 || true
  rs 'sudo sh -c "echo 0 > /proc/sys/kernel/sched_llc_trace"'
  rs 'pkill stress-ng || true'
  # Récupération de la trace (lignes SCAM uniquement)
  rs 'sudo grep "LLC vs Sched" /sys/kernel/tracing/trace' > "$OUT/trace_$name.txt" || true
  rs 'sudo grep -c "LOST" /sys/kernel/tracing/trace || true' | sed "s/^/  lignes LOST (tampon plein) : /"
  echo "  décisions capturées : $(wc -l < "$OUT/trace_$name.txt")"
  sleep 2
}

run_point bad 3
run_point good 1
echo "Terminé. Analyse : python3 parse_trace.py diag/trace_bad.txt diag/trace_good.txt"
