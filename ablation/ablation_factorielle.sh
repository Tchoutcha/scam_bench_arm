#!/bin/bash
set -e
[ "$(id -u)" = 0 ] || { echo "Lancer avec sudo"; exit 1; }
RUNS=${RUNS:-10}
GAPBS=${GAPBS:-/home/${SUDO_USER:-worker4}/gapbs}; BFS=$GAPBS/bfs
CYC=61
COLD=189200; OVH=4418
WORKLOAD=${WORKLOAD:-bfs}                               # bfs (GAPBS) ou hitm (microbenchmark de partage, ~/ohitm/hitm)
HITM=${HITM:-/home/${SUDO_USER:-worker4}/ohitm/hitm}
if [ "$WORKLOAD" = hitm ]; then
  CONFIGS=("0 4 2 5" "1000 4 2 5" "10000 4 2 5")        # travail, threads, stresseurs, durée (s) : partage fort / moyen / faible
  [ -n "$CONFIGS_TEST" ] && CONFIGS=("0 4 2 3")
else
  CONFIGS=("14 8 0 8000" "14 4 3 8000" "18 8 2 500")    # kron, fils, stresseurs, essais (comme l'ablation)
  [ -n "$CONFIGS_TEST" ] && CONFIGS=("14 8 0 2000")
fi
# Configurations choisies à la main : CONFIGS_LISTE="14 4 0 8000;14 4 1 8000" (séparées par des ;)
if [ -n "$CONFIGS_LISTE" ]; then IFS=';' read -r -a CONFIGS <<< "$CONFIGS_LISTE"; fi
PAUSE_MIN=${PAUSE_MIN:-20}; TEMP_CIBLE=58; PAUSE_MAX=${PAUSE_MAX:-240}
TR=/sys/kernel/tracing
if [ "$WORKLOAD" = hitm ]; then [ -x "$HITM" ] || { echo "$HITM introuvable (bash ~/installer_hitm.sh puis gcc)"; exit 1; }
else [ -x "$BFS" ] || { echo "$BFS introuvable"; exit 1; }
  for c in "${CONFIGS[@]}"; do read -r g _ _ _ <<< "$c"; [ -f "$GAPBS/kron$g.sg" ] || { echo "$GAPBS/kron$g.sg introuvable"; exit 1; }; done; fi
pgrep -af "stress-ng|bfs|lancer_|campagne|ablation|oracle_|run_sharing" | grep -v -e pgrep -e ablation_factorielle && { echo "Une autre campagne tourne : arrêt"; exit 1; } || true
systemctl stop k3s-agent docker containerd 2>/dev/null || true

OUT=/home/${SUDO_USER:-worker4}/ablfact_${WORKLOAD}_$(date +%Y%m%d_%H%M); mkdir -p "$OUT"
P=(kernel.sched_llc_vs_sched kernel.sched_llc_vs_sched_enable kernel.sched_llc_cache_miss_cost_cycles kernel.sched_llc_mig_latency_ns
   kernel.sched_llc_use_util_load kernel.sched_llc_refus_jiffies kernel.sched_llc_refus_max kernel.sched_llc_trace)
for p in "${P[@]}"; do echo "$p=$(sysctl -n "$p")"; done > "$OUT/sysctl_initial.txt"
for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do echo "$g $(cat "$g")"; done > "$OUT/governors_initial.txt"
HORL=$(sed 's/.*\[\(.*\)\].*/\1/' $TR/trace_clock); EVMIG=$(cat $TR/events/sched/sched_migrate_task/enable)
STRESS_PID=""
restaurer() {
  [ -n "$STRESS_PID" ] && kill "$STRESS_PID" 2>/dev/null || true; pkill -x stress-ng 2>/dev/null || true
  echo 0 > $TR/tracing_on 2>/dev/null || true; echo "$EVMIG" > $TR/events/sched/sched_migrate_task/enable 2>/dev/null || true
  echo "$HORL" > $TR/trace_clock 2>/dev/null || true
  while IFS= read -r l; do sysctl -qw "$l" 2>/dev/null || true; done < "$OUT/sysctl_initial.txt"
  while read -r g v; do echo "$v" > "$g" 2>/dev/null || true; done < "$OUT/governors_initial.txt"
  chown -R "${SUDO_USER:-worker4}": "$OUT"
  echo "État initial restauré. Services : sudo systemctl start containerd docker k3s-agent"; }
trap restaurer EXIT INT TERM
for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do echo performance > "$g"; done

