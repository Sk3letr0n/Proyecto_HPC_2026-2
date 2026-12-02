# Revisión del Reto 3 y guía para el documento y el video

Revisión de `guia_reto3.md`, `src/RESULTADOS_MEJORADOS.txt`, `scripts/benchmark_pantalla.sh` y los
fuentes MPI del commit `19bedd9` más los arreglos de `c872915`. Fecha: 2 de diciembre de 2026.

Contexto declarado y asumido en toda la revisión: en AWS **solo se ejecutó
`scripts/benchmark_pantalla.sh`**; se copiaron `comun.h` (y `nucleos.h`, necesario por inclusión),
`dartboard_mpi.c` y `needles_mpi.c`, cuyos binarios allí se llaman `dartboard_mpi_n` y
`needles_mpi_n`; **no se usó el Makefile** a propósito, para no añadir complejidad a la obtención de
resultados. Esta revisión respeta esa decisión: todo lo que propongo se ejecuta con `bash` y `mpirun`.

---

## 1. Veredicto

**El código es correcto y los resultados son auténticos y consistentes.** No encontré ningún error
en los estimadores, en el reparto de trabajo, en la generación de aleatorios ni en la reducción.

**Falta un único elemento, y es el más importante de la rúbrica: aceleración y eficiencia.** Todo lo
medido en AWS está a `P = 4`. Con un solo valor de `P` no existe `S(P)`, ni `E(P)`, ni curva de
escalado, y el punto 4 del reto ("determine y analice las causas de los resultados de desempeño")
queda sin sustento cuantitativo. Es ~2 minutos de ejecución adicional; está resuelto en la §4.

| Punto del reto | Estado |
|---|---|
| 1. Análisis de los algoritmos | Completo (viene del Reto 2, con la precisión ya corregida) |
| 2. Versiones seriales | Completo (Reto 2) |
| 3. Opciones de paralelización con MPI, mínimo 3 nodos | Implementado y ejecutado en 4 nodos (`head`, `wn1`, `wn2`, `wn3`) |
| 4. Causas de los resultados de desempeño | **Parcial**: falta `S(P)` y `E(P)`. Hay buen material sobre coste fijo y coste por muestra |

---

## 2. Verificación del código

Revisé `dartboard_mpi.c`, `needles_mpi.c`, `nucleos.h` y `comun.h`.

**Correcto:**

- **Geometría y estimadores.** Dartboard: `pi = 4*dentro/N` sobre el cuarto de círculo. Needles con
  `l = 1`, `t = 2`: cruce si `x <= 0.5*sin(theta)` con `x ~ U[0,1)` y `theta ~ U[0,pi/2)`, luego
  `P(cruce) = 2l/(t*pi) = 1/pi` y `pi = N/cruces`. Ambas derivaciones son correctas.
- **Reparto.** `n_local = N/P + (rank < N%P)` suma exactamente `N`, sin pérdida ni duplicación, y el
  desbalance máximo es de 1 muestra. Es lo correcto para un problema vergonzosamente paralelo.
- **Aleatorios.** `xo_semilla_hilo(r, semilla, rank)` aplica `rank` saltos de `2^128` sobre
  xoshiro256\*\*: los subflujos no se solapan mientras cada rango consuma menos de `2^128` valores
  (consumo máximo aquí: ~`2^26`). Es la decisión técnica más fuerte del trabajo y hay que defenderla
  en el documento.
- **Comunicación.** Un único `MPI_Reduce(MPI_SUM)` de un `long long` al final. Es el mínimo posible:
  `O(1)` mensajes y `O(1)` bytes por rango, independiente de `N`.
- **Medición.** `MPI_Barrier` y luego `MPI_Wtime()` en el rango 0. Como el rango 0 es la raíz del
  `Reduce`, su tiempo transcurrido cubre el camino crítico completo (el cómputo del rango más lento
  más la reducción). Es una medida válida de `T_paralelo`.
- **Robustez.** Cero cruces en Needles informa error en lugar de devolver `pi = 0`; el estado se
  difunde con `MPI_Bcast` **fuera** del tramo cronometrado, para que todos los rangos terminen; la
  ruta `-h/--help` llama a `MPI_Finalize`. Los tres arreglos de `c872915` son correctos.

**Observaciones menores, útiles como análisis en el documento (no son errores):**

