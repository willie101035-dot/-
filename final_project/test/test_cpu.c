#define _POSIX_C_SOURCE 200809L
#include <stdio.h>
#include <stdint.h>
#include <time.h>
static int8_t image[150528], weight[9408];
static int32_t output[802816];
static double now_sec(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC,&t);
    return t.tv_sec+t.tv_nsec/1e9;
}
__attribute__((noinline))
void conv1(const int8_t *img,const int8_t *w,int32_t *out) {
    for(int c=0;c<64;c++) for(int y=0;y<112;y++) for(int x=0;x<112;x++) {
        int32_t sum=0;
        for(int ic=0;ic<3;ic++) for(int ky=0;ky<7;ky++) for(int kx=0;kx<7;kx++) {
            int iy=y*2+ky-3, ix=x*2+kx-3;
            if(iy>=0&&iy<224&&ix>=0&&ix<224) sum+=img[ic*224*224+iy*224+ix]*w[c*147+ic*49+ky*7+kx];
        }
        out[c*12544+y*112+x]=sum;
    }
}
int main(void) {
    for(int i=0;i<150528;i++) image[i]=1;
    for(int c=0;c<64;c++) for(int k=0;k<147;k++) weight[c*147+k]=c+1;
    double start=now_sec(); conv1(image,weight,output);
    double ms=(now_sec()-start)*1000;
    int pass=0, fail=0;
    for(int c=0;c<64;c++) for(int y=0;y<112;y++) for(int x=0;x<112;x++) {
        int n=0;
        for(int ky=0;ky<7;ky++) for(int kx=0;kx<7;kx++) {
            int iy=2*y+ky-3, ix=2*x+kx-3;
            if(iy>=0&&iy<224&&ix>=0&&ix<224) n++;
        }
        if(output[c*12544+y*112+x]==n*3*(c+1)) pass++; else fail++;
    }
    printf("CPU time: %.3f ms\nPASS: %d\nFAIL: %d\n",ms,pass,fail);
    return fail!=0;
}
