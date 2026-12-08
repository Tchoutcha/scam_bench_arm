#!/bin/bash

# Usage (sur worker4, dans ~/gapbs) : sudo nohup ./campagne_ablation.sh > ablation.log 2>&1 &
cd "$(dirname "$0")" || exit 1
for cfg in "kron14.sg 8 0 8000" "kron16.sg 8 3 2000" "kron18.sg 8 2 500"; do
  set -- $cfg
  echo "=== $(date +%H:%M:%S) configuration : $1, $2 fils, $3 stresseurs ==="
  GRAPHE=$1 FILS=$2 STRESS=$3 NOYAUX="bfs" ESSAIS_BFS=$4 TOURS=${TOURS:-10} ./lancer_ablation_gapbs.sh
  sleep 5
done
echo "=== $(date +%H:%M:%S) ablation terminée ==="
