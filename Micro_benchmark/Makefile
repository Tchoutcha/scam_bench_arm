CC      = gcc
# Raspberry Pi 5 : optimisé pour le Cortex-A76 (comme tes commandes : gcc -O3 -mcpu=cortex-a76)
CFLAGS  = -O3 -mcpu=cortex-a76 -Wall -pthread
LDLIBS  = -lm

# bench_cache   : charge sensible au cache   (bench_single.c)
# bench_nocache : charge CPU, sans cache     (bench_cpu_bound.c)
TARGETS = bench_cache bench_nocache

all: $(TARGETS)

bench_cache: bench_single.c
	$(CC) $(CFLAGS) $< -o $@ $(LDLIBS)

bench_nocache: bench_cpu_bound.c
	$(CC) $(CFLAGS) $< -o $@ $(LDLIBS)

clean:
	rm -f $(TARGETS)

.PHONY: all clean
