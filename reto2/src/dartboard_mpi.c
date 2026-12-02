/* ============================================================================
 *  dartboard_mpi.c - PI por Monte Carlo, metodo DARTBOARD, VERSION MPI
 *  Proyecto HPC 2026-2 - Reto 3 (reutiliza los nucleos del Reto 2)
 *
 *  Paralelizacion con MPI para un cluster de N nodos. El problema es
 *  "vergonzosamente paralelo": cada dardo es independiente de los demas.
 *
 *  Estrategia:
 *    1. Cada proceso MPI recibe N/P muestras (reparto equilibrado; los
 *       primeros N%P procesos reciben una muestra extra).
 *    2. Cada proceso usa un flujo RNG independiente: misma semilla base +
 *       `rank` saltos de 2^128 (xo_semilla_hilo). Esto garantiza que los
 *       flujos no se solapan y que el resultado es reproducible para un
 *       numero fijo de procesos.
 *    3. Cada proceso calcula su conteo local de aciertos.
 *    4. MPI_Reduce(MPI_SUM) suma todos los conteos locales en el proceso 0.
 *    5. El proceso 0 calcula pi = 4 * dentro_global / N e imprime.
 *
 *  Comunicacion: una sola llamada colectiva (MPI_Reduce) al final.
 *  No hay memoria compartida, ni false sharing, ni necesidad de locks.
 *
 *  Variantes (-v):
 *    double   Dos doubles por dardo con xoshiro256** (nucleo de referencia).
 *    entero   OPTIMIZACION DE CPU: un solo aleatorio de 64 bits -> dos
 *             coordenadas de 31 bits y comparacion entera.
 *    bloques  OPTIMIZACION DE MEMORIA/CPU: genera B = 1024 puntos en un
 *             buffer de 16 KiB (cabe en L1d) y los cuenta en un bucle
 *             separado que el compilador puede vectorizar.
 *
 *  Compilacion:
 *    mpicc -D_POSIX_C_SOURCE=200809L -O2 -Wall -Wextra -std=c11 -o bin/dartboard_mpi src/dartboard_mpi.c -lm
 *
 *  Ejecucion (3 nodos, 1 proceso por nodo):
 *    mpirun -np 3 --hostfile hostfile ./bin/dartboard_mpi -n 1e9
 *
 *  Ejecucion (3 nodos, 2 procesos por nodo = 6 procesos):
 *    mpirun -np 6 --hostfile hostfile ./bin/dartboard_mpi -n 1e9
 * ========================================================================== */
#if !defined(_WIN32) && !defined(_POSIX_C_SOURCE)
#define _POSIX_C_SOURCE 200809L
#endif
#include <mpi.h>
#include "nucleos.h"

#define VARIANTES "double | entero | bloques"
#define BLOQUE 1024

/* ---- Nucleos de conteo (mismos que la version serial, con rank para RNG) -- */

static long long contar_double(long long n, uint64_t semilla, int rank) {
    xoshiro_t r; xo_semilla_hilo(&r, semilla, rank);
    long long dentro = 0;
    for (long long i = 0; i < n; i++) dentro += dardo_double(&r);
    return dentro;
}

static long long contar_entero(long long n, uint64_t semilla, int rank) {
    xoshiro_t r; xo_semilla_hilo(&r, semilla, rank);
    long long dentro = 0;
    for (long long i = 0; i < n; i++) dentro += dardo_entero(&r);
    return dentro;
}

static long long contar_bloques(long long n, uint64_t semilla, int rank) {
    double xs[BLOQUE], ys[BLOQUE];
    xoshiro_t r; xo_semilla_hilo(&r, semilla, rank);
    long long dentro = 0;
    for (long long base = 0; base < n; base += BLOQUE) {
        int m = (n - base < BLOQUE) ? (int)(n - base) : BLOQUE;
        for (int i = 0; i < m; i++) { xs[i] = xo_double(&r); ys[i] = xo_double(&r); }
        int local = 0;
        for (int i = 0; i < m; i++)
            local += xs[i] * xs[i] + ys[i] * ys[i] <= 1.0;
        dentro += local;
    }
    return dentro;
}

/* ---- Impresion adaptada a MPI ------------------------------------------- */

static void imprimir_mpi(const char *programa, const opciones_t *op,
                         int procesos, double pi, double t) {
    double err = fabs(pi - M_PI);
    if (op->csv) {
        char spi[32], serr[32], st[32];
        snprintf(spi, sizeof spi, "%.10f", pi);
        snprintf(serr, sizeof serr, "%.3e", err);
        snprintf(st, sizeof st, "%.6f", t);
        coma_decimal(spi); coma_decimal(serr); coma_decimal(st);
        printf("%s;%s;%d;%lld;%s;%s;%s\n", programa, op->variante, procesos,
               op->n, spi, serr, st);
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
            if (rank == 0) uso(argv[0], VARIANTES, "double");
            MPI_Finalize();
            return 0;
        }
    }

    opciones_t op;
    if (!leer_opciones(argc, argv, &op, VARIANTES, "double")) {
        MPI_Finalize();
        return 1;
    }

    long long (*f)(long long, uint64_t, int) = NULL;
    if      (!strcmp(op.variante, "double"))  f = contar_double;
    else if (!strcmp(op.variante, "entero"))  f = contar_entero;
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

    long long local_dentro = f(n_local, op.semilla, rank);

    long long global_dentro = 0;
    MPI_Reduce(&local_dentro, &global_dentro, 1, MPI_LONG_LONG, MPI_SUM,
               0, MPI_COMM_WORLD);

    double t = MPI_Wtime() - t0;

    if (rank == 0)
        imprimir_mpi("dartboard_mpi", &op, size,
                     4.0 * (double)global_dentro / (double)op.n, t);

    MPI_Finalize();
    return 0;
}
