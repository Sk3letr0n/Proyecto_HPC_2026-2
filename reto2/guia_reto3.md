# Guía del Reto 3: Monte Carlo con MPI

Guía consolidada del commit `19bedd9b50847b18d4bfb272ceac21a0560b19d3` y las conversaciones técnicas aportadas. Integra la revisión, los errores y sus soluciones, la ejecución y la preparación del documento y el video. Fecha: 2 de diciembre de 2026.

**Orden de exposición:** contexto e introducción → algoritmos e implementación → resultados → comparaciones → conclusiones. Las diapositivas resumen el documento en ese mismo orden.

## 1. Estado del trabajo y errores identificados

Los estimadores, el reparto con residuo y la suma global de conteos son correctos. Se reprodujeron localmente las 48 estimaciones de π y sus errores, más dos pruebas preliminares; **no se reprodujeron los tiempos de AWS**. El estudio de desempeño todavía necesita serial y MPI con diferentes cantidades de procesos en el mismo clúster.

| Prioridad | Problema encontrado | Solución y estado |
|---|---|---|
| Alta | Solo hay resultados históricos con P = 4: faltan aceleración y eficiencia. | Preparado `scripts/benchmark_mpi.py`, con serial y MPI P = 1, 2, 3, 4. **Pendiente ejecutarlo en el clúster.** |
| Alta | Falta evidencia del reparto real entre máquinas y caracterización del entorno. | Preparados inventario por nodo, hashes y mapa de procesos. Pendiente ejecutar y guardar también tipo de instancia y datos de créditos de AWS. |
| Media | Needles se describía como `2,37/√N` y 2,1 veces más muestras. | Corregidos README, guion del Reto 2 y etiqueta de `graficas.py`: corresponden `4,60/√N` y **7,84 veces** para la geometría implementada. Figura de convergencia regenerada. |
| Media | Fallo de `clock_gettime` al compilar C11 en Linux. | Macro POSIX antes de las cabeceras en los fuentes MPI y `comun.h`; `make cluster` usa además `-D_POSIX_C_SOURCE=200809L`. No incluye el perfilador de Windows. |
| Media | La referencia `1/√N` podía confundirse con la desviación del estimador. | La salida legible ahora distingue error absoluto y sigma teórica. El CSV conserva sus siete campos y las comas decimales. |
| Media | Script versionado y tabla histórica tienen formatos distintos. | Se conserva `src/benchmark.sh` como versión CSV histórica y se añade `scripts/benchmark_pantalla.sh`, adaptado del script propuesto en la conversación. Su formato es consistente con la tabla; no certifica cuál archivo se ejecutó originalmente. |
| Baja | Needles devolvía π = 0 si no había cruces. | Corregido en serial, OpenMP y MPI: informa error y no emite una estimación falsa. MPI propaga el estado fuera del tramo medido y finaliza en todos los rangos. |
| Baja | La ayuda MPI terminaba sin `MPI_Finalize`. | Corregida la ruta de `-h`/`--help` en ambos programas MPI. |

El filtro CSV original rechazaba el tiempo con coma decimal. El filtro corregido del commit acepta las líneas registradas. La causa del segundo fallo de extracción no quedó demostrada; editar `benchmark.sh` y ejecutar `benchmarks.sh` sigue siendo solo una hipótesis. Los nuevos scripts validan programa, variante, P, N y números antes de aceptar una fila.

## 2. Ejecución práctica en Linux/Open MPI

Los comandos siguientes se ejecutan con el usuario `cluster`. Se presupone SSH configurado entre `head`, `wn1`, `wn2`, `wn3`, y herramientas `make`, GCC, Open MPI y Python 3. No hay que usar el objetivo `make all`, que conserva herramientas del Reto 2 específicas de Windows.

### 2.1. Llevar esta versión a head

Si tienes acceso SSH desde tu equipo, desde la raíz del repositorio en PowerShell, sustituye `IP_HEAD` por el destino real:

```powershell
ssh cluster@3.231.206.24 'mkdir -p ~/montecarlo'
scp -r .\reto2\src .\reto2\scripts .\reto2\Makefile cluster@3.231.206.24:montecarlo/
```

En head, coloca `src/`, `scripts/` y `Makefile` directamente dentro de `~/montecarlo`. Evita editar a mano copias distintas. Los scripts no necesitan permisos de ejecución si se invocan mediante `bash` o `python3`.

