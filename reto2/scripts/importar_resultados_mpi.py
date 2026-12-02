"""Convierte RESULTADO.txt a CSV sin inventar tiempos externos ni speedups."""
import argparse
import csv
import json
import math
from pathlib import Path

from benchmark_mpi import FIELDS
from resumir_mpi import resumir


def importar(origen, destino):
    programa = variante = None
    rows, vistos = [], set()
    for line in Path(origen).read_text(encoding="utf-8-sig").splitlines():
        if "PROGRAMA:" in line:
            programa = line.split(":", 1)[1].strip()
        elif "VARIANTE:" in line:
            variante = line.split(":", 1)[1].strip()
        parts = line.split()
        if len(parts) != 5 or not parts[0].isdigit():
            continue
        if (programa, variante) not in (("dartboard_mpi", "double"), ("needles_mpi", "sin")):
            raise ValueError("Programa o variante historicos desconocidos")
        n, rep = map(int, parts[:2])
        pi, error, t = (float(x.replace(",", ".")) for x in parts[2:])
        key = programa, n, rep
        if key in vistos or min(n, rep, t, pi) <= 0 or not all(map(math.isfinite, (pi, error, t))):
            raise ValueError(f"Fila duplicada o invalida: {line}")
        if not math.isclose(error, abs(pi-math.pi), rel_tol=0.002, abs_tol=1e-10):
            raise ValueError(f"Error absoluto inconsistente: {line}")
        vistos.add(key)
        rows.append(dict(zip(FIELDS, (programa.split("_")[0], variante, "mpi", 4,
            n, 42+rep, rep, "head;wn1;wn2;wn3", pi, error, t, "", ""))))
    if not rows:
        raise ValueError("No se encontraron mediciones")
    destino = Path(destino)
    destino.mkdir(parents=True, exist_ok=False)
    with (destino / "crudos.csv").open("x", newline="", encoding="utf-8") as f:
        writer = csv.DictWriter(f, fieldnames=FIELDS)
        writer.writeheader()
        writer.writerows(rows)
    (destino / "procedencia.json").write_text(json.dumps(dict(
        fuente=Path(origen).name, filas=len(rows),
        nota="Transcripcion de tiempos reportados, no nuevas ejecuciones. P=4 y hosts segun cabecera; semillas 42+rep inferidas del script y verificadas numericamente. Tiempo externo desconocido.",
    ), ensure_ascii=False, indent=2), encoding="utf-8")
    resumir(destino / "crudos.csv", destino)
    return len(rows)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("origen", type=Path)
    parser.add_argument("--salida", type=Path, required=True)
    args = parser.parse_args()
    print(f"Importadas {importar(args.origen, args.salida)} observaciones en {args.salida}")
