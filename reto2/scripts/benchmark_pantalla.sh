#!/usr/bin/env bash
# =============================================================================
#  benchmark_pantalla.sh - Reto 3: informe COMPLETO del clúster MPI en pantalla
#
#  Un solo archivo, solo bash + awk + mpirun. No usa Makefile, ni Python, ni
#  genera archivos de salida: todo va a stdout.
#
#  Uso (desde cualquier directorio del proyecto):
#      bash scripts/benchmark_pantalla.sh | tee src/INFORME_RETO3.txt
#
#  Funciona con MPICH/Hydra y con Open MPI: detecta la implementación y PRUEBA
#  las banderas de colocación antes de medir. Las banderas de mpirun no son
#  parte del estándar MPI, solo el código fuente lo es.
#      MPICH     -ppn 1 -hosts head,wn1,wn2,wn3 -bind-to core
#      Open MPI  --host head:1,... --map-by ppr:1:node --bind-to core
#
#  Secciones (SEC=1,2,3,4 para elegir; por defecto todas):
#      1  ENTORNO     mapa de procesos multinodo, hashes, inventario por nodo
#      2  VALIDACION  reparto con residuo, determinismo, robustez de 0 cruces
#      3  BARRIDO N   tiempo vs N con P=4  + medianas, error/sigma y ajuste T=a+bN
#      4  ESCALADO    tiempo vs P (escalado fuerte) + SPEEDUP y EFICIENCIA
#
#  Las secciones 3 y 4 descomponen el tiempo en trabajo util, DESBALANCEO y
#  SINCRONIZACION cuando los binarios estan instrumentados: los fuentes
#  cronometran cada rango por separado y reducen con MPI_MAX, MPI_MIN y
#  MPI_SUM, de modo que la causa del desempeno se MIDE y no se infiere por
#  eliminacion. Esos binarios imprimen 10 campos CSV en vez de 7; el script
#  acepta los dos formatos y con 7 avisa de que falta la descomposicion.
#
#  Variables de entorno (todas opcionales):
#      BIN=...              carpeta de los binarios (se autodetecta)
#      SUF=_n               sufijo de los binarios (se autodetecta con y sin él)
#      NODOS=head:1,wn1:1,wn2:1,wn3:1
#      SEC=1,2,3,4          secciones a ejecutar
#      REPS_N=3             repeticiones del barrido en N
#      REPS_P=5             repeticiones del escalado
#      PLIST="1 2 3 4"      valores de P (añade 8 para probar SMT: 2 por nodo)
#      N_DART=400000000     N fijo del escalado, dartboard
#      N_NEED=100000000     N fijo del escalado, needles
#      MPI_EXTRA=""         banderas extra para mpirun
#      ESTILO=              forzar estilo de banderas: mpich | openmpi | simple
#
#  La sección 3 reproduce exactamente el formato de tabla de las corridas
#  históricas (src/RESULTADO.txt y src/RESULTADOS_MEJORADOS.txt), para poder
#  comparar fila a fila; lo demás es nuevo.
# =============================================================================
set -euo pipefail
export LC_ALL=C

BIN=${BIN:-}
SUF=${SUF-_n}
NODOS=${NODOS:-head:1,wn1:1,wn2:1,wn3:1}
SEC=${SEC:-1,2,3,4}
REPS_N=${REPS_N:-3}
REPS_P=${REPS_P:-5}
PLIST=${PLIST:-1 2 3 4}
N_DART=${N_DART:-400000000}
N_NEED=${N_NEED:-100000000}
MPI_EXTRA=${MPI_EXTRA:-}
ESTILO=${ESTILO:-}
MUESTRAS=(1000000 2000000 5000000 10000000 20000000 40000000 60000000 80000000)
SEMILLA_BASE=42

TRABAJO=$(mktemp -d); trap 'rm -rf "$TRABAJO"' EXIT

titulo() { printf '\n==============================================================\n %s\n==============================================================\n' "$1"; }
sub()    { printf '\n--- %s ---\n' "$1"; }
hacer()  { printf '%s' ",$SEC," | grep -q ",$1," ; }