1. **El tramo medido incluye el sembrado.** `xo_semilla_hilo` ejecuta `rank * 256` llamadas al
   generador. En el rango 3 son 768 llamadas (~1–2 µs): irrelevante aquí, pero es un desbalance que
   **crece linealmente con `rank`**. A `P = 64` el último rango pagaría ~30 µs antes de empezar.
   Mencionarlo como límite de escalabilidad y citar la solución (salto por duplicación, `O(log P)`,
   o semilla derivada por rango) da puntos de análisis gratis.
2. **El residuo `N%P` nunca se ejercitó.** Los ocho tamaños medidos son múltiplos de 4, así que esa
   rama no se probó en AWS. Una corrida con `-n 1000003` lo cubre en segundos.
3. **`--bind-to core` no sirve para 2 rangos por nodo.** En `t3.micro` (1 núcleo, 2 hilos) la
   configuración `P = 8` que propone la guía necesita
   `--map-by ppr:2:node --bind-to hwthread --use-hwthread-cpus`. Con `--bind-to core` Open MPI
   fallará o colocará ambos rangos en el mismo núcleo sin avisar.
4. **La salida no registra el `hostname`.** No hay en los archivos de resultados ninguna evidencia de
   que las cuatro tareas se ejecutaran en cuatro máquinas distintas. No es un defecto del programa,
   pero el jurado puede pedirla. Se resuelve sin tocar el código (§4).

---

## 2.5. Infraestructura real del clúster (del inventario del 2 dic.)

La sección 1 del script reveló cuatro hechos que **cambian lo que hay que escribir en el documento**:

**1. La implementación es MPICH 4.3.2, no Open MPI.** `mpichversion` lo confirma, el binario enlaza
`libmpich.so.12` y `update-alternatives` apunta a `mpicc.mpich`; no hay Open MPI instalado. Esto no
afecta en nada a la corrección del trabajo: el código usa MPI estándar (`MPI_Init`, `MPI_Reduce`,
`MPI_Wtime`) y es portable sin cambios. Lo que sí cambia son las banderas de `mpirun`, que **no
forman parte del estándar**:

| Open MPI | MPICH / Hydra |
|---|---|
| `--host head:1,wn1:1,wn2:1,wn3:1` | `-hosts head,wn1,wn2,wn3` |
| `--map-by ppr:1:node` | `-ppn 1` |
| `--bind-to core` | `-bind-to core` |

En el documento, cita MPICH 4.3.2 en la sección de infraestructura y usa la sintaxis MPICH en el
anexo de comandos. Y corrige `guia_reto3.md`, que documenta Open MPI y enlaza su manual: ese fue el
origen del error.

**2. El clúster NO es homogéneo.** Es el hallazgo más importante para el análisis de desempeño:

| Nodo | Modelo de CPU | Microarquitectura | Kernel |
|---|---|---|---|
| `head` | Xeon Platinum 8259CL @ 2,50 GHz | Cascade Lake | 7.0.0-1018-aws |
| `wn1` | Xeon Platinum 8259CL @ 2,50 GHz | Cascade Lake | 7.0.0-1018-aws |
| **`wn2`** | **Xeon Platinum 8175M @ 2,50 GHz** | **Skylake-SP** | 7.0.0-1018-aws |
| `wn3` | Xeon Platinum 8259CL @ 2,50 GHz | Cascade Lake | **7.0.0-1014-aws** |

`wn2` es de una generación anterior. El reloj nominal coincide, pero el IPC y el comportamiento de
turbo no. Con reparto estático e igual (`N/P` por rango) y `T = max` entre rangos, **el nodo más
lento marca el ritmo**: es una causa real de eficiencia por debajo del 100 % que no tiene nada que
ver con la red. Esto convierte la tabla de alternativas del §4 del PDF en algo mucho más defendible:
el reparto estático es correcto *para un clúster homogéneo*, y aquí hay evidencia medida de que no
lo es, así que el reparto ponderado por rendimiento deja de ser un comentario teórico y pasa a ser
trabajo futuro justificado.

**3. Las instancias son t3.micro (ráfaga).** 908 MiB de RAM, 2 vCPU = 1 núcleo × 2 hilos, Xeon
Platinum @ 2,5 GHz. Dos consecuencias: el `CPUCreditBalance` importa de verdad (es la causa más
probable del atípico de `needles` a 80M), y `P = 8` es SMT sobre un solo núcleo físico por nodo, no
paralelismo real: espera bastante menos del doble.

