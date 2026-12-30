#!/bin/sh
set -e
LOADER=/root/resnet_runtime/ld-linux-riscv64-lp64d.so.1
LIBPATH=/root/resnet_runtime:/root
mkdir -p benchmark_logs
> benchmark_logs/cpu_times.txt
> benchmark_logs/fpga_times.txt
for i in 1 2 3 4 5; do
    if [ $((i % 2)) -eq 1 ]; then modes="cpu fpga"; else modes="fpga cpu"; fi
    for mode in $modes; do
        "$LOADER" --library-path "$LIBPATH" ./resnet50_app "$mode" > "benchmark_logs/${mode}_${i}.log"
        cat "benchmark_logs/${mode}_${i}.log"
        awk '/^Inference time:/ {print $3}' "benchmark_logs/${mode}_${i}.log" >> "benchmark_logs/${mode}_times.txt"
    done
done
awk 'NR==FNR {cpu+=$1; nc++; next} {fpga+=$1; nf++}
END {if(nc!=5||nf!=5) exit 1; c=cpu/nc; f=fpga/nf;
printf "CPU Average: %.3f ms\nFPGA Average: %.3f ms\nTime Saved: %.3f ms\nSpeedup: %.6f x\nReduction: %.4f %%\n",c,f,c-f,c/f,(c-f)/c*100}' benchmark_logs/cpu_times.txt benchmark_logs/fpga_times.txt
