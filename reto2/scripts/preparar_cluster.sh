#!/usr/bin/env bash
# Ejecutar en head desde la copia revisada, normalmente ~/montecarlo.
# Copia al mismo directorio absoluto en los workers y comprueba los hashes.
set -euo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
read -r -a nodos <<< "${NODOS:-head wn1 wn2 wn3}"
usuario=${SSH_USER:-$(id -un)}
[[ "$ROOT" =~ ^/[A-Za-z0-9_./-]+$ && "$usuario" =~ ^[A-Za-z0-9_-]+$ ]] || {
    echo 'Use una ruta absoluta sin espacios y un usuario SSH valido.' >&2; exit 1;
}
for nodo in "${nodos[@]}"; do
    [[ "$nodo" =~ ^[A-Za-z0-9_.-]+$ ]] || { echo "Host invalido: $nodo" >&2; exit 1; }
done
cd "$ROOT"
salida=${1:-"datos/mpi_preparacion_$(date -u +%Y%m%dT%H%M%SZ)"}
mkdir -p "$(dirname -- "$salida")"
mkdir "$salida"
make -B cluster 2>&1 | tee "$salida/compilacion.log"
files=(src/comun.h src/nucleos.h src/dartboard_serial.c src/needles_serial.c
       src/dartboard_mpi.c src/needles_mpi.c bin/dartboard_serial bin/needles_serial
       bin/dartboard_mpi bin/needles_mpi)
sha256sum "${files[@]}" > "$salida/SHA256SUMS"
sha256sum -c "$salida/SHA256SUMS" > "$salida/hashes_${nodos[0]}.log"
for nodo in "${nodos[@]:1}"; do
    destino="$usuario@$nodo"
    ssh -o BatchMode=yes -o ConnectTimeout=10 "$destino" "mkdir -p '$ROOT/src' '$ROOT/bin' '$ROOT/scripts'"
    scp "$ROOT/src/"*.c "$ROOT/src/"*.h "$destino:$ROOT/src/"
    scp "$ROOT/scripts/"*.py "$ROOT/scripts/"*.sh "$destino:$ROOT/scripts/"
    scp "$ROOT/Makefile" "$destino:$ROOT/"
    scp "$ROOT/bin/dartboard_serial" "$ROOT/bin/needles_serial" \
        "$ROOT/bin/dartboard_mpi" "$ROOT/bin/needles_mpi" "$destino:$ROOT/bin/"
    # El manifiesto se envia por stdin; no se depende de un fichero remoto anterior.
    ssh -o BatchMode=yes "$destino" "cd '$ROOT' && sha256sum -c -" \
        < "$salida/SHA256SUMS" | tee "$salida/hashes_$nodo.log"
done
printf 'Compilacion, copia y hashes: %s/%s\n' "$ROOT" "$salida"
