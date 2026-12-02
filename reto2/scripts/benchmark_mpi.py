"""Benchmark en Linux/Open MPI: escalado, barrido de N o calidad estadistica.

Ejecutar en head, tras make cluster y distribuir los binarios. No requiere pandas.
"""
import argparse
import csv
from datetime import datetime, timezone
import hashlib
import json
import math
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import time

from resumir_mpi import resumir

ROOT = Path(__file__).resolve().parent.parent
FIELDS = "algoritmo,variante,ejecucion,procesos,muestras,semilla,repeticion,hosts,pi,error_abs,tiempo_interno_s,tiempo_total_s,log".split(",")


def enteros(texto):
    try:
        values = [int(v) for v in texto.split(",")]
    except ValueError as exc:
        raise argparse.ArgumentTypeError("Use enteros separados por comas") from exc
    if not values or any(v < 1 for v in values) or len(set(values)) != len(values):
        raise argparse.ArgumentTypeError("Use enteros positivos sin repetir")
    return values


def lanzamiento(hosts, p):
    """1 rango/nodo hasta 4; 8 usa dos hilos de cada uno de los cuatro nodos."""
    if p <= len(hosts):
        usados, ppn = hosts[:p], 1
    elif p == 2 * len(hosts):
        usados, ppn = hosts, 2
    else:
        raise ValueError(f"P={p}: use 1..{len(hosts)} o {2*len(hosts)}")
    args = ["mpirun", "-np", str(p), "--host", ",".join(f"{h}:{ppn}" for h in usados),
            "--map-by", f"ppr:{ppn}:node", "--bind-to", "core" if ppn == 1 else "hwthread"]
    if ppn == 2:
        args.append("--use-hwthread-cpus")
    return args, usados


def leer_resultado(texto, programa, variante, p, n):
    lines = [line.strip() for line in texto.splitlines() if line.startswith(programa + ";")]
    if len(lines) != 1:
        raise ValueError(f"Se esperaba una linea de {programa}; recibidas {len(lines)}")
    fields = lines[0].split(";")
    if len(fields) != 7 or fields[:4] != [programa, variante, str(p), str(n)]:
        raise ValueError(f"Configuracion CSV inesperada: {lines[0]}")
    pi, err, t = (float(v.replace(",", ".")) for v in fields[4:])
    if not all(math.isfinite(v) for v in (pi, err, t)) or pi <= 0 or err < 0 or t <= 0:
        raise ValueError(f"Resultado numerico invalido: {lines[0]}")
    if not math.isclose(err, abs(pi - math.pi), rel_tol=0.002, abs_tol=1e-10):
        raise ValueError(f"Error absoluto inconsistente: {lines[0]}")
    return pi, err, t


