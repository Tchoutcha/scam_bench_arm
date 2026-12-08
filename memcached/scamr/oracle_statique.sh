#!/bin/bash
# oracle_statique.sh - Oracle statique pour GAPBS BFS kron14, 4 threads, 3 stresseurs.
# Mesure les 44 classes de placement (4 cœurs identiques, threads BFS et stresseurs interchangeables)
# et, dans la même session, les politiques nopin, pin et scam.
#   Placement : threads BFS par GOMP_CPU_AFFINITY (thread i -> i-ème CPU), stresseur k par --taskset.
#               SCAM désactivé (vs_sched=1 enable=0, comme nopin) : tout est épinglé.
#   nopin     : vs_sched=1 enable=0, rien d'épinglé ; stress-ng --cpu 3 libre (comme la campagne GAPBS).
#   pin       : OMP_PROC_BIND=close OMP_PLACES=cores ; stresseurs libres.
#   scam      : vs_sched=1 enable=1 refus_max=0 ; rien d'épinglé.
# Ordre tiré au hasard à chaque répétition. Affinités vérifiées pendant chaque run.
# Usage (sur worker4) :
#   tri   : sudo RUNS=3 ./oracle_statique.sh
#   final : sudo RUNS=10 CLASSES="P05 P09 P14 P15 P16" ./oracle_statique.sh
set -e
RUNS=${RUNS:-3}
POLITIQUES=${POLITIQUES:-"nopin pin scam"}
GAPBS=/home/worker4/gapbs
GRAPHE=${GRAPHE:-14}; ESSAIS=${ESSAIS:-8000}
MIG_REF=${MIG_REF:-182018}; CYC_REF=${CYC_REF:-61}
TOUTES=(
  "P01 0,0,0,0 1,2,3"
  "P02 0,0,0,1 0,2,3"
  "P03 0,0,0,1 1,2,3"
  "P04 0,0,1,1 0,2,3"
  "P05 0,0,0,1 2,2,3"
  "P06 0,0,1,1 2,2,3"
  "P07 0,0,1,2 0,0,3"
  "P08 0,0,1,2 0,1,3"
  "P09 0,0,1,2 1,1,3"
  "P10 0,0,1,2 1,2,3"
  "P11 0,0,1,2 0,3,3"
  "P12 0,0,1,2 1,3,3"
  "P13 0,0,1,2 3,3,3"
  "P14 0,1,2,3 0,0,0"
  "P15 0,1,2,3 0,0,1"
  "P16 0,1,2,3 0,1,2"
  "P17 0,0,0,0 0,1,2"
  "P18 0,0,0,0 1,1,2"
  "P19 0,0,0,1 0,0,2"
  "P20 0,0,0,1 0,1,2"
  "P21 0,0,0,1 1,1,2"
  "P22 0,0,1,1 0,0,2"
  "P23 0,0,1,1 0,1,2"
  "P24 0,0,0,1 0,2,2"
  "P25 0,0,0,1 1,2,2"
  "P26 0,0,1,1 0,2,2"
  "P27 0,0,0,1 2,2,2"
  "P28 0,0,1,1 2,2,2"
  "P29 0,0,1,2 0,0,0"
  "P30 0,0,1,2 0,0,1"
  "P31 0,0,1,2 0,1,1"
  "P32 0,0,1,2 1,1,1"
  "P33 0,0,1,2 0,1,2"
  "P34 0,0,1,2 1,1,2"
  "P35 0,0,0,0 0,0,1"
  "P36 0,0,0,0 0,1,1"
  "P37 0,0,0,0 1,1,1"
  "P38 0,0,0,1 0,0,0"
  "P39 0,0,0,1 0,0,1"
  "P40 0,0,0,1 0,1,1"
  "P41 0,0,0,1 1,1,1"
  "P42 0,0,1,1 0,0,0"
  "P43 0,0,1,1 0,0,1"
  "P44 0,0,0,0 0,0,0"
)
[ "$(id -u)" = 0 ] || { echo "Lancer avec sudo"; exit 1; }
pgrep -af "stress-ng|compter_scamr|ablation|campagne|lancer_" | grep -v pgrep && { echo "Une autre campagne tourne"; exit 1; } || true
systemctl stop k3s-agent docker containerd 2>/dev/null || true
unset OMP_PLACES OMP_PROC_BIND GOMP_CPU_AFFINITY
# Sélection des classes
declare -A LIGNE; for l in "${TOUTES[@]}"; do LIGNE[${l%% *}]="$l"; done
if [ -n "${CLASSES:-}" ]; then SEL=($CLASSES); else SEL=(); for l in "${TOUTES[@]}"; do SEL+=("${l%% *}"); done; fi
for c in "${SEL[@]}"; do [ -n "${LIGNE[$c]:-}" ] || { echo "Classe inconnue : $c"; exit 1; }; done
OUT=/home/worker4/oracle_$(date +%Y%m%d_%H%M); mkdir -p "$OUT"; chown worker4: "$OUT"
CSV=$OUT/resultats.csv
echo "rep,ordre,config,type,bfs_cpus,stress_cpus,temps_moyen_s,verif,temp_C,throttled,governor,freq_khz,timestamp" > "$CSV"
GOV=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor)
restaurer() { pkill stress-ng 2>/dev/null || true
  sysctl -qw kernel.sched_llc_vs_sched=0 kernel.sched_llc_vs_sched_enable=1 kernel.sched_llc_refus_max=0 kernel.sched_llc_trace=0
  for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do echo "$GOV" > "$g"; done; chown -R worker4: "$OUT"; }