### 2.2. Compilar, copiar y comprobar

```bash
cd ~/montecarlo
bash scripts/preparar_cluster.sh datos/preparacion_reto3_01
bash scripts/inventario_cluster.sh datos/inventario_reto3_01
```

`preparar_cluster.sh` recompila con `make -B cluster`, copia fuentes, scripts y cuatro binarios a los workers y comprueba SHA-256 de fuentes y ejecutables. Usa el mismo directorio absoluto en todas las máquinas. El primer nodo se considera la máquina local: **ejecutar desde head**. Se guardan comandos de compilación y resultados de hashes en la carpeta indicada.

`inventario_cluster.sh` registra por nodo hostname, SO, `lscpu`, RAM, versiones del compilador y MPI y hashes. También ejecuta `hostname` con cuatro rangos y guarda `mapa.log`. Revisar que las máquinas identificadas son distintas y corresponden a las instancias previstas.

Para otros nombres o usuario, configurar antes de ambos scripts:

```bash
export NODOS='head wn1 wn2 wn3'
export SSH_USER=cluster
```

Las carpetas de salida deben ser nuevas; cambia el sufijo `_01` al repetir. Si solo quieres compilar localmente, usa `make cluster` desde `~/montecarlo`.

### 2.3. Comprobación corta antes del benchmark

```bash
cd ~/montecarlo
./bin/dartboard_serial -n 1000000 -s 43 -v double
mpirun -np 1 --host head:1 --map-by ppr:1:node --bind-to core \
  ./bin/dartboard_mpi -n 1000000 -s 43 -v double
mpirun -np 4 --host head:1,wn1:1,wn2:1,wn3:1 \
  --map-by ppr:1:node --bind-to core \
  ./bin/needles_mpi -n 1000000 -s 43 -v sin
```

El primer MPI y el serial deben coincidir en π para igual semilla y núcleo. Al pasar a cuatro rangos cambia el conjunto de muestras y no se exige igualdad con serial. Un caso de robustez es `needles_mpi -n 1 -s 1 -v sin`: debe informar cero cruces y terminar con error.

### 2.4. Medición principal: serial y escalado fuerte

```bash
python3 scripts/benchmark_mpi.py --modo escalado \
  --hosts head,wn1,wn2,wn3 --procesos 1,2,3,4 \
  --n-dartboard 1000000000 --n-needles 200000000 \
  --repeticiones 5 --semilla 42 --salida datos/mpi_escalado_01
```

N permanece fijo dentro de cada algoritmo. Los tamaños son un punto de partida, no una garantía de duración: ajustar después de una prueba corta. El script hace un calentamiento por configuración, lo excluye del CSV y alterna el orden de configuraciones entre repeticiones. La semilla queda fija para medir tiempo con el mismo trabajo por configuración.

La línea base serial se lanza mediante `mpirun -np 1`, en head y con la misma afinidad que MPI P = 1. El tiempo interno serial excluye ese lanzamiento. Esto permite comparar los núcleos bajo la misma colocación; el tiempo externo se etiqueta por separado.

Archivos generados:

| Archivo | Contenido |
|---|---|
| `crudos.csv` | Una fila por ejecución medida: N, semilla, repetición, P, hosts, π, error y tiempos interno y externo. Separador coma, decimal punto. |
| `resumen.csv` | Media, mediana, mínimo, máximo, desviación temporal y rendimiento `N/mediana(T)`. |
| `speedup.csv` | `S = mediana(T_serial)/mediana(T_MPI)`, `E = S/P` y aceleración relativa a MPI P = 1. Solo usa baselines de igual algoritmo, variante y N. |
| `calidad.csv` | Dispersión y RMSE cuando hay más de una semilla distinta. Repetir una semilla no aumenta la muestra estadística. |
| `metadatos.json`, `logs/` | Argumentos, hashes, comandos exactos, versiones, mapa de procesos y stdout/stderr de cada ejecución, incluidos calentamientos. |

El script convierte explícitamente las comas decimales del programa. `LC_ALL=C` estabiliza el procesamiento posterior; no reemplaza esa conversión. Ante fallo, salida duplicada o tiempo inválido, detiene el barrido y conserva los logs y las filas ya escritas. No sobreescribe una corrida anterior.

### 2.5. Experimentos complementarios

