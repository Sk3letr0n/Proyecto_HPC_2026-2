/* ============================================================================
 *  needles_mpi.c - PI por Monte Carlo, metodo BUFFON'S NEEDLES, VERSION MPI
 *  Proyecto HPC 2026-2 - Reto 3 (reutiliza los nucleos del Reto 2)
 *
 *  Paralelizacion con MPI para un cluster de N nodos.
 *  Agujas de longitud l = 1 sobre lineas separadas t = 2:
 *      P(cruce) = 2l / (t pi) = 1/pi    =>    pi ~= N / cruces
 *
 *  Estrategia (identica a dartboard_mpi.c):
 *    1. Cada proceso MPI recibe N/P agujas (reparto equilibrado).
 *    2. Cada proceso usa un flujo RNG independiente (xo_semilla_hilo con rank).
 *    3. Cada proceso cuenta sus cruces locales.
 *    4. MPI_Reduce(MPI_SUM) suma los cruces en el proceso 0.
 *    5. El proceso 0 calcula pi = N / cruces_global e imprime.
 *
 *  Conteos: una reduccion al final. Se difunde el estado de salida fuera
 *  del tramo medido para que cero cruces sea un error en todos los rangos.
 *
 *  Variantes (-v):
 *    sin      xoshiro256** + sin(theta): nucleo de referencia. Cada muestra
 *             requiere 2 aleatorios + sin(), que es el cuello de botella
 *             computacional (~50 ns por muestra en x86-64).
 *    rechazo  OPTIMIZACION DE CPU: angulo por muestreo por rechazo en el
 *             cuarto de circulo, sin sin()/sqrt()/pi. ~1.27 pares (u,v) por
 *             muestra (tasa de aceptacion pi/4), pero mucho mas rapido.
 *    bloques  Genera B = 1024 pares en un buffer de 16 KiB (L1d) y cuenta
 *             con un bucle separado que el compilador puede vectorizar
 *             (incluida sin() con -Ofast/-ffast-math si hay libmvec).
 *
 *  Compilacion:
 *    mpicc -D_POSIX_C_SOURCE=200809L -O2 -Wall -Wextra -std=c11 -o bin/needles_mpi src/needles_mpi.c -lm
 *
 *  Ejecucion (3 nodos, 1 proceso por nodo):
 *    mpirun -np 3 --hostfile hostfile ./bin/needles_mpi -n 1e9
 *
 *  Ejecucion (3 nodos, 2 procesos por nodo = 6 procesos):
 *    mpirun -np 6 --hostfile hostfile ./bin/needles_mpi -n 1e9
 * ========================================================================== */
#if !defined(_WIN32) && !defined(_POSIX_C_SOURCE)
#define _POSIX_C_SOURCE 200809L
#endif
#include <mpi.h>
#include "nucleos.h"

#define VARIANTES "sin | rechazo | bloques"
#define BLOQUE 1024

/* ---- Nucleos de conteo (mismos que la version serial, con rank para RNG) -- */

static long long contar_sin(long long n, uint64_t semilla, int rank) {
    xoshiro_t r; xo_semilla_hilo(&r, semilla, rank);
    long long cruces = 0;
    for (long long i = 0; i < n; i++) cruces += aguja_sin(&r);
    return cruces;
}

static long long contar_rechazo(long long n, uint64_t semilla, int rank) {
    xoshiro_t r; xo_semilla_hilo(&r, semilla, rank);
    long long cruces = 0;
    for (long long i = 0; i < n; i++) cruces += aguja_rechazo(&r);
    return cruces;
}

static long long contar_bloques(long long n, uint64_t semilla, int rank) {
    double xs[BLOQUE], th[BLOQUE];
    xoshiro_t r; xo_semilla_hilo(&r, semilla, rank);
    long long cruces = 0;
    for (long long base = 0; base < n; base += BLOQUE) {
        int m = (n - base < BLOQUE) ? (int)(n - base) : BLOQUE;
        for (int i = 0; i < m; i++) { xs[i] = xo_double(&r); th[i] = xo_double(&r) * (M_PI / 2); }
        int local = 0;
        for (int i = 0; i < m; i++)
            local += xs[i] <= 0.5 * sin(th[i]);
        cruces += local;
    }
    return cruces;
}

/* ---- Impresion adaptada a MPI ------------------------------------------- */
/*
 *  Descomposicion del tiempo de pared que observa la raiz:
 *
 *      t  =  t_med             trabajo util (media del computo por rango)
 *         + (t_max - t_med)    DESBALANCEO: lo que esperan los rangos rapidos
 *         + (t - t_max)        SINCRONIZACION: barrera inicial + reducciones
 *
 *  Los tres sumandos son exclusivos y suman t, asi que sus porcentajes dan
 *  100 %. Con P=1 los tres tiempos por rango coinciden y el desbalanceo es
 *  cero por definicion, lo que sirve de comprobacion de cordura.
 *
 *  Antes solo se imprimia t, que es el MAXIMO entre rangos mas la reduccion:
 *  un unico numero con los tres efectos fusionados. Medirlos por separado es
 *  lo que convierte "el resto sera desbalanceo" en un dato.
 */