# Lista de nombres de nodo sin el ":slots"
read -r -a HOSTS <<< "$(printf '%s' "$NODOS" | tr ',' ' ' | sed 's/:[0-9]*//g')"
NNODOS=${#HOSTS[@]}

# =============================================================================
#  Localizacion automatica de fuentes y binarios
#  Funciona desde ~/montecarlo, ~/montecarlo/src o ~/montecarlo/scripts.
# =============================================================================
AQUI=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
ROOT=${ROOT:-$(cd -- "$AQUI/.." && pwd)}
CANDIDATOS_BIN=(${BIN:+"$BIN"} "$ROOT/bin" "$ROOT" "$ROOT/src" "$PWD/bin" "$PWD" "$PWD/../bin" "$AQUI")
CANDIDATOS_SRC=("$ROOT/src" "$ROOT" "$PWD" "$PWD/../src" "$AQUI/../src")

SRCDIR=''
for d in "${CANDIDATOS_SRC[@]}"; do
    if [[ -f "$d/dartboard_mpi.c" && -f "$d/needles_mpi.c" && -f "$d/nucleos.h" && -f "$d/comun.h" ]]; then
        SRCDIR=$(cd -- "$d" && pwd); break
    fi
done

BINDIR=''; SUFIJO=''
for d in "${CANDIDATOS_BIN[@]}"; do
    [[ -d "$d" ]] || continue
    for s in "$SUF" '' '_n'; do
        if [[ -x "$d/dartboard_mpi$s" && -x "$d/needles_mpi$s" ]]; then
            BINDIR=$(cd -- "$d" && pwd); SUFIJO=$s; break 2
        fi
    done
done

if [[ -z "$BINDIR" ]]; then
    if [[ -n "$SRCDIR" ]] && command -v mpicc >/dev/null 2>&1; then
        BINDIR=${BIN:-$ROOT/bin}; SUFIJO=${SUF:-_n}
        mkdir -p "$BINDIR"; BINDIR=$(cd -- "$BINDIR" && pwd)
        printf '\nNo encontre los binarios; los compilo desde %s\n' "$SRCDIR"
        for a in dartboard needles; do
            printf '  mpicc -D_POSIX_C_SOURCE=200809L -O2 -o %s/%s_mpi%s %s/%s_mpi.c -lm\n' \
                "$BINDIR" "$a" "$SUFIJO" "$SRCDIR" "$a"
            ( cd -- "$SRCDIR" && mpicc -D_POSIX_C_SOURCE=200809L -O2 -Wall -Wextra -std=c11 \
                -o "$BINDIR/${a}_mpi$SUFIJO" "${a}_mpi.c" -lm )
        done
        echo '  Compilacion correcta. Copia los binarios al MISMO directorio'
        echo '  absoluto en los demas nodos antes de medir:'
        for h in "${HOSTS[@]}"; do
            [[ "$h" == "$(hostname)" ]] && continue
            printf '    ssh %s "mkdir -p %s" && scp %s/*_mpi%s %s:%s/\n' \
                "$h" "$BINDIR" "$BINDIR" "$SUFIJO" "$h" "$BINDIR"
        done
    else
        printf '\nNo encuentro los binarios MPI ni puedo compilarlos.\n\n' >&2
        printf 'Directorio actual : %s\n' "$PWD" >&2
        printf 'Script en         : %s\n' "$AQUI" >&2
        printf 'Raiz deducida     : %s\n' "$ROOT" >&2
        printf 'Fuentes           : %s\n' "${SRCDIR:-NO ENCONTRADAS (hacen falta dartboard_mpi.c, needles_mpi.c, nucleos.h y comun.h juntos)}" >&2
        printf 'mpicc             : %s\n\n' "$(command -v mpicc || echo 'no instalado')" >&2
        printf 'Busque dartboard_mpi[_n] y needles_mpi[_n] ejecutables en:\n' >&2
        for d in "${CANDIDATOS_BIN[@]}"; do
            printf '  %-30s %s\n' "$d" "$( [[ -d $d ]] && echo "existe" || echo 'no existe' )" >&2
        done
        printf '\nIndica la ruta a mano:  BIN=/ruta/con/binarios bash %s\n' "$0" >&2
        printf 'O localizalos con:      find ~ -name "*_mpi*" -type f -perm -u+x\n' >&2
        exit 1
    fi
fi
SUF=$SUFIJO
BIN=$BINDIR
PROG_DART="dartboard_mpi$SUF"
PROG_NEED="needles_mpi$SUF"

# =============================================================================
#  Deteccion del lanzador MPI y de su sintaxis de colocacion
#
#  Las banderas de mpirun NO son parte del estandar MPI: cada implementacion
#  tiene las suyas. Aqui se detecta la implementacion y se PRUEBAN las
#  combinaciones hasta encontrar una que coloque P rangos donde se pide.
# =============================================================================
LANZADOR=${LANZADOR:-}
if [[ -z "$LANZADOR" ]]; then
    for c in mpirun mpiexec; do command -v "$c" >/dev/null 2>&1 && { LANZADOR=$c; break; }; done
fi
[[ -n "$LANZADOR" ]] || { echo 'No hay mpirun ni mpiexec en el PATH.' >&2; exit 1; }

if command -v mpichversion >/dev/null 2>&1; then
    IMPL_MPI=$(mpichversion 2>/dev/null | sed -n 's/^MPICH Version: *//p' | head -1)
    IMPL_MPI="MPICH ${IMPL_MPI:-(version desconocida)}"
    IMPL=mpich
elif command -v ompi_info >/dev/null 2>&1; then
    IMPL_MPI="Open MPI $(ompi_info --version 2>/dev/null | sed -n 's/.*v//p' | head -1)"
    IMPL=openmpi
else
    IMPL_MPI=$("$LANZADOR" --version 2>&1 | head -1)
    case $(printf '%s' "$IMPL_MPI" | tr 'A-Z' 'a-z') in
        *"open mpi"*|*open-mpi*) IMPL=openmpi ;;
        *hydra*|*mpich*|*intel*) IMPL=mpich ;;
        *)                       IMPL=desconocida ;;
    esac
fi
[[ -z "$ESTILO" ]] || IMPL=$ESTILO

# Procesos por nodo que hacen falta para P rangos
ppn_para() { local p=$1; if (( p <= NNODOS )); then echo 1; else echo $(( (p + NNODOS - 1) / NNODOS )); fi; }

# Lista de hosts: solo los que se usan, con el formato de cada implementacion
hosts_coma() {  # head,wn1,...   (MPICH)
    local p=$1 n=$NNODOS sep='' i
    (( p >= NNODOS )) || n=$p
    for ((i=0;i<n;i++)); do printf '%s%s' "$sep" "${HOSTS[i]}"; sep=','; done
}
hosts_slots() { # head:1,wn1:1,...   (Open MPI)
    local p=$1 ppn=$2 n=$NNODOS sep='' i
    (( p >= NNODOS )) || n=$p
    for ((i=0;i<n;i++)); do printf '%s%s:%d' "$sep" "${HOSTS[i]}" "$ppn"; sep=','; done
}

# Plantilla de banderas. $1 = nombre del estilo, $2 = P
banderas() {
    local e=$1 p=$2 ppn afin
    ppn=$(ppn_para "$p")
    afin=core; (( ppn == 1 )) || afin=hwthread
    case $e in
        mpich)        printf -- '-ppn %d -hosts %s -bind-to %s' "$ppn" "$(hosts_coma "$p")" "$afin" ;;
        mpich_sinbind) printf -- '-ppn %d -hosts %s' "$ppn" "$(hosts_coma "$p")" ;;
        mpich_f)      printf -- '-f %s -ppn %d' "$TRABAJO/hostfile.$ppn" "$ppn" ;;
        openmpi)      printf -- '--host %s --map-by ppr:%d:node --bind-to %s%s' \
                          "$(hosts_slots "$p" "$ppn")" "$ppn" "$afin" \
                          "$( (( ppn == 1 )) || printf ' --use-hwthread-cpus' )" ;;
        openmpi_sinbind) printf -- '--host %s --map-by ppr:%d:node' "$(hosts_slots "$p" "$ppn")" "$ppn" ;;
        simple)       printf -- '-hosts %s' "$(hosts_coma "$p")" ;;
        simple_omp)   printf -- '--host %s' "$(hosts_slots "$p" "$ppn")" ;;
        ninguno)      printf '' ;;
    esac
}

# Prueba una combinacion lanzando `hostname` y exigiendo P lineas de salida
probar_estilo() {
    local e=$1 p=$2 ppn salida
    ppn=$(ppn_para "$p")
    printf '%s:%d\n' "${HOSTS[@]/%/}" > /dev/null 2>&1 || true
    : > "$TRABAJO/hostfile.$ppn"
    for h in "${HOSTS[@]}"; do printf '%s:%d\n' "$h" "$ppn" >> "$TRABAJO/hostfile.$ppn"; done
    salida=$("$LANZADOR" -np "$p" $(banderas "$e" "$p") $MPI_EXTRA hostname 2>&1) || return 1
    [[ $(printf '%s\n' "$salida" | grep -c .) -eq $p ]] || return 1
    printf '%s\n' "$salida" > "$TRABAJO/mapa.$p"
    return 0
}

declare -A ESTILO_DE=()
# Orden de preferencia segun la implementacion detectada
case $IMPL in
    mpich)   ORDEN=(mpich mpich_sinbind mpich_f simple openmpi openmpi_sinbind simple_omp ninguno) ;;
    openmpi) ORDEN=(openmpi openmpi_sinbind simple_omp mpich mpich_sinbind mpich_f simple ninguno) ;;
    *)       ORDEN=(mpich mpich_sinbind openmpi openmpi_sinbind mpich_f simple simple_omp ninguno) ;;
