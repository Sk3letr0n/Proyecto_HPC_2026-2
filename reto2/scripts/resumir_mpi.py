"""Resumen de corridas MPI: solo biblioteca estandar, sin extrapolar baselines."""
import argparse
import csv
import math
from pathlib import Path
import statistics as stats


def resumir(archivo, salida):
    salida = Path(salida)
    salida.mkdir(parents=True, exist_ok=True)
    grupos = {}
    with Path(archivo).open(newline="", encoding="utf-8") as f:
        for row in csv.DictReader(f):
            key = (row["algoritmo"], row["variante"], row["ejecucion"],
                   int(row["procesos"]), int(row["muestras"]))
            grupos.setdefault(key, []).append(row)
    resumen, calidad = [], []
    for key, rows in sorted(grupos.items()):
        alg, var, tipo, p, n = key
        ts = [float(r["tiempo_interno_s"]) for r in rows]
        total = [float(r["tiempo_total_s"]) for r in rows if r["tiempo_total_s"]]
        med = stats.median(ts)
        resumen.append(dict(algoritmo=alg, variante=var, ejecucion=tipo, procesos=p,
                            muestras=n, repeticiones=len(rows), mediana_s=med,
                            media_s=stats.mean(ts), min_s=min(ts), max_s=max(ts),
                            desviacion_s=stats.stdev(ts) if len(ts) > 1 else 0.0,
                            muestras_s=n / med,
                            total_mediana_s=stats.median(total) if total else ""))
        # Una realizacion por semilla: repetirla no aumenta la muestra estadistica.
        por_semilla = {}
        for r in rows:
            seed, pi = r["semilla"], float(r["pi"])
            if seed in por_semilla and por_semilla[seed] != pi:
                raise ValueError(f"Resultado no reproducible para semilla {seed}: {key}")
            por_semilla[seed] = pi
        if len(por_semilla) > 1:
            pis = list(por_semilla.values())
            calidad.append(dict(algoritmo=alg, variante=var, ejecucion=tipo,
                                procesos=p, muestras=n, semillas=len(pis),
                                pi_media=stats.mean(pis), desviacion_pi=stats.stdev(pis),
                                rmse=math.sqrt(stats.mean((pi - math.pi)**2 for pi in pis)),
                                sigma_teorica=math.sqrt((math.pi**2 * (math.pi - 1)
                                    if alg == "needles" else 4*math.pi-math.pi**2) / n)))
    indice = {(r["algoritmo"], r["variante"], r["ejecucion"], r["procesos"],
               r["muestras"]): r for r in resumen}
    speedup = []
    for r in resumen:
        if r["ejecucion"] != "mpi":
            continue
        prefix = r["algoritmo"], r["variante"]
        ser = indice.get((*prefix, "serial", 1, r["muestras"]))
        uno = indice.get((*prefix, "mpi", 1, r["muestras"]))
        # Las configuraciones incompletas quedan sin speedup; no se inventa T1.
        if ser is not None:
            s = ser["mediana_s"] / r["mediana_s"]
            speedup.append(dict(algoritmo=r["algoritmo"], variante=r["variante"],
                                procesos=r["procesos"], muestras=r["muestras"],
                                serial_mediana_s=ser["mediana_s"],
                                mpi_mediana_s=r["mediana_s"], speedup=s,
                                eficiencia=s/r["procesos"],
                                speedup_mpi1=uno["mediana_s"]/r["mediana_s"] if uno else ""))
    for nombre, rows, fields in (
        ("resumen.csv", resumen, "algoritmo,variante,ejecucion,procesos,muestras,repeticiones,mediana_s,media_s,min_s,max_s,desviacion_s,muestras_s,total_mediana_s"),
        ("speedup.csv", speedup, "algoritmo,variante,procesos,muestras,serial_mediana_s,mpi_mediana_s,speedup,eficiencia,speedup_mpi1"),
        ("calidad.csv", calidad, "algoritmo,variante,ejecucion,procesos,muestras,semillas,pi_media,desviacion_pi,rmse,sigma_teorica"),
    ):
        with (salida / nombre).open("x", newline="", encoding="utf-8") as f:
            writer = csv.DictWriter(f, fieldnames=fields.split(","))
            writer.writeheader()
            writer.writerows(rows)
    return resumen


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("csv", type=Path)
    parser.add_argument("--salida", type=Path, required=True,
                        help="Carpeta sin resumen.csv, speedup.csv ni calidad.csv previos")
    args = parser.parse_args()
    resumir(args.csv, args.salida)
