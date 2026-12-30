#ifndef CONV1_TEST_H
#define CONV1_TEST_H
#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/mman.h>
#include <sys/ioctl.h>
#include <time.h>
#include "../driver/conv1_ioctl.h"

#define NIN 150528
#define NW 9408
#define NOUT 802816
#define DDR 0xC8000000UL
#define DDR_SIZE 0x00400000UL
#define WOFF 0x40000
#define OOFF 0x80000
static void io_fence(void) {
    __asm__ volatile("fence iorw, iorw" ::: "memory");
}
static double now_sec(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec + t.tv_nsec / 1e9;
}
static int read_exact(const char *name, void *buf, size_t len) {
    FILE *f = fopen(name, "rb");
    if (!f) { perror(name); return -1; }
    size_t n = fread(buf, 1, len, f);
    int extra = fgetc(f);
    fclose(f);
    return n == len && extra == EOF ? 0 : -1;
}
/* Shared board test. direct=1 uses MMIO; real=1 uses the exported ONNX tensors. */
static int run_test(int direct, int real) {
    static int8_t image[NIN], weight[NW];
    static int32_t expected[NOUT], actual[NOUT];
    struct conv1_info info = {0};
    int rc = 1, dev = -1, mem = -1;
    volatile uint32_t *reg = MAP_FAILED;
    volatile uint8_t *ddr = MAP_FAILED;
    if (real) {
        if (read_exact("conv1_input.i8", image, sizeof(image)) ||
            read_exact("conv1_weight.i8", weight, sizeof(weight)) ||
            read_exact("conv1_expected.i32", expected, sizeof(expected))) {
            fprintf(stderr, "Invalid input files\n"); return 1;
        }
    } else {
        for (int i = 0; i < NIN; i++) image[i] = 1;
        for (int c = 0; c < 64; c++)
            for (int k = 0; k < 147; k++) weight[c*147+k] = c+1;
        for (int c=0;c<64;c++) for(int y=0;y<112;y++) for(int x=0;x<112;x++) {
            int n=0;
            for(int ky=0;ky<7;ky++) for(int kx=0;kx<7;kx++) {
                int iy=2*y+ky-3, ix=2*x+kx-3;
                if(iy>=0&&iy<224&&ix>=0&&ix<224) n++;
            }
            expected[c*12544+y*112+x]=n*3*(c+1);
        }
    }
    mem = open("/dev/mem", O_RDWR | O_SYNC);
    if (mem < 0) { perror("open mem"); goto done; }
    if (direct) {
        reg = mmap(NULL, 4096, PROT_READ|PROT_WRITE, MAP_SHARED, mem, 0x60040000);
        if (reg == MAP_FAILED) { perror("MMIO mmap"); goto done; }
        info.hw_id=reg[0x2c/4]; info.status=reg[1];
    } else {
        dev = open("/dev/conv1", O_RDWR);
        if (dev < 0 || ioctl(dev, CONV1_GET_INFO, &info) < 0) {
            perror("conv1"); goto done;
        }
    }
    printf("HW_ID = 0x%08X\n", info.hw_id);
    if (info.hw_id != 0x08147001 || (info.status & 5)) goto done;
    ddr = mmap(NULL, DDR_SIZE, PROT_READ|PROT_WRITE, MAP_SHARED, mem, DDR);
    if(ddr == MAP_FAILED) { perror("DDR mmap"); goto done; }
    volatile int32_t *out=(volatile int32_t *)(ddr+OOFF);
    for(int i=0;i<NIN;i++) ddr[i]=(uint8_t)image[i];
    for(int i=0;i<NW;i++) ddr[WOFF+i]=(uint8_t)weight[i];
    for(int i=0;i<NOUT;i++) out[i]=0x12345678;
    io_fence();
    double start=now_sec();
    if(direct) {
        reg[0]=2;
        for(int i=0;i<1000 && (reg[1]&2);i++) {
            struct timespec d={0,100000}; nanosleep(&d,NULL);
        }
        if(reg[1]&2) goto done;
        reg[2]=DDR; reg[4]=DDR+WOFF; reg[6]=DDR+OOFF;
        io_fence(); reg[0]=1; io_fence();
        while(!(reg[1]&6)) {
            if(now_sec()-start>120) { fprintf(stderr,"TIMEOUT\n"); goto done; }
            struct timespec d={0,1000000}; nanosleep(&d,NULL);
        }
        info.status=reg[1]; info.cycle_count=reg[8]; info.error_code=reg[10];
    } else if(ioctl(dev, CONV1_RUN, &info)<0) { perror("CONV1_RUN"); goto done; }
    io_fence();
    if(info.status&4) goto done;
    printf("CYCLE_COUNT = %u\nHardware time = %.3f ms\nElapsed time = %.3f ms\n",
           info.cycle_count, info.cycle_count/60000.0, (now_sec()-start)*1000);
    int pass=0, fail=0;
    for(int i=0;i<NOUT;i++) {
        actual[i]=out[i];
        if(actual[i]==expected[i]) pass++;
        else { if(fail<10) printf("FAIL index=%d expected=%d actual=%d\n",i,expected[i],actual[i]); fail++; }
    }
    printf("PASS: %d\nFAIL: %d\nTOTAL: %d\n",pass,fail,NOUT);
    rc= fail != 0;
    if(real) {
        FILE *f=fopen("conv1_actual.i32","wb");
        if (!f) rc=1;
        else { if(fwrite(actual,1,sizeof(actual),f)!=sizeof(actual)) rc=1; if(fclose(f)) rc=1; }
    }
    if(!rc) puts("ALL TESTS PASSED");
done:
    if(ddr!=MAP_FAILED) munmap((void*)ddr,DDR_SIZE);
    if(reg!=MAP_FAILED) munmap((void*)reg,4096);
    if(mem>=0) close(mem);
    if(dev>=0) close(dev);
    return rc;
}
#endif