declare -A MIG CY
# variantes factorielles : nom = E<k>, k = 4*A + 2*B + C ... écrit explicitement pour la lisibilité
MIG[E0]=0;                 CY[E0]=0
MIG[E1]=$COLD;             CY[E1]=0
MIG[E2]=$OVH;              CY[E2]=0
MIG[E3]=0;                 CY[E3]=$CYC
MIG[E4]=$((COLD + OVH));   CY[E4]=0
MIG[E5]=$COLD;             CY[E5]=$CYC
MIG[E6]=$OVH;              CY[E6]=$CYC
MIG[E7]=$((COLD + OVH));   CY[E7]=$CYC
for m in 60000 120000 250000; do MIG[S${m}_0]=$m; CY[S${m}_0]=0; MIG[S${m}_61]=$m; CY[S${m}_61]=$CYC; done
variante() {   # nom -> paramètres SCAM
  if [ "$1" = linux ]; then
    sysctl -qw kernel.sched_llc_vs_sched=1 kernel.sched_llc_vs_sched_enable=0 kernel.sched_llc_mig_latency_ns=$((COLD + OVH)) \
               kernel.sched_llc_cache_miss_cost_cycles=$CYC
  else
    sysctl -qw kernel.sched_llc_vs_sched=1 kernel.sched_llc_vs_sched_enable=1 kernel.sched_llc_mig_latency_ns=${MIG[$1]} \
               kernel.sched_llc_cache_miss_cost_cycles=${CY[$1]}
  fi
  sysctl -qw kernel.sched_llc_use_util_load=1 kernel.sched_llc_refus_jiffies=0 kernel.sched_llc_refus_max=0
}
VARS=(linux E0 E1 E2 E3 E4 E5 E6 E7 S60000_0 S60000_61 S120000_0 S120000_61 S250000_0 S250000_61)
[ -n "$VARIANTES" ] && read -r -a VARS <<< "$VARIANTES"     # pour un test : VARIANTES="linux E0 E7"
temperature() { vcgencmd measure_temp | grep -o "[0-9.]*"; }
pause() { sleep $PAUSE_MIN; local t=$PAUSE_MIN
  while [ $t -lt $PAUSE_MAX ] && awk -v x="$(temperature)" -v c=$TEMP_CIBLE 'BEGIN{exit !(x > c)}'; do sleep 10; t=$((t + 10)); done; }
HZ=$(getconf CLK_TCK)
ticks_stress() { local s=0; for p in $(pgrep -f '^stress-ng'); do   # parent ET workers (stress-ng-cpu)
  for t in /proc/$p/task/*/stat; do s=$((s + $(awk '{print $14 + $15}' "$t" 2>/dev/null || echo 0))); done; done; echo $s; }

une_execution() {   # $1 variante, $2 run, $3 kron, $4 fils, $5 stresseurs, $6 essais, $7 trace(0/1) -> ligne CSV
  local v=$1 r=$2 g=$3 t=$4 s=$5 n=$6 tr=$7 log
  while pgrep -x "stress-ng|bfs" >/dev/null; do sleep 1; done
  STRESS_PID=""
  if [ "$s" -gt 0 ]; then stress-ng --cpu "$s" --quiet & STRESS_PID=$!; sleep 2; fi
  if [ "$tr" = 1 ]; then
    echo 0 > $TR/tracing_on; echo > $TR/trace; echo 65536 > $TR/buffer_size_kb
    echo 1 > $TR/events/sched/sched_migrate_task/enable; sysctl -qw kernel.sched_llc_trace=1; echo 1 > $TR/tracing_on
  fi
  T0=$(temperature); k1=$(ticks_stress); d1=$(date +%s.%N)
  log="$OUT/${v}_r${r}_kron${g}_t${t}_s${s}_trace${tr}.txt"
  if [ "$WORKLOAD" = hitm ]; then "$HITM" "$t" "$g" "$n" > "$log" 2>&1 & BPID=$!
  else OMP_NUM_THREADS=$t OMP_WAIT_POLICY=passive "$BFS" -f "$GAPBS/kron$g.sg" -n "$n" > "$log" 2>&1 & BPID=$!; fi
  TIDS=" "
  while kill -0 "$BPID" 2>/dev/null; do     # identifiants des threads de bfs (pour filtrer la trace)
    for x in /proc/$BPID/task/*; do x=${x##*/}; case "$TIDS" in *" $x "*) ;; *) TIDS="$TIDS$x ";; esac; done 2>/dev/null
    sleep 0.05; done
  wait "$BPID" || true
  d2=$(date +%s.%N); k2=$(ticks_stress)
  sok=1; [ -n "$STRESS_PID" ] && ! kill -0 "$STRESS_PID" 2>/dev/null && sok=0   # stresseurs morts pendant le run : run écarté
  if [ "$tr" = 1 ]; then
    echo 0 > $TR/tracing_on; sysctl -qw kernel.sched_llc_trace=0; echo 0 > $TR/events/sched/sched_migrate_task/enable
    lost=$(grep -o "overrun: [0-9]*" $TR/per_cpu/cpu*/stats 2>/dev/null | awk '{s+=$2} END{print s+0}')
    awk -v v="$v" -v g="$g" -v t="$t" -v s="$s" -v lost="$lost" -v tids="$TIDS" '
      function champ(nom,   x) { x = ""; if (match($0, nom "=-?[0-9]+")) x = substr($0, RSTART + length(nom) + 1, RLENGTH - length(nom) - 1); return x }
      BEGIN { n = split(tids, q, " "); for (i = 1; i <= n; i++) T[q[i]] = 1 }
      /LLC vs Sched/ { if (match($0, /pid=[0-9]+/) && (substr($0, RSTART + 4, RLENGTH - 4) in T)) {
                          if ($0 ~ /block_migration=1/) ref++; else aut++
                          nd++; xh += champ("xhitm"); cc += champ("cache_cost"); ml += champ("mig_lat_load"); im += champ("imbalance")
                          if (champ("cache_cost") + 0 > 0) ccpos++ } }
      /sched_migrate_task:/ { if (match($0, / pid=[0-9]+/) && (substr($0, RSTART + 5, RLENGTH - 5) in T)) mig++ }
      END { d = (nd > 0 ? nd : 1)
            printf "%s,%s,%s,%s,%d,%d,%d,%.1f,%.2f,%.1f,%.1f,%.3f,%s\n", v, g, t, s, ref, aut, mig, xh / d, cc / d, ml / d, im / d, ccpos / d, lost }' $TR/trace >> "$OUT/decisions.csv"
  fi
  if [ -n "$STRESS_PID" ]; then kill "$STRESS_PID" 2>/dev/null || true; wait "$STRESS_PID" 2>/dev/null || true; STRESS_PID=""; fi
  pkill -f '^stress-ng' 2>/dev/null || true
  if [ "$WORKLOAD" = hitm ]; then avg=$(awk -F, 'NF >= 4 && $4 > 0 {printf "%.6e", 1 / $4}' "$log")   # temps par opération (s)
  else avg=$(awk '/Average Time/ {print $3}' "$log"); fi
  part=$(awk -v a="$k1" -v b="$k2" -v d1="$d1" -v d2="$d2" -v hz="$HZ" -v s="$s" 'BEGIN{ if (s == 0) print "NA"; else printf "%.1f", 100 * (b - a) / hz / (d2 - d1) }')
  [ "$tr" = 0 ] && echo "$v,$r,$g,$t,$s,$n,$avg,$part,$T0,$(temperature),$(vcgencmd get_throttled | cut -d= -f2),$sok" >> "$OUT/temps.csv"
  echo "$(date +%H:%M:%S) $v r$r kron$g t$t s$s trace=$tr : $avg s ; CPU des stresseurs $part %$([ "$sok" = 0 ] && echo ' ; STRESSEURS MORTS : run écarté')"
  pause
}

