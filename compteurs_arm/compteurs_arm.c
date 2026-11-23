// compteur_arm.c - Calibration du compteur de partage sur ARM.
// Mode "partage" : deux fils, figés sur deux cœurs différents, se passent UNE ligne de cache N fois
//   (chacun écrit à son tour) -> environ 2 x N transferts de ligne modifiée entre cœurs.
// Mode "prive"   : même travail, mais chaque fil écrit sur SA propre ligne -> aucun transfert.
// Usage : ./compteur_arm <partage|prive> [N=1000000] [coeur_a=1] [coeur_b=2]
#define _GNU_SOURCE
#include <pthread.h>
#include <sched.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

struct ligne { volatile long v; char pad[64 - sizeof(long)]; } __attribute__((aligned(64)));
static struct ligne partagee, privee[2];
static long N; static int partage; static int coeurs[2];

static void figer(int c) { cpu_set_t s; CPU_ZERO(&s); CPU_SET(c, &s); pthread_setaffinity_np(pthread_self(), sizeof s, &s); }

static void *fil(void *arg) {
    int id = (int)(long)arg;
    figer(coeurs[id]);
    if (partage) {
        for (long i = 0; i < N; i++) {
            while ((partagee.v & 1) != id) ;      // attendre son tour (la ligne arrive de l'autre cœur)
            partagee.v++;                          // écrire : la ligne repart vers l'autre cœur
        }
    } else {
        for (long i = 0; i < N; i++) {
            while ((privee[id].v & 1) != 0) ;     // même boucle, sur une ligne privée
            privee[id].v += 2;
        }
    }
    return NULL;
}

int main(int argc, char **argv) {
    if (argc < 2 || (strcmp(argv[1], "partage") && strcmp(argv[1], "prive"))) {
        fprintf(stderr, "Usage : %s <partage|prive> [N] [coeur_a] [coeur_b]\n", argv[0]); return 1;
    }
    partage = !strcmp(argv[1], "partage");
    N = argc > 2 ? atol(argv[2]) : 1000000;
    coeurs[0] = argc > 3 ? atoi(argv[3]) : 1; coeurs[1] = argc > 4 ? atoi(argv[4]) : 2;
    struct timespec t0, t1; clock_gettime(CLOCK_MONOTONIC, &t0);
    pthread_t a, b;
    pthread_create(&a, NULL, fil, (void *)0L); pthread_create(&b, NULL, fil, (void *)1L);
    pthread_join(a, NULL); pthread_join(b, NULL);
    clock_gettime(CLOCK_MONOTONIC, &t1);
    double s = (t1.tv_sec - t0.tv_sec) + (t1.tv_nsec - t0.tv_nsec) / 1e9;
    printf("mode=%s N=%ld coeurs=%d,%d duree=%.3f s  transferts attendus ~ %ld  (%.0f ns par passage)\n",
           argv[1], N, coeurs[0], coeurs[1], s, partage ? 2 * N : 0L, partage ? s * 1e9 / (2.0 * N) : 0.0);
    return 0;
}
