import subprocess
import time
import csv
import os
import sys

RUNS = 20
TARGET_CORE = 3
MAX_SAFE_TEMP = 68.0
CSV_FILE = "master_20runs_results.csv"

def check_environment():
    if os.geteuid() != 0:
        print("ERREUR : run  sudo (sudo python3 eval_master_20runs.py).")
        sys.exit(1)
    res = subprocess.run("pgrep -x 'k3s-server|k3s-agent|containerd'", shell=True, capture_output=True, text=True)
    if res.stdout.strip():
        print("ERREUR : K3s ou containerd tourne encore.")
        sys.exit(1)

def lock_max_freq():
    subprocess.run("echo performance | tee /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor", shell=True, stdout=subprocess.DEVNULL)
    freq = subprocess.check_output("vcgencmd measure_clock arm", shell=True).decode().strip()
    print(f"[OK] Gouverneur verrouillé en mode 'performance' -> {freq}")

def wait_cooldown():
    while True:
        out = subprocess.check_output("vcgencmd measure_temp", shell=True).decode()
        temp = float(out.split("=")[1].split("'")[0])
        if temp <= MAX_SAFE_TEMP:
            return temp
        print(f"   [Refroidissement] Température = {temp:.1f}°C (> {MAX_SAFE_TEMP}°C). Pause 5s...")
        time.sleep(5)

check_environment()
print("1. Compilation des binaires C instrumentés...")
subprocess.run(["gcc", "-O3", "-mcpu=cortex-a76", "bench_single.c", "-o", "bench_cache"], check=True)
subprocess.run(["gcc", "-O3", "-mcpu=cortex-a76", "bench_cpu_bound.c", "-o", "bench_nocache"], check=True)

lock_max_freq()

policies_cfg = [
    ("Pin",               1, "kernel.sched_llc_vs_sched_enable=0 kernel.sched_llc_refus_max=0 kernel.sched_llc_refus_jiffies=0"),
    ("NoPin",             0, "kernel.sched_llc_vs_sched_enable=0 kernel.sched_llc_refus_max=0 kernel.sched_llc_refus_jiffies=0"),
    ("SCAM",              0, "kernel.sched_llc_vs_sched=1 kernel.sched_llc_vs_sched_enable=1 kernel.sched_llc_refus_max=0 kernel.sched_llc_refus_jiffies=0"),
    ("SCAM_v3",           0, "kernel.sched_llc_vs_sched=3 kernel.sched_llc_vs_sched_enable=1 kernel.sched_llc_refus_max=0 kernel.sched_llc_refus_jiffies=0"),
    ("SCAM_Optimise_mem", 0, "kernel.sched_llc_vs_sched=1 kernel.sched_llc_vs_sched_enable=1 kernel.sched_llc_refus_max=3 kernel.sched_llc_refus_jiffies=2"),
]

levels_cfg = [
    ("0%",   None),
    ("28%",  ["stress-ng", "--cache", "3", "--cpu-load", "37", "--timeout", "1800s"]),
    ("50%",  ["stress-ng", "--cache", "3", "--cpu-load", "67", "--timeout", "1800s"]),
    ("71%",  ["stress-ng", "--cache", "3", "--cpu-load", "95", "--timeout", "1800s"]),
    ("100%", ["stress-ng", "--cache", "4", "--cpu-load", "100", "--timeout", "1800s"]),
]

workloads_cfg = [
    ("Cache-Sensitive",     "./bench_cache"),
    ("Non-Cache-Sensitive", "./bench_nocache"),
]

events = "cpu-migrations,context-switches,l2d_cache_refill"
stress_proc = None

try:
    with open(CSV_FILE, "w", newline="") as f:
        writer = csv.writer(f)
        writer.writerow([
            "Workload", "Load_Level", "Policy", "Run",
            "Latency_ns", "Prog_Migrations", "Core_Trace",
            "Perf_CPU_Migrations", "Perf_Ctx_Switches", "Perf_L2_Refills"
        ])

        for lvl, stress_cmd in levels_cfg:
            temp = wait_cooldown()
            print(f"\n==================================================================")
            print(f"Begin : {lvl} | Température départ : {temp:.1f}°C")
            print(f"==================================================================")

            if stress_cmd:
                stress_proc = subprocess.Popen(stress_cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                time.sleep(2)

            for r in range(1, RUNS + 1):
                # Contrôle thermique à mi-parcours de chaque 
                if r == 11:
                    wait_cooldown()
                print(f"   -> Cycle {r} / {RUNS}")

                for wl_name, binary in workloads_cfg:
                    for pol, pin_mode, sysctl_args in policies_cfg:
                        subprocess.run(f"sysctl -w {sysctl_args}", shell=True, stdout=subprocess.DEVNULL)

                        cmd = ["perf", "stat", "-x,", "-e", events, binary]
                        cmd += ["1", str(TARGET_CORE)] if pin_mode == 1 else ["0"]

                        res = subprocess.run(cmd, capture_output=True, text=True)
                        parts_out = res.stdout.strip().split()
                        lat_val = float(parts_out[0])
                        prog_mig = int(parts_out[1])
                        core_trace = parts_out[2]

                        perf_mig, perf_ctx, perf_l2 = 0, 0, 0
                        for line in res.stderr.splitlines():
                            p = line.split(",")
                            if len(p) >= 3:
                                v_str, _, ev = p[:3]
                                if "cpu-migrations" in ev:
                                    perf_mig = int(v_str)
                                elif "context-switches" in ev:
                                    perf_ctx = int(v_str)
                                elif "l2d_cache_refill" in ev:
                                    perf_l2 = int(v_str)

                        writer.writerow([
                            wl_name, lvl, pol, r,
                            f"{lat_val:.4f}", prog_mig, core_trace,
                            perf_mig, perf_ctx, perf_l2
                        ])
                        f.flush()
                        time.sleep(0.08)

            if stress_proc:
                stress_proc.terminate()
                subprocess.run("killall -q stress-ng", shell=True)
                stress_proc = None
                time.sleep(3)

finally:
    print("\nNettoyage et remise en état du Pi 5...")
    if stress_proc:
        stress_proc.terminate()
    subprocess.run("killall -q stress-ng", shell=True)
    subprocess.run("sysctl -w kernel.sched_llc_vs_sched_enable=0 kernel.sched_llc_refus_max=0 kernel.sched_llc_refus_jiffies=0", shell=True, stdout=subprocess.DEVNULL)
    subprocess.run("echo ondemand | tee /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor", shell=True, stdout=subprocess.DEVNULL)
    print(f"Terminé ! Toutes les données sont sauvegardées dans : {CSV_FILE}")