echo "variante,run,kron,fils,stresseurs,essais,temps_moyen_s,cpu_stresseurs_pct,temp_debut_C,temp_fin_C,throttled,stress_ok" > "$OUT/temps.csv"
echo "variante,kron,fils,stresseurs,decisions_refus,decisions_autorisees,migrations_bfs,xhitm_moyen,cache_cost_moyen,mig_lat_load_moyen,desequilibre_moyen,part_cache_cost_non_nul,evenements_perdus" > "$OUT/decisions.csv"
{ echo "WORKLOAD=$WORKLOAD RUNS=$RUNS cycles=$CYC COLD=$COLD OVH=$OVH CONFIGS=[${CONFIGS[*]}] VARIANTES=[${VARS[*]}]"
  for v in "${VARS[@]}"; do [ "$v" != linux ] && echo "$v : mig_latency_ns=${MIG[$v]} cache_miss_cost_cycles=${CY[$v]}"; done; } | tee "$OUT/parametres.txt"
[ "$WORKLOAD" = bfs ] && { OMP_NUM_THREADS=8 OMP_WAIT_POLICY=passive "$BFS" -f "$GAPBS/kron14.sg" -n 500 > /dev/null 2>&1; pause; }    # chauffe
# Passe 1 : temps (trace OFF), ordre des variantes en rotation d'un run à l'autre
for r in $(seq 1 "$RUNS"); do
  k=$(( (r - 1) % ${#VARS[@]} )); ORDRE=("${VARS[@]:k}" "${VARS[@]:0:k}")
  for v in "${ORDRE[@]}"; do variante "$v"
    for c in "${CONFIGS[@]}"; do read -r g t s n <<< "$c"; une_execution "$v" "$r" "$g" "$t" "$s" "$n" 0; done
  done
done
# Passe 2 : comptage des décisions (trace ON), une exécution par variante et configuration (SANS_TRACE=1 : sautée)
[ -n "$SANS_TRACE" ] && VARS_TRACE=() || VARS_TRACE=("${VARS[@]}")
for v in "${VARS_TRACE[@]}"; do variante "$v"
  for c in "${CONFIGS[@]}"; do read -r g t s n <<< "$c"; une_execution "$v" 0 "$g" "$t" "$s" "$n" 1; done
done
python3 "$(dirname "$0")/analyse_factorielle.py" "$OUT" | tee "$OUT/resume.txt"
echo "Fini : $OUT"
