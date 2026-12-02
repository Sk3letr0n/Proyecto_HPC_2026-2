#!/usr/bin/env bash
# Solo consulta hardware, software, hashes y mapa; no cambia opciones de AWS.
set -euo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
read -r -a nodos <<< "${NODOS:-head wn1 wn2 wn3}"
usuario=${SSH_USER:-$(id -un)}
[[ "$ROOT" =~ ^/[A-Za-z0-9_./-]+$ && "$usuario" =~ ^[A-Za-z0-9_-]+$ ]] || exit 1
for nodo in "${nodos[@]}"; do
    [[ "$nodo" =~ ^[A-Za-z0-9_.-]+$ ]] || exit 1
done
cd "$ROOT"
salida=${1:-"datos/mpi_inventario_$(date -u +%Y%m%dT%H%M%SZ)"}
mkdir -p "$(dirname -- "$salida")"
mkdir "$salida"
consulta() {
    cat <<'REMOTE'
set -eu
cd "$1"
date -u
hostname -f
uname -a
cat /etc/os-release
lscpu
free -h
gcc --version
mpicc --showme
mpirun --version
sha256sum src/comun.h src/nucleos.h src/*_serial.c src/*_mpi.c bin/*_serial bin/*_mpi
REMOTE
}
for nodo in "${nodos[@]}"; do
    if [[ "$nodo" == "${nodos[0]}" ]]; then
        consulta | bash -s -- "$ROOT" > "$salida/$nodo.log" 2>&1
    else
        consulta | ssh -o BatchMode=yes -o ConnectTimeout=10 "$usuario@$nodo" \
            "bash -s -- '$ROOT'" > "$salida/$nodo.log" 2>&1
    fi
done
hosts=$(printf '%s:1,' "${nodos[@]}")
mpirun -np "${#nodos[@]}" --host "${hosts%,}" --map-by ppr:1:node \
    --bind-to core --display-map --report-bindings hostname \
    > "$salida/mapa.log" 2>&1
printf 'Inventario y mapa: %s/%s\n' "$ROOT" "$salida"
