#!/bin/bash
#  compteur de partage ARM 
# On compte les événements ARM avec perf : r48 (L1D_CACHE_INVAL, utilisé par SCAM) et r58 (L2D_CACHE_INVAL).
# Attendu : environ 2 événements r48 par passage en partage, presque 0 en privé.
# Usage (sur le Pi) : sudo ./run.sh [N=1000000] [coeur_a=1] [coeur_b=2] [REPS=5]
N=${1:-1000000}; CA=${2:-1}; CB=${3:-2}; REPS=${4:-5}
EVTS=${EVTS:-r48,r58}
cd "$(dirname "$0")" || exit 1
[ -x ./pingpong ] || gcc -O2 -pthread -o pingpong pingpong.c || exit 1
command -v perf > /dev/null || { echo "Erreur : perf introuvable"; exit 1; }

# Fréquence fixe pendant la mesure, rétablie à la fin
GOUV=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor)
echo performance | tee /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor > /dev/null
trap 'echo "$GOUV" | tee /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor > /dev/null' EXIT

echo "pingpong : N=$N passages, coeurs $CA et $CB, $REPS répétitions, événements $EVTS"
printf "%-8s %4s %10s %14s %14s %12s %10s\n" mode rep "durée_s" "passages" "r48" "r48/passage" "ns/passage"
for mode in partage prive; do
  for rep in $(seq 1 $REPS); do
    perf stat -x, -e $EVTS -o /tmp/pp.txt ./pingpong $mode $N $CA $CB > /tmp/pp_out.txt
    D=$(grep -o "duree=[0-9.]*" /tmp/pp_out.txt | cut -d= -f2)
    R48=$(awk -F, '$3=="r48"{print $1}' /tmp/pp.txt)
    PASS=$([ $mode = partage ] && echo $((2 * N)) || echo 0)
    awk -v m=$mode -v r=$rep -v d="$D" -v p=$PASS -v e="$R48" 'BEGIN{
      printf "%-8s %4d %10.3f %14d %14d %12s %10s\n", m, r, d, p, e,
             (p > 0 ? sprintf("%.2f", e / p) : "-"), (p > 0 ? sprintf("%.0f", d * 1e9 / p) : "-") }'
    sleep 2
  done
done
echo "Lecture : r48/passage ≈ 2 en partage et r48 ≈ 0 en privé => r48 détecte bien les transferts de ligne entre cœurs."