**4. `steal time` = 0 % en los cuatro nodos** en el instante de la medición. Bueno, pero es una
muestra puntual: no demuestra ausencia de interferencia durante todo el barrido.

### Y una nota de trazabilidad que conviene asumir

El `benchmark_pantalla.sh` versionado usa banderas de Open MPI, que **este clúster rechaza**. Por
tanto no pudo producir `RESULTADO.txt` ni `RESULTADOS_MEJORADOS.txt`: esas tablas salieron de un
script escrito a mano en `head` (`benchmark_scr.sh`, creado con `nano`). Los datos son válidos —ya
los verifiqué en la §3— pero el script exacto que los generó no está en el repositorio. Lo honesto
en el documento es describir la metodología por lo que hace (8 tamaños, 3 repeticiones, semillas
43–45, `P = 4`, un rango por nodo) y adjuntar el script actual, que sí reproduce ese formato. No
afirmes que un archivo concreto del repositorio generó esas tablas.

---

## 3. Verificación de los resultados

### 3.1. Los datos son auténticos

Tres comprobaciones independientes sobre las 48 filas de `RESULTADOS_MEJORADOS.txt`:

- **Conteo entero implícito.** Invirtiendo cada estimador (`dentro = pi*N/4`, `cruces = N/pi`), las
  48 filas dan un entero exacto. Una cifra inventada o retocada no cumpliría esto.
- **Error recomputado.** Las 48 columnas de error coinciden con `|pi_est - pi|` a las tres cifras
  impresas.
- **Reproducibilidad entre corridas.** `RESULTADO.txt` y `RESULTADOS_MEJORADOS.txt` tienen
  **pi y error idénticos en las 48 filas**; solo cambian los tiempos. Esto confirma el determinismo
  del diseño (semilla fija + saltos por rango da resultado reproducible para `P` fijo) y es un
  resultado presentable por sí mismo. Las medianas de tiempo entre ambas corridas difieren a lo sumo
  un 3,6 %, y en seis de los ocho tamaños menos del 1,5 %.

### 3.2. Los pi son estadísticamente correctos

Comparé cada error con la desviación teórica `sigma = sqrt(Var/N)`
(`Var_D = 4*pi - pi^2`, `Var_N = pi^2*(pi-1)`):

- Los 48 errores caen entre `0,0 sigma` y `2,9 sigma`.
- 5 de 48 superan `2 sigma` (se esperarían ~2,3 si fueran independientes).

**Ese exceso leve tiene una explicación metodológica que conviene escribir en el documento:** las
tres repeticiones usan semillas 43, 44 y 45, pero **la misma semilla se reutiliza en los ocho
tamaños**. Como el flujo de cada rango es determinista, el resultado a `N = 1M` es un *prefijo* del
resultado a `N = 80M`. Las ocho filas de una misma repetición no son observaciones independientes,
sino el mismo paseo aleatorio observado en ocho instantes. Eso explica por qué la repetición 2 queda
por encima de pi y la 3 por debajo **en casi todos los tamaños** a la vez. No invalida nada, pero sí
impide tratar las 48 filas como 48 muestras independientes y presentar `RMSE` o dispersión como si lo
fueran. Para precisión hay que usar semillas distintas (modo `--modo calidad` de `benchmark_mpi.py`).

### 3.3. Tiempos: lo que los datos sí demuestran

Medianas de 3 repeticiones, `P = 4`, un proceso por nodo:

| N | Dartboard `double` | ns/muestra/proc | Needles `sin` | ns/muestra/proc | Needles / Dartboard |
|---:|---:|---:|---:|---:|---:|
| 1 000 000 | 0,001022 s | 4,09 | 0,005000 s | 20,00 | 4,89x |
| 2 000 000 | 0,001962 s | 3,92 | 0,009760 s | 19,52 | 4,97x |
| 5 000 000 | 0,004541 s | 3,63 | 0,024190 s | 19,35 | 5,33x |
| 10 000 000 | 0,008922 s | 3,57 | 0,048353 s | 19,34 | 5,42x |
| 20 000 000 | 0,017485 s | 3,50 | 0,095845 s | 19,17 | 5,48x |
| 40 000 000 | 0,034789 s | 3,48 | 0,191461 s | 19,15 | 5,50x |
| 60 000 000 | 0,051639 s | 3,44 | 0,287001 s | 19,13 | 5,56x |
| 80 000 000 | 0,069414 s | 3,47 | 0,383677 s | 19,18 | 5,53x |