**Optimización y ocho procesos, opcional:** incluye `entero` y `rechazo`; P = 8 coloca dos rangos por nodo, con afinidad a hilos de hardware. Requiere confirmar dos vCPU disponibles por nodo.

```bash
python3 scripts/benchmark_mpi.py --modo escalado \
  --procesos 1,2,3,4,8 --optimizadas --repeticiones 5 \
  --salida datos/mpi_optimizaciones_01
```

**Precisión:** veinte semillas por N, separadas de las repeticiones temporales. Por defecto se usan las semillas 43–62; los resultados entre distintos N pueden estar correlacionados por reutilizar semillas, pero cada N tiene veinte realizaciones diferentes.

```bash
python3 scripts/benchmark_mpi.py --modo calidad --procesos 4 \
  --tamanos 100000,1000000,10000000 --semillas 20 \
  --salida datos/mpi_calidad_01
```

**Tiempo frente a N:** conserva el conjunto de ocho tamaños del benchmark histórico, con cinco repeticiones y semillas registradas. No es escalado débil: P sigue fijo.

```bash
python3 scripts/benchmark_mpi.py --modo barrido --procesos 4 \
  --repeticiones 5 --salida datos/mpi_barrido_01
```

**Tabla en pantalla:** adaptación del script de la conversación; usa tres repeticiones, semillas 43–45 y los ocho tamaños históricos. No calcula medias ni medianas.

```bash
bash scripts/benchmark_pantalla.sh
```

**Analizar la tabla existente sin ejecutar MPI:** desde `reto2/` o la copia equivalente en head:

```bash
python3 scripts/importar_resultados_mpi.py src/RESULTADO.txt \
  --salida datos/mpi_historico_01
```

La importación conserva los tiempos reportados, deja desconocido el tiempo externo y no inventa speedup. Para regenerar resúmenes de una corrida parcial, elegir otra carpeta:

```bash
python3 scripts/resumir_mpi.py datos/mpi_escalado_01/crudos.csv \
  --salida datos/mpi_resumen_recuperado_01
```

### 2.6. Créditos de CPU y entorno AWS

Registrar tipo e ID de cada instancia, región, modo Standard/Unlimited y `CPUCreditBalance` antes y después de la serie. En Standard, agotar créditos puede limitar el rendimiento; en Unlimited el comportamiento es distinto. No atribuir una caída de rendimiento a créditos sin métricas ni cambiar de modo automáticamente.

Si dispones de AWS CLI configurada, estas consultas son de lectura; definir primero los valores reales para cada instancia:

```bash
export INSTANCE_ID='i-ID_REAL'
export AWS_REGION='REGION_REAL'
aws ec2 describe-instance-credit-specifications \
  --instance-ids "$INSTANCE_ID" --region "$AWS_REGION"
aws cloudwatch get-metric-statistics --namespace AWS/EC2 \
  --metric-name CPUCreditBalance --dimensions "Name=InstanceId,Value=$INSTANCE_ID" \
  --start-time "$(date -u -d '30 minutes ago' +%Y-%m-%dT%H:%M:%SZ)" \
  --end-time "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  --period 300 --statistics Average Minimum --region "$AWS_REGION"
```

También puedes obtener estos datos desde EC2/CloudWatch y guardarlos junto al inventario. AWS documenta para T3.micro, por defecto, dos vCPU, un núcleo y dos hilos por núcleo; verificar la configuración real. El beneficio de usar dos rangos por nodo se determina con las mediciones.

## 3. Documento PDF y video

### Documento

Nombre final: `HPCG1-Reto3-Nombre1-Nombre2-Nombre3.pdf`, con nombres sin espacios en el archivo. Portada con título y nombres completos de los integrantes, máximo tres. Revisar además la rúbrica completa, que no se aportó en esta revisión.

| Orden | Contenido y evidencia |
|---|---|
| Contexto e introducción | Objetivo del Reto 3, relación con el Reto 2 y diferencia entre OpenMP y MPI. |
| Algoritmos y serial | Diagramas, fórmulas, geometría `l=1, t=2`, costo O(N), memoria O(1) y precisión corregida. Reutilizar lo necesario del Reto 2. |
| Opciones e implementación MPI | Justificar reparto estático, flujo aleatorio por rango y suma de conteos; mostrar `n_local` y `MPI_Reduce`. Añadir infraestructura y metodología reproducible. |
| Resultados | Tiempo frente a N y frente a P, speedup con recta S=P, eficiencia, dispersión y RMSE frente a N. Etiquetar variante, tamaño, procesos y unidades. |
| Comparaciones y causas | Separar optimización del núcleo, paralelismo y precisión. Apoyar explicaciones en datos; las plataformas Ryzen y AWS necesitan sus propias líneas base. |
| Conclusiones | Cuatro a seis afirmaciones sustentadas por resultados; limitaciones y trabajo futuro. Referencias y comandos completos como anexos. |

