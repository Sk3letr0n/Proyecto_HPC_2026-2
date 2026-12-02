# Reto 3 — π por Monte Carlo con MPI · Mapa de situación

> Documento de orientación para quien (persona o IA) llegue a este trabajo sin contexto.
> Última actualización: 2 de diciembre de 2026. Rama `reto3`.

## 1. Qué es esto en una frase

El Reto 3 es **el mismo problema del Reto 2** (estimar π por Monte Carlo con los métodos *Dartboard*
y *Buffon's Needles*), pero paralelizado con **MPI** sobre un clúster AWS de 4 nodos, en lugar de con
OpenMP sobre una sola máquina.

El reto pide cuatro cosas. Las dos primeras ya venían resueltas del Reto 2:

| # | Punto del reto | Estado |
|---|---|---|
| 1 | Análisis de los algoritmos | Hecho (Reto 2) |
| 2 | Versiones seriales | Hecho (Reto 2) |
| 3 | Paralelización con MPI sobre ≥3 nodos | Hecho: implementado y ejecutado en 4 nodos |
| 4 | Causas de los resultados de desempeño | **Parcial**: falta medir speedup y eficiencia |

Entregables pendientes: un PDF `HPCG1-Reto3-Nombre1-Nombre2-Nombre3.pdf` y un video de ≤10 min.
Ninguno de los dos está empezado; `revision_reto3.md` contiene la guía para escribirlos.

## 2. Trampas que cuestan tiempo (leer antes de tocar nada)

Estas cinco cosas ya hicieron fallar ejecuciones. No las redescubras:

1. **El clúster usa MPICH 4.3.2, NO Open MPI.** Las banderas de `mpirun` no son parte del estándar
   MPI y difieren entre implementaciones. `guia_reto3.md` documenta Open MPI y está equivocado en
   esto. El equivalente correcto:

   | Open MPI (NO funciona aquí) | MPICH / Hydra (correcto) |
   |---|---|
   | `--host head:1,wn1:1,...` | `-hosts head,wn1,wn2,wn3` |
   | `--map-by ppr:1:node` | `-ppn 1` |
   | `--bind-to core` | `-bind-to core` (igual) |

   El código fuente sí es MPI estándar y portable sin cambios: usa `MPI_Init`, `MPI_Reduce`,
   `MPI_Wtime`.

2. **Los binarios en AWS se llaman `dartboard_mpi_n` y `needles_mpi_n`** (el `_n` es solo porque no
   se borraron los originales), **pero el programa imprime su nombre interno `dartboard_mpi`**, que
   está fijo en el fuente. Cualquier filtro que compare el primer campo del CSV contra el nombre del
   archivo fallará.

3. **No se usa el Makefile en AWS.** Es una decisión deliberada del autor, para no añadir
   complejidad a la obtención de resultados. Compilar a mano:
   `mpicc -D_POSIX_C_SOURCE=200809L -O2 -Wall -Wextra -std=c11 -o bin/dartboard_mpi_n src/dartboard_mpi.c -lm`
   (necesita `comun.h` y `nucleos.h` junto al `.c`). Nada de scripts de gráficas ni de Python.

4. **La salida CSV de los programas usa COMA decimal** (`0,001022`). Hay que convertirla antes de
   hacer aritmética.

5. **El clúster NO es homogéneo**, y esto importa para el análisis:

   | Nodo | CPU | Microarquitectura | L3 |
   |---|---|---|---|
   | head, wn1, wn3 | Xeon Platinum 8259CL @ 2,50 GHz | Cascade Lake | 35,8 MiB |
   | **wn2** | **Xeon Platinum 8175M @ 2,50 GHz** | **Skylake-SP** | 33 MiB |

   Son 4× `t3.micro` en `us-east-1b`, 2 vCPU (1 núcleo × 2 hilos), 908 MiB de RAM, Ubuntu con GCC
   15.2. Como el reparto es estático e igual y `T = max` entre rangos, **el nodo más lento fija el
   tiempo**: es una causa real de eficiencia <100 % que no tiene nada que ver con la red. Y siendo
   `t3` (ráfaga), el `CPUCreditBalance` puede degradar un nodo y hundir el speedup.

## 3. Archivos: qué es qué

```
reto2/                        (sí, el Reto 3 vive dentro de reto2/)
├── src/
│   ├── dartboard_mpi.c       implementación MPI (Dartboard)   <- el trabajo del Reto 3
│   ├── needles_mpi.c         implementación MPI (Needles)     <- el trabajo del Reto 3
│   ├── comun.h               xoshiro256**, salto 2^128, opciones CLI, impresión
│   ├── nucleos.h             núcleos de una muestra, compartidos serial/OMP/MPI
│   ├── *_serial.c, *_omp.c   del Reto 2, reutilizados
│   ├── RESULTADO.txt         corrida histórica en AWS, P=4, 8 tamaños × 3 reps
│   ├── RESULTADOS_MEJORADOS.txt  misma corrida repetida: π IDÉNTICOS, tiempos nuevos
│   └── RESULTADOS_MAX.txt    corrida ABORTADA (banderas Open MPI en MPICH). Sin valor
├── scripts/
│   └── benchmark_pantalla.sh EL script. Único archivo, hace el informe completo
├── README.md                 del Reto 2 (OpenMP). No es este reto
├── README_RETO3.md           este archivo
├── guia_reto3.md             guía previa. Útil, pero asume Open MPI: desconfiar de sus comandos
└── revision_reto3.md         AUTORITATIVO: revisión completa + guía del PDF y del video
```

**Si solo vas a leer un archivo, lee `revision_reto3.md`.** Contiene la verificación del código, el
análisis numérico de los resultados, y la estructura propuesta para el documento y las diapositivas.

## 4. Cómo se mide

Un solo comando, desde cualquier directorio del proyecto:

```bash
bash scripts/benchmark_pantalla.sh | tee src/INFORME_RETO3.txt
```

`benchmark_pantalla.sh` es intencionadamente **un único archivo** (bash + awk, sin Python ni
Makefile, sin generar archivos: todo a stdout). Localiza los binarios solo, detecta la
implementación MPI y **prueba las banderas de colocación** lanzando `hostname` antes de medir, así
que funciona en MPICH y en Open MPI. Secciones, elegibles con `SEC=1,2,3,4`:

1. **Entorno** — mapa de procesos (evidencia multinodo), SHA-256 de los binarios, inventario por
   nodo (CPU, caché, RAM, versiones, steal time, tipo/ID/zona de instancia EC2) y detección de
   heterogeneidad.
2. **Validación** — reparto con residuo (`N=1000003`), determinismo, independencia de flujos por
   rango, robustez ante cero cruces.
3. **Barrido en N** con `P=4`, en el mismo formato de tabla que las corridas históricas, más
   medianas, dispersión, `err/sigma`, ajuste `T=a+b·N` y detección de atípicos.
4. **Escalado fuerte** `P=1,2,3,4` → **speedup y eficiencia**. Es lo que falta para el punto 4.

Ajustes por entorno, sin editar nada: `SEC`, `REPS_N`, `REPS_P`, `PLIST`, `N_DART`, `N_NEED`, `BIN`,
`SUF`, `NODOS`, `MPI_EXTRA`, `ESTILO`.

## 5. Qué está verificado (no lo repitas)

**El código es correcto.** Estimadores, geometría (`l=1`, `t=2` ⇒ `P(cruce)=1/π`), reparto
`N/P + (rank < N%P)`, flujos RNG independientes por rango (xoshiro256\*\* + `rank` saltos de
`2^128`), un único `MPI_Reduce(MPI_SUM)` de 8 bytes, y cronómetro válido (la raíz cubre el camino
crítico). Sin errores.

**Los datos históricos son auténticos.** Tres comprobaciones sobre las 48 filas: invirtiendo cada
estimador dan conteos enteros exactos; los errores coinciden con `|π̂ − π|`; y `RESULTADO.txt` y
`RESULTADOS_MEJORADOS.txt` tienen **π idénticos en las 48 filas** (solo cambian los tiempos), lo que
confirma el determinismo del diseño.

**Números ya extraídos**, con `P=4`, un rango por nodo:

| Magnitud | Dartboard `double` | Needles `sin` |
|---|---:|---:|
| ns por muestra y proceso (N grande) | 3,45 | 19,15 |
| Coste fijo `a` del ajuste `T=a+b·N` | 219,5 µs | 191,6 µs |
| `R²` del ajuste | 0,999965 | 0,999996 |
| Rendimiento a N=80M | 1 152 M muestras/s | 208,5 M muestras/s |

Lecturas clave: el coste fijo de **~200 µs** (coincidente entre dos programas con costes por muestra
5,5× distintos ⇒ es barrera + reducción, no ruido) se come el **21,5 %** del tiempo de Dartboard a
`N=1M` pero solo el **0,3 %** a `N=80M`. Needles tarda **5,5×** más y necesita **7,84×** más
muestras para igual desviación ⇒ **~43×** de coste a igual precisión.

**Un atípico real:** `needles`, `N=80M`, rep. 3 = 0,886 s frente a 0,381 y 0,384. Hay que reportarlo,
no esconderlo: justifica usar mediana y es el argumento empírico para vigilar los créditos de CPU.

## 6. Qué falta

1. **Ejecutar `benchmark_pantalla.sh` completo en `head`** (~3 min) y guardar el informe. Hasta que
   exista la sección 4 no hay `S(P)` ni `E(P)`, y el punto 4 del reto queda sin sustento.
2. **Leer `CPUCreditBalance`** y el modo Standard/Unlimited desde CloudWatch: es lo único del
   inventario que el script no puede obtener solo.
3. **Escribir el PDF y grabar el video** siguiendo la estructura de `revision_reto3.md` §5 y §6.
4. **Quitar la IP pública del nodo `head`** que quedó escrita en `guia_reto3.md` (hay un diff sin
   confirmar que la introdujo) y volver al marcador `IP_HEAD`. No debe ir al PDF ni al repositorio.
5. **Corregir `guia_reto3.md`**: sus comandos asumen Open MPI.

## 7. Advertencias metodológicas que deben aparecer en el PDF

- **Las 3 repeticiones reutilizan las mismas semillas (43–45) en los 8 tamaños.** El resultado a
  `N=1M` es un *prefijo* del de `N=80M`, así que las filas de una repetición **no** son
  observaciones independientes. No calcular RMSE sobre ellas como si lo fueran.
- **La línea base del escalado es MPI con `P=1`**, no el binario serial ⇒ es *speedup relativo*. Es
  el estándar y es defendible (mismo binario, mismo núcleo), pero hay que decirlo.
- **No mezclar plataformas.** Los tiempos del Ryzen del Reto 2 y los de AWS son líneas base
  distintas. Nunca dividir uno por otro.
- **Que π cambie al variar `P` es correcto**, no un error: los saltos de `2^128` por rango hacen que
  cada `P` muestree un conjunto distinto. Lo comparable entre filas es el *tiempo*.
- **Trazabilidad:** el `benchmark_pantalla.sh` versionado no pudo generar `RESULTADO.txt` ni
  `RESULTADOS_MEJORADOS.txt` (banderas de Open MPI + filtro por nombre de archivo). Esas tablas
  salieron de un script escrito a mano en `head` que no está en el repositorio. Los datos son
  válidos, pero no afirmar que un archivo concreto del repo los produjo.