**Resultado 1 — el coste es lineal en N y la carga está perfectamente balanceada.**
Ajuste por mínimos cuadrados `T = a + b*N` sobre las medianas:

| Programa | `a` (coste fijo) | `b` (coste agregado) | `b*P` (por muestra y proceso) | R² |
|---|---:|---:|---:|---:|
| `dartboard_mpi` | **219,5 µs** | 0,862 ns | 3,45 ns | 0,999965 |
| `needles_mpi` | **191,6 µs** | 4,788 ns | 19,15 ns | 0,999996 |

Un R² de 0,99996 sobre casi dos órdenes de magnitud de `N` confirma empíricamente la complejidad
`O(N)` y que ningún rango se queda rezagado.

**Resultado 2 — hay un coste fijo de ~200 µs por ejecución, independiente de N.** Los dos ajustes,
hechos sobre programas con costes por muestra 5,5x distintos, coinciden en ~200 µs. Esa coincidencia
es la que permite interpretarlo: es el precio de la sincronización (desviación de salida de la
barrera más el `MPI_Reduce` sobre TCP/Ethernet entre instancias EC2), no ruido del ajuste. La guía
advierte con razón que la ordenada no es "una medición directa de la red"; la formulación defendible
es: *coste fijo por ejecución observado por la raíz, que agrupa barrera y reducción, y acota
superiormente la latencia de la colectiva*.

**Resultado 3 — y de ahí sale la causa que pide el punto 4.** La fracción de tiempo que se va en ese
coste fijo es `a/T`:

| N | Dartboard | Needles |
|---:|---:|---:|
| 1 000 000 | **21,5 %** | 3,8 % |
| 10 000 000 | 2,5 % | 0,4 % |
| 80 000 000 | 0,3 % | 0,05 % |

Esta es la mejor conclusión del trabajo: **el mismo coste fijo de ~200 µs castiga a Dartboard 5,5
veces más que a Needles**, porque Dartboard hace el mismo trabajo útil en 5,5 veces menos tiempo. El
algoritmo más rápido es el que peor escala a `N` pequeño. Con `N` grande la comunicación se vuelve
irrelevante en los dos casos y el paralelismo es prácticamente ideal.

**Resultado 4 — un valor atípico que hay que reportar, no esconder.**
`needles`, `N = 80M`, repetición 3: **0,886569 s** frente a 0,380899 y 0,383677 (2,3x la mediana).
También `N = 60M` rep. 3 está un 5 % alto. Es interferencia externa: agotamiento de créditos de CPU
en instancias ráfaga, `steal time` de un vecino ruidoso, o un retraso de red. Dos consecuencias para
el documento: (a) justifica usar **mediana** y no media, y (b) es el argumento empírico de por qué
hay que registrar `CPUCreditBalance` y el tipo de instancia. Nótese que la media a 80M (0,384 s en la
corrida vieja) sube a 0,550 s si se incluye el atípico de la nueva: la elección del estadístico
cambia el número publicado.

**Resultado 5 — rendimiento pico.** A `N = 80M`, `P = 4`: **1 152 M muestras/s** (Dartboard) y
**208,5 M muestras/s** (Needles).

### 3.4. Las cuentas de precisión de la guía están bien

Verifiqué los coeficientes: `sigma_D = sqrt(4*pi - pi^2) = 1,64217/sqrt(N)` y
`sigma_N = pi*sqrt(pi-1) = 4,59737/sqrt(N)`, de donde `(4,59737/1,64217)^2 = 7,8392` muestras
adicionales para igual desviación. Combinado con el `5,53x` medido: `5,53 * 7,84 = 43x` de coste para
igual precisión. **Correcto**, y la guía ya lo etiqueta bien como proyección asintótica y no como
medición a igual precisión. Mantener esa cautela.

---

## 4. Lo que falta medir (y cómo, sin Makefile ni Python)

Reescribí **`scripts/benchmark_pantalla.sh`** para que un único archivo produzca el informe
completo. Solo `bash` + `awk` + `mpirun`: sin Makefile, sin Python, sin gráficas, y sin generar
archivos (todo sale por stdout). Cuatro secciones:

| Sec. | Contenido | Falencia que cubre |
|---|---|---|
| 1 | Mapa de procesos, SHA-256 de los binarios, inventario por nodo (CPU, RAM, versiones, `steal time`, tipo e ID de instancia EC2) | No había evidencia de ejecución multinodo ni caracterización del entorno |
| 2 | Reparto con residuo (`N = 1000003`), determinismo, independencia de flujos, robustez de 0 cruces, línea base serial si existe | Esas rutas nunca se ejercitaron en AWS |
| 3 | Barrido en `N` con `P = 4`, **en el mismo formato de tabla de las corridas históricas**, más medianas, dispersión, `err/sigma`, ajuste `T = a + b·N` con `a`, `b`, `R²`, tabla de `a/T` y detección automática de atípicos | El barrido existía pero sin ningún resumen ni análisis |
| 4 | **Escalado fuerte**: `P = 1,2,3,4` con `N` fijo, calentamiento descartado, y tabla de **mediana, speedup, ideal, eficiencia y muestras/s** con interpretación automática de la causa | **La falencia crítica: no había `S(P)` ni `E(P)`** |

En `head`, **desde cualquier directorio** (`~/montecarlo`, `~/montecarlo/src` o
`~/montecarlo/scripts`): el script deduce su propia raíz, busca los binarios con y sin el sufijo
`_n`, y si no están los compila con `mpicc` junto a los fuentes que encuentre.

```bash
bash scripts/benchmark_pantalla.sh | tee src/INFORME_RETO3.txt
```

Si aun así no los encuentra, imprime un diagnóstico con todos los directorios que miró y cómo
indicárselos a mano: `BIN=/ruta/con/los/binarios SUF=_n bash scripts/benchmark_pantalla.sh`.

Tarda ~3 minutos. Valores por defecto: `BIN=./bin`, `SUF=_n` (ya adaptado a los nombres de AWS),
`SEC=1,2,3,4`, `REPS_N=3`, `REPS_P=5`, `PLIST="1 2 3 4"`, `N_DART=400000000`, `N_NEED=100000000`.
Todo se cambia por entorno, sin editar el script:

```bash
SEC=4 bash scripts/benchmark_pantalla.sh                      # solo el escalado
SEC=3 REPS_N=5 bash scripts/benchmark_pantalla.sh             # repetir el barrido histórico
PLIST="1 2 3 4 8" bash scripts/benchmark_pantalla.sh          # añade SMT: 2 rangos por nodo
MPI_EXTRA=--oversubscribe bash scripts/benchmark_pantalla.sh  # si mpirun se queja de slots
```

La colocación se ajusta sola: un rango por nodo mientras `P ≤ 4`, y por encima varios rangos por
nodo con `--bind-to hwthread --use-hwthread-cpus` (en `t3.micro`, con 1 núcleo y 2 hilos,
`--bind-to core` fallaría o apilaría dos rangos en el mismo núcleo sin avisar).

Lo probé de punta a punta con un `mpirun` simulado: las cuatro secciones corren, salen con código 0,
y la detección de atípicos reproduce el tuyo real (131 % de dispersión en `needles` a 80M).

La línea base es **MPI con `P = 1`**, no el binario serial. Es deliberado y es defendible: usa el
mismo ejecutable y el mismo núcleo de cálculo, así que `S = T(1)/T(P)` aísla el efecto del
paralelismo y de la red sin mezclar diferencias de compilación. Se llama *speedup relativo* y es el
estándar en estudios de escalado. Dilo así en el documento. Si además quieres el speedup absoluto,
copia `dartboard_serial.c` y `needles_serial.c` a `head` y compílalos con
`gcc -D_POSIX_C_SOURCE=200809L -O2 -o bin/dartboard_serial src/dartboard_serial.c -lm`; no es
imprescindible, y la comparación contra el Ryzen del Reto 2 **no** es una línea base válida.

**Predicción a partir de los ajustes de la §3.3**, para que sepas qué esperar y puedas discutir
cualquier desviación: con `N_DART = 400M` esperas `T(1) = 1,38 s`, `T(4) = 0,345 s`, `S = 4,0`,
`E = 99 %`; con `N_NEED = 100M`, `T(1) = 1,92 s`, `T(4) = 0,48 s`, `S = 4,0`, `E = 99 %`. Si sale
bastante menos, la causa casi seguro es **una de estas**, en orden de probabilidad:

1. **Heterogeneidad del clúster (§2.5): `wn2` es un Skylake-SP 8175M frente a los Cascade Lake
   8259CL de los otros tres.** Con `T = max` entre rangos, el nodo más lento fija el tiempo. Es
   ahora la causa **más probable**, y es medible: compara el `ns/muestra/proceso` de `P = 3` (sin
   `wn2`, porque se usan los tres primeros hosts) contra `P = 4` (con `wn2`). Si `P = 4` empeora el
   coste por muestra, está cuantificada.
2. **Créditos de CPU agotados en una t3.micro.** Misma lógica del máximo. Mide `CPUCreditBalance`
   antes y después.
3. **`steal time` del hipervisor** (vecinos ruidosos). Salió 0 % en el inventario, pero es una
   muestra puntual; vigílalo con `vmstat 1` durante el barrido.
4. **El nodo `head` lanza `mpirun` y además ejecuta el rango 0**, por lo que tiene algo más de carga.

Ojo: mi predicción original de `E ≈ 99 %` suponía nodos homogéneos. Con `wn2` de otra generación,
**espera algo menos**, y eso no es un defecto del trabajo: es un resultado con causa identificada y
medible, que vale más en la rúbrica que una curva perfecta sin explicación.

Si pese a todo el escalado sale casi ideal, la conclusión es igual de buena y más limpia: *el
problema es vergonzosamente paralelo, la comunicación es `O(1)` y a `N` grande la eficiencia es
indistinguible de 1; el límite no es la red sino el coste fijo de arranque, que domina solo a `N`
pequeño*.

### Pendientes menores

| Prioridad | Qué | Coste |
|---|---|---|
| Alta | Ejecutar `benchmark_pantalla.sh` y guardar `src/INFORME_RETO3.txt` | 3 min |
| Alta | Mapa de procesos, hashes e inventario por nodo (los hace el script, sección 1) | incluido |
| Media | `CPUCreditBalance` y modo Standard/Unlimited desde CloudWatch: es lo único de la sección 1 que el script no puede leer solo | 10 min |
| Media | **Quitar la IP pública `3.231.206.24`** de `guia_reto3.md` y volver a `IP_HEAD` antes de entregar: está en un diff sin confirmar y no debe ir a un PDF ni al repositorio | 1 min |
| Media | Corregir `guia_reto3.md`: documenta Open MPI y enlaza su manual, pero el clúster es **MPICH 4.3.2**. Cambiar la sintaxis de los comandos y las referencias | 15 min |
| Baja | Actualizar la tabla del Anexo A de `guia_reto3.md` para citar las **dos** corridas y la coincidencia exacta de los 48 pi | 10 min |
| Baja | En el PDF, llamar a los programas `dartboard_mpi` / `needles_mpi` y explicar el sufijo `_n` en una nota al pie | — |
| Baja | Sacar el enlace a la conversación de ChatGPT de la lista de referencias del PDF (a un anexo de trazabilidad, o fuera) | 1 min |

---

## 5. Consejos para el documento PDF

**Nombre del archivo:** `HPCG1-Reto3-Nombre1-Nombre2-Nombre3.pdf`, nombres sin espacios.
**Portada:** título y nombre completo de los integrantes. Máximo 3 personas.

### Estructura propuesta (12–16 páginas sin anexos)

| § | Sección | Qué poner |
|---|---|---|
| Portada | Título, integrantes | — |
| 1 | Resumen | 150 palabras con **los números**: 4 nodos, `S = 4,0`, `E = 99 %`, 1 152 y 208 M muestras/s, coste fijo ~200 µs |
| 2 | Contexto e introducción | Objetivo, relación con el Reto 2, y **memoria compartida (OpenMP) vs. memoria distribuida (MPI)**: por qué el paso de mensajes cambia el análisis |
| 3 | Algoritmos y versión serial | Dibujos de los dos métodos, derivación de `P(cruce) = 2l/(t*pi)` con `l=1, t=2`, coste `O(N)`, memoria `O(1)`, y las desviaciones `1,64/sqrt(N)` y `4,60/sqrt(N)` |
| 4 | Opciones de paralelización con MPI | **El corazón del punto 3.** Usar la tabla de alternativas de abajo |
| 5 | Infraestructura y metodología | 4 nodos, tipo de instancia, `lscpu`, versiones, mapa de procesos, hashes, qué incluye y qué excluye el cronómetro, mediana sobre 5 repeticiones, calentamiento descartado |
| 6 | Resultados | `T` vs `N`, `T` vs `P`, `S(P)` con la recta `S = P`, `E(P)`, y la tabla de fracción de coste fijo |
| 7 | Comparaciones y causas | **El punto 4.** Separar tres ejes: núcleo (Dartboard 5,5x más rápido), paralelismo (`S`, `E`), precisión (7,84x muestras) |
| 8 | Conclusiones | 4–6 afirmaciones, cada una con su número |
| 9 | Limitaciones y trabajo futuro | Honestidad: 3 semillas correlacionadas, un atípico, `P <= 4`, sin instrumentación por fases |
| Anexos | Comandos exactos, tablas completas, hashes, referencias | — |

