
#!/bin/bash

set -uo pipefail

# ==========================================
# BENCHMARK MPI - CLUSTER AWS T3.MICRO
# Nodos: head, wn1, wn2, wn3
# ==========================================

cd "$HOME/montecarlo" || exit 1

BIN="$HOME/montecarlo/bin"
NODOS="head:1,wn1:1,wn2:1,wn3:1"

# Ocho tamaños de prueba
MUESTRAS=(
    1000000
    2000000
    5000000
    10000000
    20000000
    40000000
    60000000
    80000000
)

REPETICIONES=3

RESULTADOS="resultados_benchmark.csv"
RESUMEN="resumen_benchmark.csv"

TMP=$(mktemp)

trap 'rm -f "$TMP"' EXIT

# Cabecera del CSV
echo "programa,variante,procesos,repeticion,muestras,pi,error_abs,tiempo_s,muestras_s" > "$RESULTADOS"

echo "============================================"
echo "       BENCHMARK CLUSTER MPI AWS"
echo "============================================"
echo "Nodos: head, wn1, wn2, wn3"
echo "Procesos MPI: 4"
echo "Repeticiones: $REPETICIONES"
echo "============================================"

# Programas y variantes
PROGRAMAS=(
    "dartboard_mpi double"
    "needles_mpi sin"
)

for item in "${PROGRAMAS[@]}"; do

    read -r PROGRAMA VARIANTE <<< "$item"

    echo ""
    echo "============================================"
    echo "PROGRAMA: $PROGRAMA"
    echo "VARIANTE: $VARIANTE"
    echo "============================================"

    for N in "${MUESTRAS[@]}"; do

        echo ""
        echo "Muestras: $N"

        for REP in $(seq 1 "$REPETICIONES"); do

            SEMILLA=$((42 + REP))

            echo "  Repeticion $REP/$REPETICIONES..."

            if [[ "$PROGRAMA" == "dartboard_mpi" ]]; then
                EJECUTABLE="$BIN/dartboard_mpi"
            else
                EJECUTABLE="$BIN/needles_mpi"
            fi

            if ! mpirun -np 4 \
                --host "$NODOS" \
                "$EJECUTABLE" \
                -n "$N" \
                -s "$SEMILLA" \
                -v "$VARIANTE" \
                -c > "$TMP" 2>&1; then

                echo "ERROR ejecutando $PROGRAMA"
                cat "$TMP"
                exit 1
            fi

            # Extraer la linea CSV generada por el programa
            LINEA=$(awk -F';' '
                NF >= 7 && $4 ~ /^[0-9]/ {
                    resultado=$0
                }
                END {
                    print resultado
                }
            ' "$TMP")

            if [[ -z "$LINEA" ]]; then
                echo "No se encontro la salida CSV esperada."
                cat "$TMP"
                exit 1
            fi

            IFS=';' read -r P V H NM PI ERROR TIEMPO <<< "$LINEA"

            # Convertir coma decimal a punto decimal
            PI=${PI//,/.}
            ERROR=${ERROR//,/.}
            TIEMPO=${TIEMPO//,/.}

            # Calcular muestras procesadas por segundo
            VELOCIDAD=$(awk -v n="$NM" -v t="$TIEMPO" \
                'BEGIN {
                    if (t > 0) printf "%.2f", n/t;
                    else print "0"
                }')

            # Guardar resultado
            echo "$PROGRAMA,$VARIANTE,4,$REP,$NM,$PI,$ERROR,$TIEMPO,$VELOCIDAD" \
                >> "$RESULTADOS"

            echo "    PI: $PI | Error: $ERROR | Tiempo: $TIEMPO s"
            echo "    Rendimiento: $VELOCIDAD muestras/s"

        done
    done
done

# ==========================================
# GENERAR RESUMEN ESTADISTICO
# ==========================================

awk -F',' '
BEGIN {
    OFS=","
    print "programa,variante,muestras,repeticiones,tiempo_promedio_s,velocidad_promedio,error_promedio"
}
NR > 1 {
    k=$1 OFS $2 OFS $5

    if (!(k in vistos)) {
        vistos[k]=1
        orden[++total]=k
    }

    cantidad[k]++
    suma_tiempo[k]+=$8
    suma_velocidad[k]+=$9
    suma_error[k]+=$7
}
END {
    for (i=1; i<=total; i++) {
        k=orden[i]
        split(k,a,OFS)

        printf "%s,%s,%s,%d,%.6f,%.2f,%.10g\n",
            a[1],a[2],a[3],cantidad[k],
            suma_tiempo[k]/cantidad[k],
            suma_velocidad[k]/cantidad[k],
            suma_error[k]/cantidad[k]
    }
}
' "$RESULTADOS" > "$RESUMEN"

echo ""
echo "============================================"
echo "BENCHMARK FINALIZADO"
echo "============================================"
echo "Resultados: $RESULTADOS"
echo "Resumen:   $RESUMEN"
echo ""
echo "Resumen estadistico:"
column -s ',' -t "$RESUMEN" 2>/dev/null || cat "$RESUMEN"
echo ""