trap restaurer EXIT INT TERM
for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do echo performance > "$g"; done
sysctl -qw kernel.sched_llc_cache_miss_cost_cycles=$CYC_REF kernel.sched_llc_mig_latency_ns=$MIG_REF kernel.sched_llc_use_util_load=1 kernel.sched_llc_trace=0 kernel.sched_llc_refus_max=0 kernel.sched_llc_refus_jiffies=0
temperature() { vcgencmd measure_temp | grep -o "[0-9.]*"; }
pause() { sleep 20; local t=20; while [ $t -lt 240 ] && awk -v x="$(temperature)" 'BEGIN{exit !(x > 58)}'; do sleep 10; t=$((t+10)); done; }
attendre_propre() { pkill stress-ng 2>/dev/null || true; for k in $(seq 1 50); do pgrep stress-ng >/dev/null || return 0; sleep 0.1; done; pkill -9 stress-ng || true; sleep 1; }

# Vérifie, pendant le run, que chaque thread BFS et chaque stresseur est sur la liste voulue ($1 = pid bfs, $2 = bfs_cpus, $3 = stress_cpus)
verifier() {
  local pid=$1 att_b=$2 att_s=$3 b="" s=""
  for k in $(seq 1 40); do [ "$(ls /proc/$pid/task 2>/dev/null | wc -l)" -ge 4 ] && break; sleep 0.05; done
  for t in $(ls /proc/$pid/task 2>/dev/null | sort -n); do b="$b,$(grep Cpus_allowed_list /proc/$pid/task/$t/status 2>/dev/null | cut -f2)"; done
  for p in $(pgrep stress-ng-cpu | sort -n); do s="$s,$(grep Cpus_allowed_list /proc/$p/status | cut -f2)"; done
  b=${b#,}; s=$(tr ',' '\n' <<< "${s#,}" | sort -n | paste -sd,)
  local sb=$(tr ',' '\n' <<< "$att_s" | sort -n | paste -sd,)
  if [ "$b" = "$att_b" ] && [ "$s" = "$sb" ]; then echo ok; else echo "KO[b=$b|s=$s]"; fi
}

for r in $(seq 1 "$RUNS"); do
  PLAN=(); for c in "${SEL[@]}"; do PLAN+=("$c"); done; for p in $POLITIQUES; do PLAN+=("$p"); done
  mapfile -t PLAN < <(printf "%s\n" "${PLAN[@]}" | shuf)
  o=0
  for cfg in "${PLAN[@]}"; do
    o=$((o+1)); attendre_propre
    log=$OUT/r${r}_${cfg}.log
    if [[ $cfg == P* ]]; then
      read -r _ bc sc <<< "${LIGNE[$cfg]}"
      sysctl -qw kernel.sched_llc_vs_sched=1 kernel.sched_llc_vs_sched_enable=0
      for k in ${sc//,/ }; do stress-ng --cpu 1 --taskset "$k" --quiet & done; sleep 2
      OMP_NUM_THREADS=4 OMP_WAIT_POLICY=passive GOMP_CPU_AFFINITY="${bc//,/ }" "$GAPBS/bfs" -f "$GAPBS/kron$GRAPHE.sg" -n "$ESSAIS" > "$log" 2>&1 &
      BP=$!; sleep 1; v=$(verifier $BP "$bc" "$sc"); wait $BP; typ=placement
    else
      bc=libre; sc=libre; typ=politique
      case $cfg in
        nopin) sysctl -qw kernel.sched_llc_vs_sched=1 kernel.sched_llc_vs_sched_enable=0; ENVX="" ;;
        pin)   sysctl -qw kernel.sched_llc_vs_sched=1 kernel.sched_llc_vs_sched_enable=0; ENVX="OMP_PROC_BIND=close OMP_PLACES=cores" ;;
        scam)  sysctl -qw kernel.sched_llc_vs_sched=1 kernel.sched_llc_vs_sched_enable=1 kernel.sched_llc_refus_max=0; ENVX="" ;;
        *) echo "politique inconnue $cfg"; exit 1 ;;
      esac
      stress-ng --cpu 3 --quiet & sleep 2
      env OMP_NUM_THREADS=4 OMP_WAIT_POLICY=passive $ENVX "$GAPBS/bfs" -f "$GAPBS/kron$GRAPHE.sg" -n "$ESSAIS" > "$log" 2>&1
      v=na
    fi
    attendre_propre
    avg=$(awk '/Average Time/ {print $3}' "$log")
    echo "$r,$o,$cfg,$typ,\"$bc\",\"$sc\",$avg,$v,$(temperature),$(vcgencmd get_throttled | cut -d= -f2),$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor),$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq),$(date -Iseconds)" >> "$CSV"
    echo "$(date +%H:%M:%S) rep $r/$RUNS [$o/${#PLAN[@]}] $cfg ($bc | $sc) : $avg s  $v"
    pause
  done
done
echo "Fini : $CSV"