esac

# Memoria del estilo que funciona, UNA vez por ppn.
#
# El cache NO puede ser una variable de shell: elegir_estilo se invoca siempre
# dentro de $(...), es decir en un subshell, y toda asignacion se pierde al
# volver. Con la version anterior probar_estilo se relanzaba en CADA medicion:
# con PLIST="1 2 3 4", REPS_P=5 y 2 programas son cientos de mpirun de sobra.
# El cache va a disco, que si sobrevive al subshell.
elegir_estilo() {  # $1 = P
    local p=$1 ppn e cache
    ppn=$(ppn_para "$p")
    cache="$TRABAJO/estilo.$ppn"
    if [[ -s "$cache" ]]; then cat -- "$cache"; return 0; fi
    for e in "${ORDEN[@]}"; do
        if probar_estilo "$e" "$p"; then
            printf '%s' "$e" > "$cache"; printf '%s' "$e"; return 0
        fi
    done
    printf '\nNinguna combinacion de banderas de colocacion funciona para P=%d.\n' "$p" >&2
    printf 'Implementacion detectada: %s (%s)\n' "$IMPL_MPI" "$IMPL" >&2
    printf 'Prueba a mano y dime cual funciona:\n' >&2
    for e in "${ORDEN[@]}"; do
        printf '  %s -np %d %s hostname\n' "$LANZADOR" "$p" "$(banderas "$e" "$p")" >&2
    done
    exit 1
}