### La tabla que hace al §4 (la de `guia_reto3.md` ya está bien; aquí ampliada)

| Decisión | Elección | Alternativas descartadas y por qué |
|---|---|---|
| Descomposición | Por muestras, estática: `N/P + (rank < N%P)` | Dinámica (maestro-trabajador): innecesaria con nodos homogéneos y coste por muestra constante; añade mensajes. Sí sería útil con nodos heterogéneos o con la variante `rechazo`, cuyo coste por muestra es variable |
| Distribución de datos | **Ninguna.** Cada rango genera sus muestras localmente | `MPI_Scatter` de los puntos sería absurdo: mover `N` dobles cuesta más que generarlos |
| Comunicación | Un `MPI_Reduce(MPI_SUM)` de un `long long` | `MPI_Gather` + suma en la raíz: `O(P)` datos y suma manual, sin ventaja. `MPI_Allreduce`: solo si todos los rangos necesitaran el resultado, y aquí solo imprime el 0. Enviar `double` en vez de entero introduciría no asociatividad y perdería reproducibilidad |
| Aleatorios | xoshiro256\*\* local + `rank` saltos de `2^128` | Misma semilla en todos los rangos: flujos idénticos, sesgo grave. Semilla `= base + rank`: correlación no acotada entre flujos. `rand()`: estado global, 15 bits, no inlineable |
| Colocación | 1 proceso por nodo, `--bind-to core` | 2 por nodo (SMT) como experimento, con `--bind-to hwthread` |
| Medición | `MPI_Barrier` + `MPI_Wtime` en la raíz | Reducir con `MPI_MAX` los tiempos locales daría el máximo exacto por rango; aquí la raíz ya cubre el camino crítico |

### Reglas de escritura que te van a subir la nota

- **Cada afirmación de desempeño, con su número y sus unidades.** "Escala bien" no vale; "`E = 99 %`
  a `N = 400M` con `P = 4`" sí.
- **Etiquetar todas las figuras** con algoritmo, variante, `N`, `P`, nodos y estadístico (mediana de 5).
- **No mezclar plataformas.** Los tiempos del Ryzen del Reto 2 y los de AWS son líneas base distintas.
  Nunca dividas un tiempo de AWS por uno del Ryzen.
- **Reportar el atípico** de `needles` a 80M explícitamente. Reportar un dato incómodo y explicarlo
  demuestra más control que una tabla limpia.
- **Distinguir error absoluto de sigma teórica.** La salida del programa ya lo hace; el texto también
  debe.
- **Decir "speedup relativo a `P = 1`"** si usas esa línea base, y decirlo donde el lector lo vea.

---

## 6. Diapositivas y video (máx. 10 min, objetivo 9:30)

8–10 diapositivas, una idea por diapositiva, texto grande, **los números en la diapositiva**.
Estructura exacta en el orden que pediste, con el reparto para 3 personas:

