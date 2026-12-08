#!/bin/bash
# migrations_oracle.sh - Compte les migrations des threads BFS (perf stat -e cpu-migrations) dans les conditions de tab:oracle :
# GAPBS BFS kron14, 4 threads, 3 stresseurs CPU, C^mig = 193 618 ns. Même réglage que oracle_moteur.sh.
# Configurations : les placements de LISTE (défaut evaluation_p99.txt : PME01, PME04) + scam, nopin, pin ; ordre tiré au hasard à chaque répétition.
# NE PAS lancer pendant une autre campagne. Usage (sur worker4) :
#   cd ~/oracle && sudo systemd-run --unit=oracle-migr --collect --working-directory=/home/worker4/oracle /bin/bash ./migrations_oracle.sh
# Sortie : ~/oracle/migrations_<date>/migrations.csv puis un résumé (médiane, min, max par configuration) à la fin du journal.
set -e
RUNS=${RUNS:-10}
GAPBS=/home/worker4/gapbs; GRAPHE=${GRAPHE:-14}; ESSAIS=${ESSAIS:-8000}; NB_STRESS=${NB_STRESS:-3}
MIG_REF=${MIG_REF:-193618}; CYC_REF=${CYC_REF:-61}
LISTE=${LISTE:-/home/worker4/oracle/evaluation_p99.txt}
[ "$(id -u)" = 0 ] || { echo "Lancer avec sudo"; exit 1; }
command -v perf >/dev/null || { echo "perf introuvable"; exit 1; }
pgrep -af "stress-ng|oracle_moteur|ablation|campagne|lancer_" | grep -v pgrep && { echo "Une autre campagne tourne"; exit 1; } || true
[ -f "$LISTE" ] || { echo "Liste introuvable : $LISTE"; exit 1; }
declare -A LIGNE; PLAN0=()
while read -r id b s; do [ -n "$id" ] && [ "${id:0:1}" != "#" ] && { LIGNE[$id]="$b $s"; PLAN0+=("$id"); }; done < "$LISTE"
PLAN0+=(scam nopin pin)
systemctl stop k3s-agent docker containerd 2>/dev/null || true
unset OMP_PLACES OMP_PROC_BIND GOMP_CPU_AFFINITY
OUT=/home/worker4/oracle/migrations_$(date +%Y%m%d_%H%M); mkdir -p "$OUT"
CSV=$OUT/migrations.csv
echo "rep,ordre,config,migrations,context_switches,temps_moyen_s,temp_C" > "$CSV"
GOV=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor)
restaurer() { pkill stress-ng 2>/dev/null || true
  sysctl -qw kernel.sched_llc_vs_sched=0 kernel.sched_llc_vs_sched_enable=1 kernel.sched_llc_refus_max=0 kernel.sched_llc_trace=0
  for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do echo "$GOV" > "$g"; done
  chown -R worker4: "$OUT"; systemctl start containerd docker k3s-agent 2>/dev/null || true; }
trap restaurer EXIT INT TERM
for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do echo performance > "$g"; done
sysctl -qw kernel.sched_llc_cache_miss_cost_cycles=$CYC_REF kernel.sched_llc_mig_latency_ns=$MIG_REF kernel.sched_llc_use_util_load=1 \
  kernel.sched_llc_trace=0 kernel.sched_llc_refus_max=0 kernel.sched_llc_refus_jiffies=0
temperature() { vcgencmd measure_temp | grep -o "[0-9.]*"; }
pause() { sleep 20; local t=20; while [ $t -lt 240 ] && awk -v x="$(temperature)" 'BEGIN{exit !(x > 58)}'; do sleep 10; t=$((t+10)); done; }
propre() { pkill stress-ng 2>/dev/null || true; for k in $(seq 1 50); do pgrep stress-ng >/dev/null || return 0; sleep 0.1; done; pkill -9 stress-ng || true; sleep 1; }

for r in $(seq 1 "$RUNS"); do
  mapfile -t PLAN < <(printf "%s\n" "${PLAN0[@]}" | shuf); o=0
  for cfg in "${PLAN[@]}"; do
    o=$((o+1)); propre; log=$OUT/r${r}_${cfg}.log; st=$OUT/r${r}_${cfg}.perf; ENVX=()
    if [ -n "${LIGNE[$cfg]:-}" ]; then
      read -r bc sc <<< "${LIGNE[$cfg]}"
      sysctl -qw kernel.sched_llc_vs_sched=1 kernel.sched_llc_vs_sched_enable=0
      for k in ${sc//,/ }; do stress-ng --cpu 1 --taskset "$k" --quiet & done
      ENVX=("GOMP_CPU_AFFINITY=${bc//,/ }")
    else
      case $cfg in
        nopin) sysctl -qw kernel.sched_llc_vs_sched=1 kernel.sched_llc_vs_sched_enable=0 ;;
        pin)   sysctl -qw kernel.sched_llc_vs_sched=1 kernel.sched_llc_vs_sched_enable=0; ENVX=(OMP_PROC_BIND=close OMP_PLACES=cores) ;;
        scam)  sysctl -qw kernel.sched_llc_vs_sched=1 kernel.sched_llc_vs_sched_enable=1 kernel.sched_llc_refus_max=0 ;;
      esac
      stress-ng --cpu "$NB_STRESS" --quiet &
    fi
    sleep 2
    env OMP_NUM_THREADS=4 OMP_WAIT_POLICY=passive "${ENVX[@]}" perf stat -x, -e cpu-migrations,context-switches -o "$st" \
      "$GAPBS/bfs" -f "$GAPBS/kron$GRAPHE.sg" -n "$ESSAIS" > "$log" 2>&1
    propre
    mig=$(awk -F, '$3=="cpu-migrations"{print $1}' "$st"); cs=$(awk -F, '$3=="context-switches"{print $1}' "$st")
    avg=$(awk '/Average Time/ {print $3}' "$log")
    echo "$r,$o,$cfg,$mig,$cs,$avg,$(temperature)" >> "$CSV"
    echo "$(date +%H:%M:%S) rep $r/$RUNS [$o/${#PLAN[@]}] $cfg : $mig migrations, $cs changements de contexte, $avg s/trial"
    pause
  done
done
python3 - "$CSV" <<'EOP'
import csv, sys, statistics as st
R = {}
for r in csv.DictReader(open(sys.argv[1])):
    if r["migrations"]: R.setdefault(r["config"], []).append(int(r["migrations"]))
print("\nconfig   runs  médiane     min     max   (migrations des threads BFS par run de 8000 trials)")
for c, v in R.items(): print(f"{c:8} {len(v):4} {st.median(v):8.0f} {min(v):7} {max(v):7}")
EOP
echo "Fini : $CSV"