# medir PROGRAMA VARIANTE N P SEMILLA -> "PI ERROR TIEMPO" (punto decimal)
#
# La fila CSV se identifica por su ESTRUCTURA, nunca por el nombre del binario.
# Tres fallos reales del cluster lo exigen:
#   1. El archivo puede llamarse dartboard_mpi_n, pero el programa imprime su
#      nombre INTERNO dartboard_mpi, fijo en el fuente. Comparar el campo 1
#      contra el nombre del archivo aborta en la PRIMERA medicion (seccion 2a).
#   2. Un binario desactualizado puede imprimir desde todos los rangos y no
#      solo desde el 0: llegan P filas y exigir exactamente una aborta.
#   3. mpirun, el hipervisor o el shell pueden colar avisos en stdout/stderr.
# Se acepta la fila de 7 campos cuyos campos 2, 3 y 4 son la variante, el P y
# el N pedidos. Varias filas identicas se deduplican; si solo difieren en el
# tiempo se toma el MAXIMO, que es el coste real del paso paralelo porque lo
# fija el rango mas lento. Si difieren en pi, la salida es ambigua y se aborta.
medir() {
    local prog=$1 var=$2 n=$3 p=$4 sem=$5 salida est linea nfilas pi err t
    local -a cmd
    est=$(elegir_estilo "$p")
    cmd=("$LANZADOR" -np "$p" $(banderas "$est" "$p") $MPI_EXTRA
         "$BIN/$prog" -n "$n" -s "$sem" -v "$var" -c)
    if ! salida=$("${cmd[@]}" 2>&1); then
        printf '\nERROR ejecutando %s con P=%s N=%s\n  %s\n%s\n' \
            "$prog" "$p" "$n" "${cmd[*]}" "$salida" >&2
        exit 1
    fi

    nfilas=$(printf '%s\n' "$salida" | awk -F';' -v v="$var" -v p="$p" -v n="$n" \
        '(NF==7 || NF==10) && $2==v && $3+0==p+0 && $4+0==n+0' | wc -l)

    if (( nfilas == 0 )); then
        printf '\nNo hay ninguna fila CSV valida de %s (P=%s N=%s variante=%s).\n' \
            "$prog" "$p" "$n" "$var" >&2
        printf 'Comando:\n  %s\n' "${cmd[*]}" >&2
        printf 'Salida recibida, campo a campo:\n' >&2
        printf '%s\n' "$salida" | awk -F';' \
            '{printf "  [%d] NF=%d  c1=%s  c2=%s  c3=%s  c4=%s\n", NR, NF, $1, $2, $3, $4}' >&2
        printf 'Esperaba NF=7 (binario antiguo) o NF=10 (instrumentado) con\nc2=%s  c3=%s  c4=%s.\n' "$var" "$p" "$n" >&2
        printf 'Si NF no es 7 ni 10, el binario de este nodo no corresponde al\n' >&2
        printf 'repositorio: recompilalo y reparte la copia a los %d nodos.\n' "$NNODOS" >&2
        exit 1
    fi

    if (( nfilas > 1 )) && [[ ! -e "$TRABAJO/aviso_filas" ]]; then
        : > "$TRABAJO/aviso_filas"
        printf '\nAVISO: %s devolvio %s filas CSV para UNA sola medicion.\n' "$prog" "$nfilas" >&2
        printf '  El fuente del repositorio solo imprime desde el rango 0, asi que el\n' >&2
        printf '  binario de este nodo esta desactualizado. Se toma el tiempo MAXIMO\n' >&2
        printf '  entre filas (el del rango mas lento) y se continua. Este aviso sale\n' >&2
        printf '  una sola vez, pero conviene recompilar antes de dar datos por buenos.\n' >&2
    fi

    linea=$(printf '%s\n' "$salida" | awk -F';' -v v="$var" -v p="$p" -v n="$n" '
        (NF==7 || NF==10) && $2==v && $3+0==p+0 && $4+0==n+0 {
            k = $5 ";" $6
            t = $7; gsub(/,/, ".", t)
            if (!(k in tmax) || t+0 > tmax[k]) { tmax[k] = t+0; fila[k] = $0 }
        }
        END {
            d = 0; for (k in fila) d++
            if (d != 1) exit 3
            for (k in fila) print fila[k]
        }') || {
        printf '\nSalida ambigua de %s (P=%s N=%s): varias filas con pi distinto.\n' \
            "$prog" "$p" "$n" >&2
        printf '%s\n' "$salida" >&2
        exit 1
    }

    IFS=';' read -r _ _ _ _ pi err t tmax tmin tmed <<< "$linea"
    # Un binario sin instrumentar (7 campos) deja los tres ultimos vacios:
    # se devuelve '-' para que quien llame sepa que no hay descomposicion.
    # Normaliza a punto decimal y marca con '-' lo que el binario no dio.
    tmax=${tmax//,/.}; tmin=${tmin//,/.}; tmed=${tmed//,/.}
    printf '%s %s %s %s %s %s\n' "${pi//,/.}" "${err//,/.}" "${t//,/.}" "${tmax:--}" "${tmin:--}" "${tmed:--}"
}

mediana() { printf '%s\n' "$@" | sort -g | awk '{v[NR]=$1} END{print (NR%2)?v[(NR+1)/2]:(v[NR/2]+v[NR/2+1])/2}'; }

titulo 'INFORME RETO 3 - MONTE CARLO PI CON MPI'
printf 'Fecha (UTC)   : %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
printf 'Lanzado desde : %s\n' "$(hostname)"
printf 'Nodos (slots) : %s   (%d nodos)\n' "$NODOS" "$NNODOS"
printf 'Secciones     : %s\n' "$SEC"
printf 'Implementacion: %s   lanzador: %s\n' "$IMPL_MPI" "$(command -v "$LANZADOR")"
printf 'Binarios      : %s/%s  %s/%s\n' "$BIN" "$PROG_DART" "$BIN" "$PROG_NEED"
printf 'Fuentes       : %s\n' "${SRCDIR:-no localizadas (no afecta a la medicion)}"

EST1=$(elegir_estilo "$NNODOS")
printf 'Colocacion    : estilo "%s" -> %s -np %d %s\n' \
    "$EST1" "$LANZADOR" "$NNODOS" "$(banderas "$EST1" "$NNODOS")"

# =============================================================================
#  1. ENTORNO
# =============================================================================
if hacer 1; then
titulo '1. ENTORNO DE EJECUCION'

sub 'Mapa de procesos (evidencia de ejecucion multinodo)'
if [[ -s "$TRABAJO/mapa.$NNODOS" ]]; then
    sort "$TRABAJO/mapa.$NNODOS" | uniq -c | awk '{printf "  %s rango(s) en %s\n", $1, $2}'
    DISTINTOS=$(sort -u "$TRABAJO/mapa.$NNODOS" | grep -c . || true)
    printf '  => %d maquina(s) FISICA(s) distinta(s) para %d rangos. ' "$DISTINTOS" "$NNODOS"
    if (( DISTINTOS >= 3 )); then echo 'CUMPLE el minimo de 3 nodos del reto.'
    else echo 'NO CUMPLE el minimo de 3 nodos: revisa los hosts y el SSH.'; fi
else
    echo '  No se pudo obtener el mapa de procesos.'
fi

sub 'Identidad de los binarios medidos (SHA-256)'
sha256sum "$BIN/$PROG_DART" "$BIN/$PROG_NEED" 2>/dev/null \
    || md5sum "$BIN/$PROG_DART" "$BIN/$PROG_NEED" 2>/dev/null \
    || echo '  (sin sha256sum/md5sum disponibles)'

sub 'Versiones en el nodo lanzador'
printf '  %-11s: %s\n' 'MPI' "$IMPL_MPI"
for h in mpicc gcc; do
    if command -v "$h" >/dev/null 2>&1; then printf '  %-11s: %s\n' "$h" "$("$h" --version 2>&1 | head -1)"
    else printf '  %-11s: no encontrado\n' "$h"; fi
done
printf '  %-11s: %s\n' 'libmpi' "$(ldd "$BIN/$PROG_DART" 2>/dev/null | awk '/mpi/{print $1; exit}')"
printf '  %-11s: %s\n' 'kernel' "$(uname -srm)"

sub 'Inventario por nodo (CPU, RAM, compilador, instancia EC2)'
cat > "$TRABAJO/inventario.sh" <<'REMOTO'
L=$(LC_ALL=C lscpu 2>/dev/null)
dato() { printf '%s' "$L" | sed -n "s/^$1: *//p" | head -1; }
MHZ=$(dato 'CPU max MHz'); [ -n "$MHZ" ] || MHZ=$(awk '/cpu MHz/{printf "%.0f (actual)", $4; exit}' /proc/cpuinfo 2>/dev/null)
TK=$(curl -s -m 2 -X PUT http://169.254.169.254/latest/api/token \
        -H 'X-aws-ec2-metadata-token-ttl-seconds: 60' 2>/dev/null)
meta() {
    if [ -n "$TK" ]; then curl -s -m 2 -H "X-aws-ec2-metadata-token: $TK" \
        "http://169.254.169.254/latest/meta-data/$1" 2>/dev/null
    else curl -s -m 2 "http://169.254.169.254/latest/meta-data/$1" 2>/dev/null; fi
}
printf '    hostname   : %s\n' "$(hostname)"
printf '    modelo CPU : %s\n' "$(dato 'Model name')"
printf '    topologia  : %s vCPU, %s nucleo(s)/socket, %s hilo(s)/nucleo\n' \
    "$(nproc 2>/dev/null)" "$(dato 'Core(s) per socket')" "$(dato 'Thread(s) per core')"
printf '    MHz        : %s\n' "${MHZ:-n/d}"
printf '    cache L1d/L2/L3 : %s / %s / %s\n' "$(dato 'L1d cache')" "$(dato 'L2 cache')" "$(dato 'L3 cache')"
printf '    RAM        : %s\n' "$(free -h 2>/dev/null | awk '/^Mem:/{print $2}')"
printf '    kernel     : %s\n' "$(uname -sr)"
printf '    gcc        : %s\n' "$(gcc --version 2>/dev/null | head -1)"
printf '    steal time : %s %% (0 = sin vecino ruidoso en este instante)\n' \
    "$(vmstat 1 2 2>/dev/null | tail -1 | awk '{print $16}')"
printf '    carga      : %s\n' "$(cut -d' ' -f1-3 /proc/loadavg 2>/dev/null)"
printf '    tipo EC2   : %s\n' "$(meta instance-type || echo n/d)"
printf '    id EC2     : %s\n' "$(meta instance-id || echo n/d)"
printf '    zona EC2   : %s\n' "$(meta placement/availability-zone || echo n/d)"
printf 'MODELO=%s\n' "$(dato 'Model name')"
printf 'KERNEL=%s\n' "$(uname -sr)"
REMOTO
: > "$TRABAJO/modelos.txt"; : > "$TRABAJO/kernels.txt"
for h in "${HOSTS[@]}"; do
    printf '\n  [%s]\n' "$h"
    if ssh -o BatchMode=yes -o ConnectTimeout=8 "$h" bash -s < "$TRABAJO/inventario.sh" \
            > "$TRABAJO/inv.$h" 2>/dev/null; then
        grep -vE '^(MODELO|KERNEL)=' "$TRABAJO/inv.$h"
        sed -n 's/^MODELO=//p' "$TRABAJO/inv.$h" >> "$TRABAJO/modelos.txt"
        sed -n 's/^KERNEL=//p' "$TRABAJO/inv.$h" >> "$TRABAJO/kernels.txt"
    else
        echo '    (sin acceso SSH a este nodo)'
    fi
done

if [[ -s "$TRABAJO/modelos.txt" ]]; then
    NMOD=$(sort -u "$TRABAJO/modelos.txt" | grep -c . || true)
    sub 'Homogeneidad del cluster'
    sort "$TRABAJO/modelos.txt" | uniq -c | awk '{c=$1; $1=""; printf "  %d nodo(s): %s\n", c, substr($0,2)}'
    if (( NMOD > 1 )); then
        echo '  ATENCION: el cluster NO es homogeneo. Con reparto estatico e igual'
        echo '  (N/P por rango) el tiempo paralelo es el MAXIMO entre rangos, asi que'
        echo '  el nodo mas lento marca el ritmo y la eficiencia baja aunque no haya'
        echo '  comunicacion. Es una causa REAL de speedup sublineal: menciónala en el'
        echo '  documento y, como trabajo futuro, un reparto ponderado por rendimiento.'
    else
        echo '  CPU homogenea: el reparto estatico e igual es la decision correcta.'
    fi

    # El veredicto de arriba solo mira el MODELO DE CPU. Un kernel distinto
    # entre nodos cambia las mitigaciones de Spectre/Meltdown y el
    # planificador, y puede costar puntos de eficiencia sin que la CPU
    # difiera. Hay que verlo antes de atribuir la perdida a la red o a los
    # creditos de CPU.
    if [[ -s "$TRABAJO/kernels.txt" ]]; then
        NKER=$(sort -u "$TRABAJO/kernels.txt" | grep -c . || true)
        sort "$TRABAJO/kernels.txt" | uniq -c \
            | awk '{c=$1; $1=""; printf "  %d nodo(s): kernel %s\n", c, substr($0,2)}'
        if (( NKER > 1 )); then
            echo '  ATENCION: los nodos NO comparten version de kernel. No invalida la'
            echo '  medicion, pero es una asimetria real del cluster: registrala en el'
            echo '  documento y, si la eficiencia sale baja, descartala primero'
            echo '  igualando los kernels (apt full-upgrade y reinicio en todos).'
        else
            echo '  Kernel identico en todos los nodos.'
        fi
    fi
fi
echo
echo '  NOTA: si el tipo EC2 es t2/t3 (instancias rafaga), registra tambien'
echo '  CPUCreditBalance antes y despues desde CloudWatch. El agotamiento de'
echo '  creditos en UN solo nodo hunde el speedup, por la misma razon del maximo.'
fi

# =============================================================================
#  2. VALIDACION
# =============================================================================
if hacer 2; then
titulo '2. VALIDACION DE CORRECCION Y ROBUSTEZ'

sub 'a) Reparto con residuo: N no divisible por P'
echo '   Los 8 tamanos del barrido son multiplos de 4, asi que la rama'
echo '   n_local = N/P + (rank < N%P) nunca se ejercita. N=1000003 si la usa.'
for prog_var in "$PROG_DART double" "$PROG_NEED sin"; do
    set -- $prog_var
    R=$(medir "$1" "$2" 1000003 4 "$SEMILLA_BASE")
    echo "$R" | awk -v p="$1" -v n=1000003 '{
        c = (p ~ /needles/) ? n/$1 : $1*n/4
        d = c - int(c+0.5); if (d<0) d=-d
        printf "   %-18s PI=%.10f  conteo implicito=%.4f  -> %s\n", p, $1, c,
            (d<1e-3 ? "ENTERO EXACTO: ninguna muestra perdida ni duplicada" : "ERROR: el reparto no suma N")
    }'
