#!/bin/bash

# sudo FILS=8 GRAPHE=kron16.sg STRESS=0 NOYAUX="bfs" ESSAIS_BFS=2000 ./lancer_alterne_gapbs.sh)
read -r -a MODES  <<< "${MODES:-nopin pin scam scamv3 scamreeval}"
read -r -a NOYAUX <<< "${NOYAUX:-bfs pr}"
TOURS=${TOURS:-10}             # nombre de runs par politique
declare -A ESSAIS=( [bfs]=${ESSAIS_BFS:-200} [pr]=${ESSAIS_PR:-20} [cc]=${ESSAIS_CC:-50} [bc]=${ESSAIS_BC:-20} [sssp]=${ESSAIS_SSSP:-20} [tc]=${ESSAIS_TC:-5} )
GRAPHE=${GRAPHE:-kron20.sg}
FILS=${FILS:-4}                # fils OpenMP de GAPBS
STRESS=${STRESS:-2}            # cœurs occupés par la charge de fond (0 = pas de charge)
PAUSE_MIN=20                   # pause entre deux runs (s), au moins
TEMP_CIBLE=58                  # puis attendre que le Pi redescende à cette température (°C)
PAUSE_MAX=240                  # au plus (s)

cd "$(dirname "$0")" || exit 1
systemctl stop k3s-agent 2>/dev/null
# Fréquence fixe : régulateur « performance » (2,4 GHz) pendant toute la campagne, rétabli à la fin
GOUV_AVANT=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor)
echo performance | tee /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor > /dev/null
trap 'echo "$GOUV_AVANT" | tee /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor > /dev/null' EXIT
echo "Fréquence : régulateur $(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor), $(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq) kHz (avant : $GOUV_AVANT)"
DATE=$(date +%Y%m%d_%H%M%S)
JOURNAL="journal_alterne_${DATE}.csv"
for k in "${NOYAUX[@]}"; do
  [ -x "./$k" ] || { echo "Erreur : ./$k introuvable (make)"; exit 1; }
  [ -n "${ESSAIS[$k]}" ] || { echo "Erreur : pas de nombre d'essais pour $k"; exit 1; }
done
[ -f "$GRAPHE" ] || { echo "Erreur : $GRAPHE introuvable (./converter -g N -b $GRAPHE)"; exit 1; }
echo "Réglages : politiques=${MODES[*]} noyaux=${NOYAUX[*]} graphe=$GRAPHE fils=$FILS stress=$STRESS tours=$TOURS essais=$(for k in "${NOYAUX[@]}"; do echo -n "$k:${ESSAIS[$k]} "; done)"
echo "tour,ordre,politique,heure_debut,temp_debut_C,temp_fin_C,throttled,vs_sched,enable,refus_max" > "$JOURNAL"

regler() {
  case $1 in
    nopin|pin)  sysctl -qw kernel.sched_llc_vs_sched_enable=0 kernel.sched_llc_refus_max=0 ;;
    scam)       sysctl -qw kernel.sched_llc_vs_sched=1 kernel.sched_llc_vs_sched_enable=1 kernel.sched_llc_refus_max=0 ;;
    scamv3)     sysctl -qw kernel.sched_llc_vs_sched=3 kernel.sched_llc_vs_sched_enable=1 kernel.sched_llc_refus_max=0 ;;
    scamreeval) sysctl -qw kernel.sched_llc_vs_sched=1 kernel.sched_llc_vs_sched_enable=1 kernel.sched_llc_refus_max=3 kernel.sched_llc_refus_jiffies=2 ;;
    scamv3reeval) sysctl -qw kernel.sched_llc_vs_sched=3 kernel.sched_llc_vs_sched_enable=1 kernel.sched_llc_refus_max=3 kernel.sched_llc_refus_jiffies=2 ;;
    *) echo "ERREUR : politique inconnue $1" >&2; exit 1 ;;
  esac
  sysctl -qw kernel.sched_llc_trace=0
}
temperature() { vcgencmd measure_temp 2>/dev/null | grep -o "[0-9.]*"; }
throttled()   { vcgencmd get_throttled 2>/dev/null | cut -d= -f2; }
pause() {
  sleep $PAUSE_MIN; local t=$PAUSE_MIN
  while [ $t -lt $PAUSE_MAX ] && awk -v x="$(temperature)" -v c=$TEMP_CIBLE 'BEGIN{exit !(x > c)}'; do
    sleep 10; t=$((t + 10))
  done
}

for m in "${MODES[@]}"; do
  mkdir -p "results_gapbs_${m}_${DATE}"
  echo "noyau,run,temp_C,throttled" > "results_gapbs_${m}_${DATE}/temperature.csv"
done

# Chauffe (non mesurée) : graphe en mémoire, Pi à température de travail
echo "=== chauffe : $(date +%H:%M:%S), $(temperature) °C ==="
regler nopin
[ "$STRESS" -gt 0 ] && { stress-ng --cpu $STRESS --quiet & SPID=$!; }
for i in 1 2 3; do
  for k in "${NOYAUX[@]}"; do
    OMP_NUM_THREADS=$FILS OMP_WAIT_POLICY=passive ./$k -f $GRAPHE -n ${ESSAIS[$k]} > /dev/null
  done
done
[ "$STRESS" -gt 0 ] && { kill $SPID; wait $SPID 2>/dev/null; }
echo "=== chauffe finie : $(temperature) °C ==="
pause

N=${#MODES[@]}
for tour in $(seq 1 $TOURS); do
  for i in $(seq 0 $((N - 1))); do
    m=${MODES[$(( (i + tour - 1) % N ))]}      # l'ordre tourne d'un cran à chaque tour
    D="results_gapbs_${m}_${DATE}"
    # Sécurité : plus aucun processus du run précédent (stress-ng, bfs, pr) avant de commencer
    while pgrep -x "stress-ng|bfs|pr" > /dev/null; do sleep 1; done
    regler "$m"
    REGL=$(sysctl -n kernel.sched_llc_vs_sched kernel.sched_llc_vs_sched_enable kernel.sched_llc_refus_max | paste -sd,)
    [ "$m" = pin ] && PINENV="OMP_PROC_BIND=close OMP_PLACES=cores" || PINENV=""
    T0=$(temperature); H0=$(date +%H:%M:%S)
    echo -n "[tour $tour/$TOURS] $((i + 1)). $m ($T0 °C) ... "
    [ "$STRESS" -gt 0 ] && { stress-ng --cpu $STRESS --quiet & SPID=$!; sleep 2; }
    for k in "${NOYAUX[@]}"; do
      env OMP_NUM_THREADS=$FILS OMP_WAIT_POLICY=passive $PINENV \
        perf stat -e cpu-migrations,context-switches -x, -o "$D/${k}_run${tour}.perf" \
        ./$k -f $GRAPHE -n ${ESSAIS[$k]} > "$D/${k}_run${tour}.log"
    done
    [ "$STRESS" -gt 0 ] && { kill $SPID; wait $SPID 2>/dev/null; }
    T1=$(temperature); THR=$(throttled)
    for k in "${NOYAUX[@]}"; do echo "$k,$tour,$T1,$THR" >> "$D/temperature.csv"; done
    echo "$tour,$((i + 1)),$m,$H0,$T0,$T1,$THR,$REGL" >> "$JOURNAL"
    echo "OK (fin $T1 °C, throttled=$THR)"
    pause
  done
done

sysctl -qw kernel.sched_llc_vs_sched_enable=0 kernel.sched_llc_refus_max=0
echo ""
echo "Terminé. Journal : $JOURNAL"
python3 analyse_gapbs.py results_gapbs_*_${DATE}
