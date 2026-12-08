#!/bin/bash
# compter_scamr.sh - SCAM contre SCAM-R : combien de décisions SCAM calcule, refuse, accepte, et combien la mémoire des refus
# en évite. Compte les lignes de la trace noyau :
#   « LLC vs Sched »  = une évaluation CALCULÉE (block_migration=1 : refusée, 0 : acceptée) ;
#   « SCAM memoire »  = une demande refusée par la mémoire SANS calcul (évaluation évitée).
# Aussi : évaluations qui auraient pris la sortie rapide (src_load <= mig_overhead).
# Banc : GAPBS (local au Pi), BFS kron14 4 fils 3 stresseurs et PR kron18 4 fils 3 stresseurs, mêmes réglages que la campagne.
# Usage (sur worker4) : sudo REPET=5 ./compter_scamr.sh
set -e
REPET=${REPET:-5}
GAPBS=/home/worker4/gapbs
MIG_REF=${MIG_REF:-182018}; CYC_REF=${CYC_REF:-61}
CONFIGS=("bfs 14 4 3 8000" "pr 18 4 3 16")      # noyau, kron, fils, stresseurs, essais
TR=/sys/kernel/tracing
[ "$(id -u)" = 0 ] || { echo "Lancer avec sudo"; exit 1; }
systemctl stop k3s-agent 2>/dev/null || true
pgrep -a "stress-ng|lancer_|campagne|ablation" && { echo "Une autre campagne tourne"; exit 1; } || true
OUT=/home/worker4/scamr_$(date +%Y%m%d_%H%M); mkdir -p "$OUT"
echo "politique,rep,noyau,kron,fils,stress,temps_moyen_s,eval_calculees,refusees,acceptees,sortie_rapide_possible,evitees_memoire,eval_bench,refusees_bench,evitees_bench,perdues" > "$OUT/compteurs.csv"
SAVE=$(sysctl -n kernel.sched_llc_vs_sched kernel.sched_llc_vs_sched_enable kernel.sched_llc_refus_max kernel.sched_llc_refus_jiffies kernel.sched_llc_cache_miss_cost_cycles kernel.sched_llc_mig_latency_ns | paste -sd' ')
GOV=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor)
restaurer() { read -r a b c d e f <<< "$SAVE"; sysctl -q kernel.sched_llc_vs_sched=$a kernel.sched_llc_vs_sched_enable=$b kernel.sched_llc_refus_max=$c kernel.sched_llc_refus_jiffies=$d kernel.sched_llc_cache_miss_cost_cycles=$e kernel.sched_llc_mig_latency_ns=$f kernel.sched_llc_trace=0
  for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do echo "$GOV" > "$g"; done; pkill -f stress-ng 2>/dev/null || true; }
trap restaurer EXIT INT TERM
for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do echo performance > "$g"; done
echo 65536 > $TR/buffer_size_kb
temperature() { vcgencmd measure_temp | grep -o "[0-9.]*"; }
pause() { sleep 20; local t=20; while [ $t -lt 240 ] && awk -v x="$(temperature)" 'BEGIN{exit !(x > 58)}'; do sleep 10; t=$((t+10)); done; }

regler() {  # scam | scamr
  local rm=0 rj=0; [ "$1" = scamr ] && { rm=3; rj=2; }
  sysctl -q kernel.sched_llc_vs_sched=1 kernel.sched_llc_vs_sched_enable=1 kernel.sched_llc_refus_max=$rm kernel.sched_llc_refus_jiffies=$rj \
    kernel.sched_llc_cache_miss_cost_cycles=$CYC_REF kernel.sched_llc_mig_latency_ns=$MIG_REF kernel.sched_llc_use_util_load=1
}
for r in $(seq 1 "$REPET"); do
  for pol in $( [ $((r % 2)) = 1 ] && echo "scam scamr" || echo "scamr scam" ); do
    for c in "${CONFIGS[@]}"; do
      read -r k g t s n <<< "$c"
      regler "$pol"
      echo > $TR/trace
      stress-ng --cpu "$s" --quiet & SP=$!; sleep 2
      sysctl -q kernel.sched_llc_trace=1
      OMP_NUM_THREADS=$t OMP_WAIT_POLICY=passive "$GAPBS/$k" -f "$GAPBS/kron$g.sg" -n "$n" > "$OUT/${pol}_r${r}_${k}.log" 2>&1
      sysctl -q kernel.sched_llc_trace=0
      kill $SP; wait $SP 2>/dev/null || true
      avg=$(awk '/Average Time/ {print $3}' "$OUT/${pol}_r${r}_${k}.log")
      cp $TR/trace "$OUT/${pol}_r${r}_${k}.trace"
      awk -v bench="$k" '
        /LLC vs Sched/ { v=""; for(i=1;i<=NF;i++){ split($i,a,"="); f[a[1]]=a[2] }
                         if (f["src_cpu"]==f["dst_cpu"]) next
                         E++; if (f["block_migration"]==1) R++; else A++
                         if (f["src_load"]+0 <= f["mig_overhead"]+0) Q++
                         if (index($0,"comm=" bench " ")||index($0,"comm=" bench "\n")||$0 ~ ("comm=" bench "$")) { EB++; if (f["block_migration"]==1) RB++ } }
        /SCAM memoire/ { M++; if ($0 ~ ("comm=" bench " ")) MB++ }
        /LOST/ { L++ }
        END { printf "%d,%d,%d,%d,%d,%d,%d,%d,%d\n", E,R,A,Q,M,EB,RB,MB,L }' "$OUT/${pol}_r${r}_${k}.trace" > /tmp/cpt.txt
      echo "$pol,$r,$k,$g,$t,$s,$avg,$(cat /tmp/cpt.txt)" >> "$OUT/compteurs.csv"
      echo "$(date +%H:%M:%S) rep=$r $pol $k : $(cat /tmp/cpt.txt)  (calculées,refusées,acceptées,sortie_rapide,évitées,…)"
      pause
    done
  done
done
column -s, -t < "$OUT/compteurs.csv"
echo "Fini : $OUT"