done

sub 'b) Determinismo: misma semilla y mismo P deben dar el MISMO pi'
for prog_var in "$PROG_DART double" "$PROG_NEED sin"; do
    set -- $prog_var
    A=$(medir "$1" "$2" 10000000 4 "$SEMILLA_BASE" | awk '{print $1}')
    B=$(medir "$1" "$2" 10000000 4 "$SEMILLA_BASE" | awk '{print $1}')
    if [[ "$A" == "$B" ]]; then printf '   %-18s pi=%s en dos corridas -> REPRODUCIBLE\n' "$1" "$A"
    else printf '   %-18s %s != %s -> NO REPRODUCIBLE (revisar siembra por rango)\n' "$1" "$A" "$B"; fi
done

sub 'c) Independencia de los flujos aleatorios: distinto P da distinto muestreo'
echo '   Con saltos de 2^128 por rango, cambiar P cambia el conjunto de muestras.'
echo '   Que P=1 y P=4 NO coincidan es lo esperado, no un error.'
P1=$(medir "$PROG_DART" double 10000000 1 "$SEMILLA_BASE" | awk '{print $1}')
P4=$(medir "$PROG_DART" double 10000000 4 "$SEMILLA_BASE" | awk '{print $1}')
printf '   dartboard N=10M  P=1 -> %s   P=4 -> %s\n' "$P1" "$P4"
awk -v a="$P1" -v b="$P4" 'BEGIN{
    pi=atan2(0,-1); ea=a-pi; if(ea<0)ea=-ea; eb=b-pi; if(eb<0)eb=-eb
    s=sqrt((4*pi-pi*pi)/1e7)
    printf "   errores: %.3e (%.2f sigma) y %.3e (%.2f sigma); sigma teorica = %.3e\n", ea, ea/s, eb, eb/s, s
    printf "   %s\n", (a==b ? "ATENCION: identicos; los flujos NO dependen del rango" : "Distintos, como debe ser.")}'

sub 'd) Robustez: Needles con cero cruces no debe inventar pi=0'
EST=$(elegir_estilo 1)
if SAL=$("$LANZADOR" -np 1 $(banderas "$EST" 1) $MPI_EXTRA \
        "$BIN/$PROG_NEED" -n 1 -s 1 -v sin -c 2>&1); then
    printf '   ATENCION: termino con exito y devolvio: %s\n' "$SAL"
else
    printf '   Termino con error, como debe. Mensaje: %s\n' "$(printf '%s' "$SAL" | head -1)"
fi

sub 'e) Linea base serial, si esta compilada'
if [[ -x "$BIN/dartboard_serial" ]]; then
    "$BIN/dartboard_serial" -n 10000000 -s "$SEMILLA_BASE" -v double -c
    echo '   (compara su pi con el de MPI P=1: mismo nucleo y misma semilla)'
else
    echo '   No hay bin/dartboard_serial en este nodo. El escalado de la seccion 4'
    echo '   usa MPI P=1 como linea base, lo que da SPEEDUP RELATIVO: es el'
    echo '   estandar en estudios de escalado y aisla el efecto del paralelismo,'
    echo '   porque compara el MISMO binario consigo mismo. Para speedup absoluto:'
    echo '     gcc -D_POSIX_C_SOURCE=200809L -O2 -o bin/dartboard_serial src/dartboard_serial.c -lm'
fi
fi

# =============================================================================
#  3. BARRIDO EN N  (P = 4)
# =============================================================================
if hacer 3; then
titulo '3. TIEMPO FRENTE A N  (P = 4, un rango por nodo)'
echo "Repeticiones: $REPS_N   Semillas: $((SEMILLA_BASE+1))..$((SEMILLA_BASE+REPS_N))"
echo 'ADVERTENCIA METODOLOGICA: la misma semilla se reutiliza en los 8 tamanos,'
echo 'asi que el resultado a N=1M es un PREFIJO del de N=80M. Las filas de una'
echo 'misma repeticion NO son observaciones independientes: no calcules RMSE'
echo 'sobre ellas como si lo fueran.'