def ejecutar(cmd, carpeta, nombre, timeout):
    start = time.perf_counter()
    try:
        result = subprocess.run(cmd, cwd=ROOT, text=True, capture_output=True,
                                timeout=timeout, env={**os.environ, "LC_ALL": "C"})
    except subprocess.TimeoutExpired as exc:
        def texto(value):
            return value.decode(errors="replace") if isinstance(value, bytes) else (value or "")
        (carpeta / nombre).write_text(shlex.join(cmd) + "\nTIMEOUT\n" +
                                     texto(exc.stdout) + texto(exc.stderr), encoding="utf-8")
        raise RuntimeError(f"Tiempo limite excedido; ver {nombre}") from exc
    total = time.perf_counter() - start
    (carpeta / nombre).write_text("$ " + shlex.join(cmd) + "\n" + result.stdout +
                                 "\n[stderr]\n" + result.stderr, encoding="utf-8")
    if result.returncode:
        raise RuntimeError(f"Comando termino con {result.returncode}; ver {nombre}")
    return result.stdout, total


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--modo", choices=("escalado", "barrido", "calidad"), default="escalado")
    parser.add_argument("--hosts", default="head,wn1,wn2,wn3")
    parser.add_argument("--procesos", type=enteros, help="Defecto: 1,2,3,4 en escalado; 4 en otros modos")
    parser.add_argument("--n-dartboard", type=int, default=1_000_000_000)
    parser.add_argument("--n-needles", type=int, default=200_000_000)
    parser.add_argument("--tamanos", type=enteros, help="N globales para barrido o calidad")
    parser.add_argument("--repeticiones", type=int, default=5)
    parser.add_argument("--semilla", type=int, default=42, help="Fija en escalado; base en otros modos")
    parser.add_argument("--semillas", type=int, default=20, help="Realizaciones por N en modo calidad")
    parser.add_argument("--optimizadas", action="store_true", help="Agrega entero y rechazo")
    parser.add_argument("--bloques", action="store_true")
    parser.add_argument("--sin-calentamiento", action="store_true")
    parser.add_argument("--timeout", type=float, default=300)
    parser.add_argument("--salida", type=Path, required=True, help="Carpeta nueva; nunca se sobreescribe")
    args = parser.parse_args()
    hosts = args.hosts.split(",")
    if (len(set(hosts)) != len(hosts) or any(not re.fullmatch(r"[A-Za-z0-9_.-]+", h) for h in hosts)
            or not 0 <= args.semilla < 2**64 or args.semilla + max(args.semillas, args.repeticiones) >= 2**64
            or min(args.n_dartboard, args.n_needles, args.repeticiones, args.semillas, args.timeout) <= 0):
        parser.error("Hosts, tamanos, repeticiones, timeout o semilla invalidos")
    ps = args.procesos or (list(range(1, len(hosts)+1)) if args.modo == "escalado" else [len(hosts)])
    try:
        for p in ps:
            lanzamiento(hosts, p)
    except ValueError as exc:
        parser.error(str(exc))
    if args.modo == "escalado" and args.tamanos:
        parser.error("--tamanos corresponde a barrido o calidad")
    if shutil.which("mpirun") is None:
        parser.error("No se encontro mpirun; ejecute en head con Open MPI instalado")
    for alg in ("dartboard", "needles"):
        for tipo in ("serial", "mpi"):
            if not os.access(ROOT / "bin" / f"{alg}_{tipo}", os.X_OK):
                parser.error(f"Falta bin/{alg}_{tipo}; ejecute make cluster y distribuya los binarios")
    args.salida = args.salida.resolve()
    args.salida.mkdir(parents=True, exist_ok=False)
    logs = args.salida / "logs"
    logs.mkdir()
    meta = dict(fecha_utc=datetime.now(timezone.utc).isoformat(),
                argumentos={k: str(v) if isinstance(v, Path) else v for k, v in vars(args).items()},
                nota="Serial se lanza con mpirun -np 1, en el primer host y con la misma afinidad que MPI-1.",
                hashes={})
    for file in sorted([*ROOT.joinpath("src").glob("*.h"),
                        *ROOT.joinpath("src").glob("*_mpi.c"),
                        *ROOT.joinpath("src").glob("*_serial.c"),
                        *ROOT.joinpath("bin").glob("*_mpi"),
                        *ROOT.joinpath("bin").glob("*_serial"),
                        Path(__file__), ROOT / "scripts" / "resumir_mpi.py", ROOT / "Makefile"]):
        meta["hashes"][str(file.relative_to(ROOT))] = hashlib.sha256(file.read_bytes()).hexdigest()
    (args.salida / "metadatos.json").write_text(json.dumps(meta, indent=2, ensure_ascii=False), encoding="utf-8")
    ejecutar(["mpirun", "--version"], logs, "mpi_version.log", args.timeout)
    # La evidencia del mapa queda separada de la salida CSV y del tramo medido.
    for p in ps:
        launch, _ = lanzamiento(hosts, p)
        ejecutar([*launch, "--display-map", "--report-bindings", "hostname"], logs,
                 f"mapa_p{p}.log", args.timeout)
    configs = []
    for alg, ref, opt in (("dartboard", "double", "entero"), ("needles", "sin", "rechazo")):
        variantes = [ref] + ([opt] if args.optimizadas else []) + (["bloques"] if args.bloques else [])
        ns = ([args.n_dartboard if alg == "dartboard" else args.n_needles]
              if args.modo == "escalado" else args.tamanos or
              ([100_000, 1_000_000, 10_000_000] if args.modo == "calidad" else
               [1_000_000, 2_000_000, 5_000_000, 10_000_000, 20_000_000, 40_000_000, 60_000_000, 80_000_000]))
        for var in variantes:
            for n in ns:
                if args.modo == "escalado":
                    configs.append((alg, var, "serial", 1, n))
                configs.extend((alg, var, "mpi", p, n) for p in ps)
    counter = 0

    def correr(config, rep, seed, warm=False):
        nonlocal counter
        counter += 1
        alg, var, tipo, p, n = config
        launch, usados = lanzamiento(hosts, p)
        prog = f"{alg}_{tipo}"
        cmd = [*launch, str(ROOT / "bin" / prog), "-n", str(n), "-s", str(seed), "-v", var, "-c"]
        name = f"{counter:04d}_{'warmup' if warm else tipo}_{alg}_{var}_p{p}_n{n}_s{seed}.log"
        stdout, total = ejecutar(cmd, logs, name, args.timeout)
        pi, err, interno = leer_resultado(stdout, prog, var, p, n)
        print(f"{tipo:6s} {alg:9s} {var:7s} P={p} N={n} rep={rep} "
              f"semilla={seed} interno={interno:.6f}s total={total:.3f}s", flush=True)
        return dict(zip(FIELDS, (alg, var, tipo, p, n, seed, rep, ";".join(usados),
                                  pi, err, interno, total, "logs/"+name)))

    if not args.sin_calentamiento:
        for cfg in configs:
            correr(cfg, 0, args.semilla, warm=True)
    reps = args.semillas if args.modo == "calidad" else args.repeticiones
    with (args.salida / "crudos.csv").open("x", newline="", encoding="utf-8") as f:
        writer = csv.DictWriter(f, fieldnames=FIELDS)
        writer.writeheader()
        for rep in range(1, reps+1):
            seed = args.semilla if args.modo == "escalado" else args.semilla + rep
            offset = (rep-1) % len(configs)
            orden = configs[offset:] + configs[:offset]
            if rep % 2 == 0:
                orden = list(reversed(orden))
            for cfg in orden:
                writer.writerow(correr(cfg, rep, seed))
                f.flush()
    resumir(args.salida / "crudos.csv", args.salida)
    print(f"Resultados y logs: {args.salida}")


if __name__ == "__main__":
    main()
