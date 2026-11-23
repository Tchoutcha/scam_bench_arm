#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <time.h>
#include <sched.h>

#define WORKING_SET_KB 256
#define CACHE_LINE_SIZE 64
#define NUM_ELEMENTS ((WORKING_SET_KB * 1024) / CACHE_LINE_SIZE)
#define WARMUP_ITERATIONS 50000000
#define MEASURE_ITERATIONS 100000000

typedef struct Node {
    struct Node *next;
    uint8_t padding[CACHE_LINE_SIZE - sizeof(struct Node *)];
} Node;

void pin_to_core(int core_id) {
    cpu_set_t cpuset;
    CPU_ZERO(&cpuset);
    CPU_SET(core_id, &cpuset);
    if (sched_setaffinity(0, sizeof(cpu_set_t), &cpuset) != 0) exit(EXIT_FAILURE);
}

void unpin_cores() {
    cpu_set_t cpuset;
    CPU_ZERO(&cpuset);
    for (int i = 0; i < 4; i++) CPU_SET(i, &cpuset);
    if (sched_setaffinity(0, sizeof(cpu_set_t), &cpuset) != 0) exit(EXIT_FAILURE);
}

static inline uint64_t get_time_ns() {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000000000ULL + (uint64_t)ts.tv_nsec;
}

int main(int argc, char *argv[]) {
    int pin_mode = (argc > 1) ? atoi(argv[1]) : 0;
    int target_core = (argc > 2) ? atoi(argv[2]) : 3;

    if (pin_mode == 1) {
        pin_to_core(target_core);
        if (sched_getcpu() != target_core) return 1;
    } else {
        unpin_cores();
    }

    Node *array;
    if (posix_memalign((void **)&array, CACHE_LINE_SIZE, NUM_ELEMENTS * sizeof(Node)) != 0) return 1;

    int *indices = malloc(NUM_ELEMENTS * sizeof(int));
    for (int i = 0; i < NUM_ELEMENTS; i++) indices[i] = i;

    srand(42);
    for (int i = NUM_ELEMENTS - 1; i > 0; i--) {
        int j = rand() % (i + 1);
        int temp = indices[i];
        indices[i] = indices[j];
        indices[j] = temp;
    }

    for (int i = 0; i < NUM_ELEMENTS - 1; i++) {
        array[indices[i]].next = &array[indices[i + 1]];
    }
    array[indices[NUM_ELEMENTS - 1]].next = &array[indices[0]];
    free(indices);

    Node *curr = array;
    for (int i = 0; i < WARMUP_ITERATIONS; i++) curr = curr->next;

    int last_cpu = sched_getcpu();
    int total_migrations = 0;
    char core_trace[256];
    int trace_len = snprintf(core_trace, sizeof(core_trace), "%d", last_cpu);

    uint64_t t_start = get_time_ns();
    for (int i = 0; i < MEASURE_ITERATIONS; i++) {
        curr = curr->next;
        if ((i & 4095) == 0) {
            int current_cpu = sched_getcpu();
            if (current_cpu != last_cpu) {
                total_migrations++;
                last_cpu = current_cpu;
                if (trace_len < (int)sizeof(core_trace) - 5) {
                    trace_len += snprintf(core_trace + trace_len, sizeof(core_trace) - trace_len, "->%d", current_cpu);
                }
            }
        }
    }
    uint64_t t_end = get_time_ns();

    if (curr == NULL) printf("Impossible\n");
    printf("%.4f %d %s\n", (double)(t_end - t_start) / MEASURE_ITERATIONS, total_migrations, core_trace);

    free(array);
    return 0;
}