Alternativas que debe discutir el punto 3 del reto:

| Decisión | Elección actual y alternativas |
|---|---|
| Reparto | `N/P + (rank < N%P)` suma exactamente N. Un reparto dinámico puede ayudar con nodos heterogéneos, a costa de coordinación; `rechazo` tiene costo variable por muestra. |
| Comunicación | `MPI_Reduce(MPI_SUM)` combina conteos. `Gather` permite sumarlos en la raíz; `Allreduce` sirve si todos requieren el resultado. No hace falta distribuir las muestras con `Scatter`, porque pueden generarse localmente. |
| Aleatorios | Estado local xoshiro256** y saltos de `2^128` por rango; segmentos sin solapamiento mientras su consumo sea menor al salto. No confundir esto con una demostración de independencia estadística. |
| Colocación | Un proceso por nodo como comparación principal; dos por nodo como experimento opcional de SMT. |

El cronómetro MPI empieza **después** de la barrera e incluye sembrado, cómputo, espera y reducción observados por la raíz. Excluye arranque, `MPI_Init`, barrera inicial, impresión y finalización. El tiempo externo medido alrededor de `mpirun` sí incluye el ciclo completo. Su diferencia no aísla únicamente SSH o comunicación.

No interpretar la ordenada de un ajuste `T=a+bN` como una medición directa de red; tampoco presentar `P·T/N` como tiempo medido individualmente por rango. Si se quiere atribuir causas concretas, instrumentar las fases y tiempos locales en una corrida adicional, calculando diferencias en el mismo reloj de cada rango y recopilándolas fuera del tramo medido.

### Video: objetivo 9:30, máximo 10 minutos

Las diapositivas resumen el documento. Este reparto supone tres personas; adaptar si son menos y asegurar intervención de todas.

| Tiempo | Responsable | Contenido |
|---|---|---|
| 0:00–1:00 | A | Portada, contexto y objetivo. |
| 1:00–2:15 | A | Dartboard y Needles: dibujos, fórmulas y precisión. |
| 2:15–3:45 | B | Opciones de paralelización, reparto, generador y reducción. |
| 3:45–5:15 | B | Infraestructura, mapa de procesos y demostración en al menos tres nodos. |
| 5:15–6:45 | C | Resultados, aceleración y eficiencia. |
| 6:45–8:15 | C | Comparaciones y causas respaldadas por los datos. |
| 8:15–9:30 | A/B/C | Una conclusión por integrante y limitaciones. |

Usar unas 8–10 diapositivas, texto legible y una idea por diapositiva. Si la demostración se graba previamente, indicarlo. Ensayar con cronómetro y usar los mismos números y condiciones que en el PDF. El guion antiguo de OpenMP es una referencia de formato, no evidencia del clúster MPI.

## Anexo A. Verificaciones y resultados conservados

Se contrastaron fuentes, reparto con residuo, bloques y equivalencia serial/MPI P=1 mediante comprobaciones locales. La revisión previa incluyó 134 comprobaciones de conteos y reparto. También se reprodujeron las 48 estimaciones históricas y sus errores (semillas 43–45). Las pruebas preliminares N=100 millones, P=4, semilla 42 dieron conteos 78 536 362 y 31 828 191, y π de 3,1414544800 y 3,1418687917, respectivamente.

La conversación del clúster es una reconstrucción del historial, no una exportación literal. Describe compilación exitosa con la macro POSIX, copias por SCP y ejecuciones con cuatro procesos. No incluye un mapa suficiente para certificar el reparto físico. La posterior tabla completa complementa el estado «benchmark pendiente» que aparecía al cierre de esa reconstrucción.

Medias y medianas siguientes calculadas posteriormente a partir de `src/RESULTADO.txt`; cada punto tiene tres repeticiones. Son tiempos reportados, no nuevas mediciones:

| N | Dartboard media / mediana (s) | Needles media / mediana (s) |
|---:|---:|---:|
| 1 000 000 | 0,001137 / 0,001140 | 0,005119 / 0,005076 |
| 2 000 000 | 0,001889 / 0,001894 | 0,009899 / 0,009921 |
| 5 000 000 | 0,004680 / 0,004681 | 0,024410 / 0,024418 |
| 10 000 000 | 0,008827 / 0,008861 | 0,048421 / 0,048301 |
| 20 000 000 | 0,017497 / 0,017555 | 0,097214 / 0,097530 |
| 40 000 000 | 0,034695 / 0,034556 | 0,192659 / 0,191809 |
| 60 000 000 | 0,052380 / 0,052421 | 0,290675 / 0,287786 |
| 80 000 000 | 0,070378 / 0,070464 | 0,384038 / 0,382682 |

A 80 millones, `N/media(T)` equivale a unos 1,137·10⁹ y 2,083·10⁸ muestras/s. Needles `sin` tarda **5,46 veces** lo que Dartboard `double` para igual N y P. No es speedup de MPI. Tres semillas no bastan para concluir superioridad estadística a partir de un error individual afortunado.

### Precisión y costo a igual precisión

```text
Dartboard: p=π/4, π̂=4H/N
sigma_D ≈ sqrt(4π−π²)/sqrt(N) = 1,64218/sqrt(N)
Needles: q=1/π, π̂=N/C, longitud 1 y separación 2
sigma_N ≈ π·sqrt(π−1)/sqrt(N) = 4,59746/sqrt(N)
Muestras para igual desviación: (4,59746/1,64218)² ≈ 7,8378
```

El coeficiente 2,37 corresponde a otra geometría, longitud igual a separación. Estos coeficientes son desviaciones estándar aproximadas, no errores absolutos garantizados. El error de una semilla no tiene que bajar monótonamente al crecer N.

- **Ryzen serial optimizado:** `(7,10/1,50) × 7,8378 ≈ 37,1` veces de costo de Needles para igual precisión estimada.
- **AWS, variantes de referencia con P=4:** `5,45676 × 7,8378 ≈ 42,8`, unas **43 veces**, bajo la hipótesis de costo aproximadamente lineal con N y rendimiento comparable al aumentar la carga. Es una proyección asintótica, no una medición directa a igual precisión ni un resultado para las variantes optimizadas.

La corrección de fórmulas, etiquetas y referencias de salida no cambia los núcleos aleatorios ni los conteos históricos. El manejo de cero cruces y la finalización MPI sí cambian casos de robustez. Las mediciones nuevas deben identificar esta versión corregida mediante sus hashes.

### Validación de los ajustes y límites

Los scripts se verifican con `bash -n` y las pruebas locales del flujo:

```bash
python3 -m unittest discover -s tests -v
```

Las pruebas del benchmark usan un lanzador simulado para comprobar parsing, colocación solicitada, preservación de logs y cálculo de estadísticas; sus tiempos sintéticos no son resultados de rendimiento. Para verificar C en esta sesión se empleó GCC y una cabecera MPI de prueba de un rango: permite contrastar conteos, ayuda y cero cruces, pero no valida colectivas distribuidas. **La ejecución real de los scripts contra AWS queda pendiente.**

## Referencias

- [MPI_Reduce](https://docs.open-mpi.org/en/v5.0.x/man-openmpi/man3/MPI_Reduce.3.html), [MPI_Wtime](https://docs.open-mpi.org/en/v5.0.x/man-openmpi/man3/MPI_Wtime.3.html) y [lanzamiento y colocación con Open MPI](https://docs.open-mpi.org/en/v5.0.x/man-openmpi/man1/mpirun.1.html).
- [Generador xoshiro256** y salto](https://prng.di.unimi.it/xoshiro256starstar.c).
- [Macros de selección de funciones de glibc](https://sourceware.org/glibc/manual/latest/html_node/Feature-Test-Macros.html).
- [Topología CPU de EC2](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/cpu-options-supported-instances-values.html) y [créditos de CPU](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/burstable-credits-baseline-concepts.html).
- [Conversación compartida del proceso](https://chatgpt.com/share/6b0e1fc1-147c-83e8-a55a-b1e1f3db0384); revisada mediante los archivos aportados `conversacion_cluster_aws.md` y `conversacionAjustes.txt`. No se necesitan rutas personales para reproducir el trabajo.