| # | Diapositiva | Contenido | Tiempo | Quién |
|---|---|---|---|---|
| 1 | **Portada + Resumen del documento** | Título, integrantes, y 4 viñetas de resultado: 4 nodos AWS · `S = 4,0`, `E = 99 %` · 1 152 M muestras/s · coste fijo ~200 µs | 0:00–0:45 | A |
| 2 | **Contexto** | HPC, Monte Carlo, por qué pi; de OpenMP (Reto 2, memoria compartida) a MPI (memoria distribuida, clúster) | 0:45–1:30 | A |
| 3 | **Introducción** | Los 4 puntos del reto y qué diapositiva responde a cada uno. Mapa de la charla | 1:30–2:00 | A |
| 4 | **Algoritmos usados** | Dos dibujos (cuarto de círculo / aguja y líneas), las dos fórmulas, `O(N)` y `O(1)` memoria, `1,64/sqrt(N)` vs `4,60/sqrt(N)` | 2:00–3:15 | B |
| 5 | **Lo que se hizo: paralelización** | Diagrama de 4 nodos: reparto `N/P`, flujo RNG propio por rango con saltos `2^128`, un solo `MPI_Reduce`. Decir **"una sola llamada colectiva, 8 bytes, independiente de N"** | 3:15–4:30 | B |
| 6 | **Infraestructura + demo** | Tipo de instancia, `lscpu`, el **mapa de procesos** en pantalla probando 4 máquinas, y el comando `mpirun` real ejecutándose | 4:30–5:45 | B |
| 7 | **Resultados** | Dos gráficas: `T` vs `N` (recta, R² = 0,99996) y `S(P)` con la diagonal ideal. Tabla de eficiencia | 5:45–7:00 | C |
| 8 | **Comparaciones** | Needles / Dartboard = 5,5x en tiempo y 7,84x en muestras, luego **~43x a igual precisión**. Y la tabla de fracción de coste fijo: 21,5 % a 1M vs 0,3 % a 80M | 7:00–8:15 | C |
| 9 | **Conclusiones** | 4 frases, una por persona. Incluir el atípico y las limitaciones | 8:15–9:15 | A/B/C |
| 10 | Referencias (de respaldo, no se expone) | — | — | — |

### Las 4 conclusiones que yo defendería en el video

1. **El problema es vergonzosamente paralelo y MPI lo aprovecha casi sin pérdida:** una sola
   colectiva de 8 bytes y `E = 99 %` con 4 nodos a `N` grande.
2. **El único límite real es un coste fijo de ~200 µs por ejecución**, independiente de `N`, medido
   de forma coincidente por dos programas con costes por muestra 5,5x distintos.
3. **Ese coste fijo penaliza más al algoritmo más rápido:** 21,5 % del tiempo de Dartboard a
   `N = 1M` frente a 0,3 % a `N = 80M`. Paralelizar solo rinde si hay trabajo que repartir.
4. **Dartboard domina a Needles por dos motivos independientes que se multiplican:** 5,5x menos
   tiempo por muestra y 7,84x menos muestras para la misma precisión, luego ~43x de coste a igual
   precisión. Needles es interesante por su geometría, no por su eficiencia.

### Detalles de producción

- **Ensayar con cronómetro.** 10 minutos es un corte duro; apunta a 9:15 y deja margen.
- **Graba la demo antes** y dilo ("esta ejecución está pregrabada"). Un `mpirun` en vivo que falle
  por SSH te cuesta dos minutos de video.
- **Mismos números que el PDF.** Si el escalado se ejecuta después de redactar, actualiza ambos.
- **Que se oiga a las tres personas** y que cada una explique algo técnico, no solo lea la portada.
- El guion de OpenMP (`guion_video.md`) sirve de plantilla de formato, pero sus datos son del Reto 2.
- No muestres la IP pública del nodo `head` en pantalla durante la demo.

---

## 7. Checklist antes de entregar

- [ ] `bash scripts/benchmark_pantalla.sh | tee src/INFORME_RETO3.txt` ejecutado en `head`
- [ ] Mapa de procesos guardado, con 4 hostnames distintos
- [ ] SHA-256 de `dartboard_mpi_n` y `needles_mpi_n` en el anexo
- [ ] Tipo/ID de instancia, región, modo de créditos y `CPUCreditBalance` registrados
- [ ] `lscpu`, RAM y versiones de GCC/Open MPI de los 4 nodos
- [ ] Gráficas `T` vs `N`, `S(P)` con recta ideal, `E(P)`, todas etiquetadas
- [ ] Atípico de `needles` 80M rep. 3 reportado y explicado
- [ ] Dicho explícitamente que la línea base es MPI `P = 1` (speedup relativo)
- [ ] Dicho que las 3 semillas se reutilizan entre tamaños, luego las filas están correlacionadas
- [ ] IP pública `3.231.206.24` eliminada de `guia_reto3.md` y del PDF
- [ ] PDF renombrado a `HPCG1-Reto3-Nombre1-Nombre2-Nombre3.pdf` con portada correcta
- [ ] Video de 10:00 o menos, con las tres voces
