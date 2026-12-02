#!/usr/bin/env bash
# Adaptacion del ultimo script propuesto en conversacion_cluster_aws.md.
# Conserva el formato de tabla; no certifica cual archivo produjo RESULTADO.txt.
# El script CSV del commit permanece en src/benchmark.sh.
set -euo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
BIN="$ROOT/bin"
NODOS=${HOSTS_MPI:-head:1,wn1:1,wn2:1,wn3:1}
MUESTRAS=(1000000 2000000 5000000 10000000 20000000 40000000 60000000 80000000)
REPETICIONES=3
echo '=============================================='
echo '       BENCHMARK CLUSTER MPI AWS'
echo '=============================================='
echo "Nodos (slots): $NODOS"
echo 'Procesos: 4'
echo "Repeticiones: $REPETICIONES"
for PROGRAMA in dartboard_mpi needles_mpi; do
    VARIANTE=sin
    [[ "$PROGRAMA" != dartboard_mpi ]] || VARIANTE=double
    printf '\n##############################################\n PROGRAMA: %s\n VARIANTE: %s\n##############################################\n' "$PROGRAMA" "$VARIANTE"
    printf '\n%-12s %-8s %-15s %-15s %-15s\n' MUESTRAS REP. PI ERROR 'TIEMPO(s)'
    for N in "${MUESTRAS[@]}"; do
        for REP in $(seq 1 "$REPETICIONES"); do
            SEMILLA=$((42 + REP))
            if ! SALIDA=$(mpirun -np 4 --host "$NODOS" --map-by ppr:1:node \
                --bind-to core "$BIN/$PROGRAMA" -n "$N" -s "$SEMILLA" -v "$VARIANTE" -c 2>&1); then
                printf 'ERROR ejecutando %s\n%s\n' "$PROGRAMA" "$SALIDA" >&2
                exit 1
            fi
            LINEA=$(printf '%s\n' "$SALIDA" | awk -F';' -v p="$PROGRAMA" '$1==p && NF==7 {print}')
            [[ -n "$LINEA" && "$LINEA" != *$'\n'* ]] || { printf 'Salida inesperada:\n%s\n' "$SALIDA" >&2; exit 1; }
            IFS=';' read -r P V H NM PI ERROR TIEMPO <<< "$LINEA"
            [[ "$V" == "$VARIANTE" && "$H" == 4 && "$NM" == "$N" ]] || exit 1
            printf '%-12s %-8s %-15s %-15s %-15s\n' "$N" "$REP" "$PI" "$ERROR" "$TIEMPO"
        done
        echo '------------------------------------------------'
    done
done
echo '=============================================='
echo '       BENCHMARK FINALIZADO'
echo '=============================================='