for prog_var in "$PROG_DART double" "$PROG_NEED sin"; do
    set -- $prog_var; PROG=$1; VAR=$2
    : > "$TRABAJO/fit.$PROG"
    printf '\n##############################################\n PROGRAMA: %s\n VARIANTE: %s\n##############################################\n' "$PROG" "$VAR"
    printf '\n%-12s %-8s %-15s %-15s %-15s\n' MUESTRAS REP. PI ERROR 'TIEMPO(s)'
    for N in "${MUESTRAS[@]}"; do
        TS=(); ES=(); XS=(); MS=()
        for REP in $(seq 1 "$REPS_N"); do
            read -r PI ERR T TMAX TMIN TMED <<< "$(medir "$PROG" "$VAR" "$N" 4 $((SEMILLA_BASE+REP)))"
            printf '%-12s %-8s %-15s %-15s %-15s\n' "$N" "$REP" "${PI//./,}" "${ERR//./,}" "${T//./,}"
            TS+=("$T"); ES+=("$ERR")
            [[ "$TMAX" != - ]] && XS+=("$TMAX")
            [[ "$TMED" != - ]] && MS+=("$TMED")
        done
        MED=$(mediana "${TS[@]}")
        MIN=$(printf '%s\n' "${TS[@]}" | sort -g | head -1)
        MAX=$(printf '%s\n' "${TS[@]}" | sort -g | tail -1)
        EMED=$(printf '%s\n' "${ES[@]}" | awk '{s+=$1} END{printf "%.6e", s/NR}')
        # Medianas de los tiempos por rango; '-' si el binario no los da.
        MEDX='-'; MEDM='-'
        (( ${#XS[@]} )) && MEDX=$(mediana "${XS[@]}")
        (( ${#MS[@]} )) && MEDM=$(mediana "${MS[@]}")
        printf '%s %s %s %s %s %s %s\n' "$N" "$MED" "$MIN" "$MAX" "$EMED" "$MEDX" "$MEDM" \
            >> "$TRABAJO/fit.$PROG"
        echo '------------------------------------------------'
    done

    sub "Resumen y ajuste: $PROG"
    awk -v p="$PROG" -v af="$TRABAJO/a.$PROG" '
    BEGIN{ pi=atan2(0,-1); P=4
           printf "%-12s %-11s %-11s %-9s %-13s %-11s %-8s %-9s %-8s\n", \
                  "N","MEDIANA(s)","DISPERS.%","Mmues/s","ns/mues/proc","err/sigma", \
                  "UTIL.%","DESBAL.%","SINCR.%"
           var = (p ~ /needles/) ? pi*pi*(pi-1) : 4*pi-pi*pi }
    { n=$1; med=$2; mn=$3; mx=$4; em=$5; tx=$6; tm=$7
      sig=sqrt(var/n)
      printf "%-12d %-11.6f %-11.1f %-9.1f %-13.2f %-11.2f", \
             n, med, 100*(mx-mn)/mn, n/med/1e6, med/(n/P)*1e9, em/sig
      # Descomposicion MEDIDA: util + desbalanceo + sincronizacion = 100 %
      if (tx != "-" && tm != "-" && med > 0) {
        util=100*tm/med; desb=100*(tx-tm)/med; sinc=100*(med-tx)/med
        printf " %-8.2f %-9.2f %-8.2f\n", util, desb, sinc
        ssinc += med-tx; nsinc++
        if (nsinc==1 || med-tx < sincmin) sincmin = med-tx
        if (nsinc==1 || med-tx > sincmax) sincmax = med-tx
        sdesb += desb
      } else printf " %-8s %-9s %-8s\n", "n/d", "n/d", "n/d"
      N[++k]=n; T[k]=med; sx+=n; sy+=med; sxx+=n*n; sxy+=n*med
      if (100*(mx-mn)/mn > 25) atip = atip sprintf("    N=%d: dispersion %.0f%% (min %.6f, max %.6f)\n", n, 100*(mx-mn)/mn, mn, mx) }
    END{ b=(k*sxy-sx*sy)/(k*sxx-sx*sx); a=(sy-b*sx)/k; my=sy/k
         for(i=1;i<=k;i++){ e=T[i]-(a+b*N[i]); ss+=e*e; tt+=(T[i]-my)*(T[i]-my) }
         printf "\n  Ajuste T(N) = a + b*N por minimos cuadrados sobre las medianas:\n"
         printf "    a = %.1f us   coste FIJO por ejecucion (barrera + MPI_Reduce), independiente de N\n", a*1e6
         printf "    b = %.3f ns/muestra agregada  =  %.2f ns/muestra y proceso\n", b*1e9, b*1e9*P
         printf "    R^2 = %.6f   %s\n", 1-ss/tt, (1-ss/tt>0.999 ? "=> coste O(N) confirmado y carga bien balanceada" : "=> revisar: hay no linealidad o ruido")
         if (nsinc > 0) {
           printf "\n  VALIDACION INDEPENDIENTE del coste fijo:\n"
           printf "    El ajuste lo INFIERE de la pendiente: a = %.1f us.\n", a*1e6
           printf "    La instrumentacion lo MIDE como t - t_max (barrera + reducciones):\n"
           printf "      media %.1f us sobre %d tamanos, rango %.1f a %.1f us.\n", \
                  1e6*ssinc/nsinc, nsinc, 1e6*sincmin, 1e6*sincmax
           r = (ssinc/nsinc) / a
           if (r > 0.5 && r < 2.0)
             printf "    Coinciden en el mismo orden (medido/ajustado = %.2f): el modelo\n    T = a + b*N queda confirmado por una medida independiente.\n", r
           else
             printf "    NO coinciden (medido/ajustado = %.2f). El coste fijo del ajuste\n    recoge algo mas que barrera y reduccion: no lo llames solo asi.\n", r
           printf "    Desbalanceo medio en este barrido: %.2f %% del tiempo.\n", sdesb/nsinc
         } else
           printf "\n  (binario sin instrumentar: sin descomposicion medida; recompila para tenerla)\n"
         printf "\n  Fraccion del tiempo que se come el coste fijo (a/T):\n"
         for(i=1;i<=k;i++) printf "    N=%-11d %6.2f %%\n", N[i], 100*a/T[i]
         printf "  => El coste fijo solo importa a N pequeno: %.2f %% del tiempo a\n", 100*a/T[1]
         printf "     N=%d y solo %.2f %% a N=%d, y penaliza MAS al algoritmo mas\n", N[1], 100*a/T[k], N[k]
         printf "     rapido. OJO: esta conclusion vale DENTRO de esta seccion (P=4\n"
         printf "     fijo, N variable). NO es la causa de la perdida de eficiencia\n"
         printf "     de la seccion 4, donde N es grande y a/T es despreciable: alli\n"
         printf "     la seccion 4 la descompone con numeros medidos.\n"
         printf "%.12f\n", a > af
         if (atip != "") {
           printf "\n  VALORES ATIPICOS (dispersion > 25%%), reportalos en el documento:\n%s", atip
           printf "  Causa probable: creditos de CPU agotados o steal time del hipervisor.\n"
           printf "  Por esto se reporta MEDIANA y no media: un solo atipico la desplaza.\n"
         } else printf "\n  Sin valores atipicos: toda dispersion por debajo del 25%%.\n" }
    ' "$TRABAJO/fit.$PROG"
done

sub 'Comparacion entre algoritmos a igual N y P=4'
paste "$TRABAJO/fit.$PROG_DART" "$TRABAJO/fit.$PROG_NEED" | awk '
BEGIN{ printf "%-12s %-13s %-13s %-12s\n", "N","dartboard(s)","needles(s)","needles/dart" }
{ printf "%-12d %-13.6f %-13.6f %-12.2f\n", $1, $2, $9, $9/$2; r=$9/$2 }
END{ pi=atan2(0,-1); k=(pi*sqrt(pi-1))/sqrt(4*pi-pi*pi); k=k*k
     printf "\n  Needles tarda %.2f veces lo que Dartboard para igual N y P.\n", r
     printf "  Y necesita %.2f veces MAS muestras para la misma desviacion\n", k
     printf "    (sigma_N/sigma_D)^2 = (%.5f/%.5f)^2, con l=1 y t=2.\n", pi*sqrt(pi-1), sqrt(4*pi-pi*pi)
     printf "  => Coste a IGUAL PRECISION: %.2f x %.2f = %.0f veces.\n", r, k, r*k
     printf "     Es una proyeccion asintotica (coste lineal en N), no una\n"
     printf "     medicion directa a igual precision.\n" }'
fi

# =============================================================================
#  4. ESCALADO FUERTE  (N fijo, P variable)  -> SPEEDUP y EFICIENCIA
# =============================================================================
if hacer 4; then
titulo '4. ESCALADO FUERTE: SPEEDUP Y EFICIENCIA'
echo "N fijo       : dartboard=$N_DART   needles=$N_NEED"
echo "Procesos     : $PLIST   Repeticiones: $REPS_P   Semilla fija: $SEMILLA_BASE"
echo 'Metodologia  : un calentamiento por configuracion, NO registrado; se'
echo '               reporta la mediana; N fijo => escalado FUERTE.'
echo "Colocacion   : 1 rango/nodo hasta P=$NNODOS; por encima, varios rangos por"
echo '               nodo con afinidad a hilo de hardware (SMT).'

for prog_var in "$PROG_DART double $N_DART" "$PROG_NEED sin $N_NEED"; do
    set -- $prog_var; PROG=$1; VAR=$2; N=$3
    : > "$TRABAJO/esc.$PROG"
    printf '\n##############################################\n PROGRAMA: %s\n VARIANTE: %s\n N FIJO  : %s\n##############################################\n' "$PROG" "$VAR" "$N"
    printf '\n%-4s %-6s %-16s %-15s %-13s\n' P REP. PI ERROR 'TIEMPO(s)'
    for P in $PLIST; do
        medir "$PROG" "$VAR" 1000000 "$P" 1 >/dev/null 2>&1 || true   # calentamiento
        TS=(); XS=(); NS=(); MS=()
        for REP in $(seq 1 "$REPS_P"); do
            read -r PI ERR T TMAX TMIN TMED <<< "$(medir "$PROG" "$VAR" "$N" "$P" "$SEMILLA_BASE")"
            printf '%-4s %-6s %-16s %-15s %-13s\n' "$P" "$REP" "${PI//./,}" "${ERR//./,}" "${T//./,}"
            TS+=("$T")
            [[ "$TMAX" != - ]] && XS+=("$TMAX")
            [[ "$TMIN" != - ]] && NS+=("$TMIN")
            [[ "$TMED" != - ]] && MS+=("$TMED")
        done
        MED=$(mediana "${TS[@]}")
        MIN=$(printf '%s\n' "${TS[@]}" | sort -g | head -1)
        MAX=$(printf '%s\n' "${TS[@]}" | sort -g | tail -1)
        IDXMAX=$(printf '%s\n' "${TS[@]}" | awk -v m="$MAX" '$1==m{print NR; exit}')
        MEDX='-'; MEDN='-'; MEDM='-'
        (( ${#XS[@]} )) && MEDX=$(mediana "${XS[@]}")
        (( ${#NS[@]} )) && MEDN=$(mediana "${NS[@]}")
        (( ${#MS[@]} )) && MEDM=$(mediana "${MS[@]}")
        printf '%s %s %s %s %s %s %s %s\n' "$P" "$MED" "$MIN" "$MAX" "${IDXMAX:-0}" \
            "$MEDX" "$MEDN" "$MEDM" >> "$TRABAJO/esc.$PROG"
        echo '------------------------------------------------'
    done

    sub "Speedup y eficiencia: $PROG  (N = $N)"
    awk -v n="$N" -v nn="$NNODOS" -v reps="$REPS_P" \
        -v acoste="$(cat "$TRABAJO/a.$PROG" 2>/dev/null || echo '')" '
    { P[++k]=$1; T[k]=$2; MN[k]=$3; MX[k]=$4; IMX[k]=$5
      TX[k]=$6; TN[k]=$7; TM[k]=$8
      if ($6 != "-" && $8 != "-") inst=1
      if ($1==1) base=$2 }
    END{
      if (base=="") { base=T[1]; bp=P[1] } else bp=1
      printf "%-4s %-12s %-10s %-10s %-9s %-11s %-12s %-14s\n", \
             "P","MEDIANA(s)","DISPERS.%","SPEEDUP","IDEAL","EFIC.(%)","Mmues/s","Mmues/s/rango"
      for(i=1;i<=k;i++){
        s=base/T[i]*bp; e=100*s/P[i]*bp
        disp=100*(MX[i]-MN[i])/T[i]
        printf "%-4d %-12.6f %-10.1f %-10.3f %-9.1f %-11.1f %-12.1f %-14.2f%s\n", \
               P[i], T[i], disp, s, P[i]/bp, e, n/T[i]/1e6, n/T[i]/1e6/P[i], \
               (P[i]+0>nn+0?"   (SMT)":"")
        last_s=s; last_e=e; last_p=P[i]; last_i=i
        porrango[i]=n/T[i]/1e6/P[i]
        if (disp > 25) atip = atip sprintf("    P=%d: dispersion %.0f%% (min %.6f, max %.6f, el lento fue la rep. %d de %d)\n", P[i], disp, MN[i], MX[i], IMX[i], reps)
      }

      # ---- Descomposicion MEDIDA del tiempo, por configuracion ----
      if (inst) {
        printf "\n  Descomposicion MEDIDA del tiempo (medianas de t_max, t_min y t_med\n"
        printf "  por rango; util + desbalanceo + sincronizacion = 100 %%):\n"
        printf "  %-4s %-11s %-11s %-11s %-9s %-10s %-9s %-11s\n", \
               "P","t_med(s)","t_max(s)","t_min(s)","UTIL.%","DESBAL.%","SINCR.%","DISP.RANGOS%"
        for(i=1;i<=k;i++){
          if (TX[i]=="-" || TM[i]=="-") { printf "  %-4d %s\n", P[i], "(sin datos)"; continue }
          printf "  %-4d %-11.6f %-11.6f %-11.6f %-9.2f %-10.2f %-9.2f %-11.2f\n", \
                 P[i], TM[i], TX[i], TN[i], 100*TM[i]/T[i], \
                 100*(TX[i]-TM[i])/T[i], 100*(T[i]-TX[i])/T[i], \
                 (TX[i]>0 ? 100*(TX[i]-TN[i])/TX[i] : 0)
        }
      }

      printf "\n  Linea base: MEDIANA de MPI con P=%d  =>  SPEEDUP RELATIVO.\n", bp
      printf "  Mejor punto medido: P=%d, S=%.3f de %.0f ideal, E=%.1f%%.\n", last_p, last_s, last_p/bp, last_e

      # ---- De donde sale el sobrecoste, con numeros ----
      j=last_i
      printf "\n  DE DONDE SALE EL SOBRECOSTE en el mejor punto (P=%d):\n", last_p
      if (inst && TX[j]!="-" && TM[j]!="-" && base>0) {
        # 1/E = w + d + s, con w el trabajo por rango (1 = ideal), d el
        # desbalanceo y s la sincronizacion, todos normalizados a T(P=1).
        w = P[j]*TM[j]/base
        d = P[j]*(TX[j]-TM[j])/base
        sy= P[j]*(T[j]-TX[j])/base
        printf "    1/E = w + d + s = %.4f   (E = %.1f %%)\n", w+d+sy, 100/(w+d+sy)
        printf "    Sobrecoste total sobre el ideal : %6.2f %%\n", 100*(w+d+sy-1)
        printf "      por trabajo por rango (w-1)   : %6.2f %%  cada rango va mas lento que el rango solo\n", 100*(w-1)
        printf "      por desbalanceo (d)           : %6.2f %%  espera por el rango mas lento\n", 100*d
        printf "      por sincronizacion (s)        : %6.2f %%  barrera inicial + reducciones\n", 100*sy
        printf "    Los tres suman el total por construccion. Esto esta MEDIDO con\n"
        printf "    MPI_MAX/MPI_MIN/MPI_SUM por rango, no inferido por eliminacion.\n"
        if (100*(w-1) > 100*d && 100*(w-1) > 100*sy)
          printf "    DOMINA el trabajo por rango: no es espera ni comunicacion, los\n    rangos mismos van mas lentos. Mira CPU, kernel y creditos por nodo.\n"
        else if (100*d >= 100*sy)
          printf "    DOMINA el desbalanceo: T es el MAXIMO entre rangos y el maximo de\n    P tiempos ruidosos crece con P. Reparto ponderado como trabajo futuro.\n"
        else
          printf "    DOMINA la sincronizacion: sube N para diluirla, o reduce el numero\n    de colectivas.\n"
        if (acoste != "")
          printf "    Contraste: el ajuste de S.3 inferia a = %.1f us; aqui la\n    sincronizacion medida es %.1f us.\n", acoste*1e6, 1e6*(T[j]-TX[j])
      } else {
        perdida = 100*(base>0 ? (P[j]*T[j]/base - 1) : 0)
        printf "    Sobrecoste total sobre el ideal: %.2f %%\n", perdida
        printf "    SIN DESCOMPOSICION: el binario de este nodo no esta instrumentado\n"
        printf "    (7 campos en vez de 10). Recompila los fuentes actuales y repartelos\n"
        printf "    a los %d nodos para separar trabajo, desbalanceo y sincronizacion.\n", nn
        printf "    El rendimiento POR RANGO cae de %.2f a %.2f Mmues/s (-%.1f %%)\n", porrango[1], porrango[k], 100*(porrango[1]-porrango[k])/porrango[1]
      }

      if (atip != "") {
        printf "\n  VALORES ATIPICOS (dispersion > 25%%), reportalos en el documento:\n%s", atip
        printf "  Causa probable: creditos de CPU t3 o steal time del hipervisor.\n"
        printf "  Si el lento es la rep. 1, el calentamiento no basto. Si es otra, es\n"
        printf "  ruido del hipervisor. La MEDIANA los absorbe, pero hay que decirlo.\n"
      } else printf "\n  Sin valores atipicos: toda dispersion por debajo del 25%%.\n"

      if (last_e >= 90)
        printf "\n  INTERPRETACION: eficiencia >= 90%%. El problema es vergonzosamente\n  paralelo, la comunicacion es O(1) bytes y a N grande es despreciable.\n"
      else if (last_e >= 70)
        printf "\n  INTERPRETACION: eficiencia %.0f%%: hay perdida apreciable. Mira la\n  descomposicion de arriba para saber si es trabajo, espera o comunicacion.\n", last_e
      else
        printf "\n  INTERPRETACION: eficiencia %.0f%%, muy baja para un problema sin\n  comunicacion. Sospecha fuerte de un nodo degradado: compara la seccion 1\n  (modelo de CPU y steal time por nodo) y sube N para diluir el coste fijo.\n", last_e
      if (100 - last_e <= 0.5)
        printf "  Eficiencia en el ruido: NO escribas 100.2%% ni hables de speedup\n  superlineal; escribe \"100 %% dentro del error de medicion\".\n"
      printf "  Nota: al cambiar P cambia el conjunto de muestras (saltos 2^128 por\n  rango), por eso pi varia entre filas. El TIEMPO es lo comparable.\n"
    }
    ' "$TRABAJO/esc.$PROG"
done
fi

titulo 'INFORME FINALIZADO'
echo 'Que llevar al documento PDF:'
echo '  S.1  mapa de procesos, hashes y homogeneidad -> infraestructura'
echo '  S.2  reparto, determinismo y 0 cruces        -> correccion y robustez'
echo '  S.3  T vs N, a, b, R^2, a/T                  -> coste fijo frente a N'
echo '       y la validacion del ajuste contra la sincronizacion medida'
echo '  S.4  S(P) con la recta ideal, E(P)           -> aceleracion y eficiencia'
echo '       y el reparto del sobrecoste en trabajo, desbalanceo y sincronizacion'
echo '       (eso ultimo es la respuesta al punto 4 del reto: la CAUSA, medida)'
echo
echo 'Las dos figuras imprescindibles: T vs N, y S(P) con la diagonal S=P.'
echo 'Etiquetalas con algoritmo, variante, N, P, nodos y estadistico.'
echo
printf 'Implementacion MPI usada: %s, banderas "%s".\n' "$IMPL_MPI" "$EST1"
echo 'Las banderas de mpirun no son parte del estandar MPI: el codigo fuente'
echo 'usa MPI puro (MPI_Init, MPI_Reduce, MPI_Wtime) y es portable entre'
echo 'MPICH y Open MPI sin cambios.'