static void imprimir_mpi(const char *programa, const opciones_t *op,
                         int procesos, double pi, double t,
                         double t_max, double t_min, double t_med) {
    double err = fabs(pi - M_PI);
    if (op->csv) {
        char spi[32], serr[32], st[32], sx[32], sn[32], sm[32];
        snprintf(spi,  sizeof spi,  "%.10f", pi);
        snprintf(serr, sizeof serr, "%.3e",  err);
        snprintf(st,   sizeof st,   "%.6f",  t);
        snprintf(sx,   sizeof sx,   "%.6f",  t_max);
        snprintf(sn,   sizeof sn,   "%.6f",  t_min);
        snprintf(sm,   sizeof sm,   "%.6f",  t_med);
        coma_decimal(spi); coma_decimal(serr); coma_decimal(st);
        coma_decimal(sx);  coma_decimal(sn);  coma_decimal(sm);
        /* 10 campos: los 7 historicos sin cambios, mas t_max, t_min, t_med.
         * El prefijo se mantiene para que lo viejo siga leyendose igual. */
        printf("%s;%s;%d;%lld;%s;%s;%s;%s;%s;%s\n", programa, op->variante,
               procesos, op->n, spi, serr, st, sx, sn, sm);
    } else {
        printf("Programa     : %s\n", programa);
        printf("Variante     : %s\n", op->variante);
        printf("Procesos MPI : %d\n", procesos);
        printf("Muestras     : %lld\n", op->n);
        printf("PI estimado  : %.10f\n", pi);
        printf("Error abs    : %.3e\n", err);
        printf("Sigma aprox  : %.3e (desviacion estandar teorica)\n", sigma_pi(programa, op->n));
        printf("Tiempo (s)   : %.6f\n", t);
        printf("Muestras/s   : %.3e\n", (double)op->n / t);
        printf("Computo max  : %.6f s  (rango mas lento)\n", t_max);
        printf("Computo min  : %.6f s  (rango mas rapido)\n", t_min);
        printf("Computo medio: %.6f s\n", t_med);
        if (t > 0.0) {
            printf("Trabajo util : %6.2f %%\n", 100.0 * t_med / t);
            printf("Desbalanceo  : %6.2f %%  (t_max - t_med)\n",
                   100.0 * (t_max - t_med) / t);
            printf("Sincronizac. : %6.2f %%  (t - t_max: barrera + reducciones)\n",
                   100.0 * (t - t_max) / t);
        }
        if (t_max > 0.0)
            printf("Dispersion   : %6.2f %%  ((t_max - t_min)/t_max entre rangos)\n",
                   100.0 * (t_max - t_min) / t_max);
    }
}

/* ---- Main --------------------------------------------------------------- */

int main(int argc, char **argv) {
    MPI_Init(&argc, &argv);
    int rank, size;
    MPI_Comm_rank(MPI_COMM_WORLD, &rank);
    MPI_Comm_size(MPI_COMM_WORLD, &size);

    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "-h") || !strcmp(argv[i], "--help")) {
            if (rank == 0) uso(argv[0], VARIANTES, "sin");
            MPI_Finalize();
            return 0;
        }
    }

    opciones_t op;
    if (!leer_opciones(argc, argv, &op, VARIANTES, "sin")) {
        MPI_Finalize();
        return 1;
    }

    long long (*f)(long long, uint64_t, int) = NULL;
    if      (!strcmp(op.variante, "sin"))     f = contar_sin;
    else if (!strcmp(op.variante, "rechazo")) f = contar_rechazo;
    else if (!strcmp(op.variante, "bloques")) f = contar_bloques;
    else {
        if (rank == 0)
            fprintf(stderr, "Variante desconocida: %s (%s)\n", op.variante, VARIANTES);
        MPI_Finalize();
        return 1;
    }

    long long n_local = op.n / size + (rank < op.n % size ? 1 : 0);

    MPI_Barrier(MPI_COMM_WORLD);
    double t0 = MPI_Wtime();

    /* Cronometro propio de ESTE rango, solo alrededor del computo. Es lo que
     * permite separar luego trabajo util, desbalanceo y sincronizacion. */
    double c0 = MPI_Wtime();
    long long local_cruces = f(n_local, op.semilla, rank);
    double t_local = MPI_Wtime() - c0;

    long long global_cruces = 0;
    MPI_Reduce(&local_cruces, &global_cruces, 1, MPI_LONG_LONG, MPI_SUM,
               0, MPI_COMM_WORLD);

    double t = MPI_Wtime() - t0;

    /* Las tres reducciones de tiempos van FUERA del cronometro principal: son
     * 8 bytes cada una (del orden de microsegundos) y no deben contaminar el
     * tiempo que se reporta. Las llaman TODOS los rangos, son colectivas. */
    double t_max = 0.0, t_min = 0.0, t_sum = 0.0;
    MPI_Reduce(&t_local, &t_max, 1, MPI_DOUBLE, MPI_MAX, 0, MPI_COMM_WORLD);
    MPI_Reduce(&t_local, &t_min, 1, MPI_DOUBLE, MPI_MIN, 0, MPI_COMM_WORLD);
    MPI_Reduce(&t_local, &t_sum, 1, MPI_DOUBLE, MPI_SUM, 0, MPI_COMM_WORLD);

    int estado = rank == 0 && global_cruces == 0;
    MPI_Bcast(&estado, 1, MPI_INT, 0, MPI_COMM_WORLD);
    if (rank == 0) {
        if (estado)
            fprintf(stderr, "Error: cero cruces; no se puede estimar PI. Aumente -n.\n");
        else
            imprimir_mpi("needles_mpi", &op, size,
                         (double)op.n / (double)global_cruces, t,
                         t_max, t_min, t_sum / size);
    }

    MPI_Finalize();
    return estado;
}
