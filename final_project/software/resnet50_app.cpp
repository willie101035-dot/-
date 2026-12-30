#include <onnxruntime_cxx_api.h>
#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <fstream>
#include <iostream>
#include <numeric>
#include <stdexcept>
#include <string>
#include <vector>
#include <fcntl.h>
#include <unistd.h>
#include <sys/mman.h>
#include <sys/ioctl.h>
#include "../driver/conv1_ioctl.h"
using Clock=std::chrono::steady_clock;
constexpr size_t NIN=150528, NW=9408, NOUT=802816, SIZE=0x400000;
double elapsed(Clock::time_point t) {
    return std::chrono::duration<double,std::milli>(Clock::now()-t).count();
}
template<class T> std::vector<T> load(const std::string &name,size_t n) {
    std::vector<T> v(n);
    std::ifstream f(name,std::ios::binary);
    if(!f.read(reinterpret_cast<char*>(v.data()),n*sizeof(T)))
        throw std::runtime_error("Cannot read "+name);
    return v;
}
std::vector<float> run_model(Ort::Session &s,std::vector<float> &input,
                             const std::vector<int64_t> &shape) {
    Ort::AllocatorWithDefaultOptions alloc;
    auto in=s.GetInputNameAllocated(0,alloc);
    auto out=s.GetOutputNameAllocated(0,alloc);
    const char *ins[]={in.get()}, *outs[]={out.get()};
    auto mi=Ort::MemoryInfo::CreateCpu(OrtArenaAllocator,OrtMemTypeDefault);
    auto tensor=Ort::Value::CreateTensor<float>(mi,input.data(),input.size(),shape.data(),shape.size());
    auto r=s.Run(Ort::RunOptions{nullptr},ins,&tensor,1,outs,1);
    size_t n=r[0].GetTensorTypeAndShapeInfo().GetElementCount();
    const float *p=r[0].GetTensorData<float>();
    return {p,p+n};
}
struct Fpga {
    int dev=-1, mem=-1;
    volatile int8_t *ddr=static_cast<volatile int8_t*>(MAP_FAILED);
    ~Fpga() {
        if(ddr!=MAP_FAILED) munmap((void*)ddr,SIZE);
        if(mem>=0) close(mem);
        if(dev>=0) close(dev);
    }
};
std::vector<float> run_fpga(const std::vector<float> &a,const std::vector<int8_t> &w,
                            const std::vector<float> &sw) {
    if(a.size()!=NIN||w.size()!=NW||sw.size()!=64) throw std::runtime_error("Invalid tensor");
    float max_value=0;
    for(float v:a) max_value=std::max(max_value,std::abs(v));
    float si=std::max(max_value/127.0f,1e-12f);
    Fpga f;
    f.dev=open("/dev/conv1",O_RDWR);
    conv1_info info{};
    if(f.dev<0||ioctl(f.dev,CONV1_GET_INFO,&info)<0||info.hw_id!=0x08147001||(info.status&5))
        throw std::runtime_error("FPGA not ready");
    f.mem=open("/dev/mem",O_RDWR|O_SYNC);
    if(f.mem<0) throw std::runtime_error("Cannot open /dev/mem");
    f.ddr=static_cast<volatile int8_t*>(mmap(nullptr,SIZE,PROT_READ|PROT_WRITE,MAP_SHARED,f.mem,0xC8000000UL));
    if(f.ddr==MAP_FAILED) throw std::runtime_error("DDR mmap failed");
    for(size_t i=0;i<a.size();i++) f.ddr[i]=static_cast<int8_t>(std::clamp(std::nearbyint(a[i]/si),-127.0f,127.0f));
    for(size_t i=0;i<w.size();i++) f.ddr[0x40000+i]=w[i];
    __asm__ volatile("fence iorw, iorw" ::: "memory");
    auto t=Clock::now();
    if(ioctl(f.dev,CONV1_RUN,&info)<0) {
        std::cerr<<"STATUS="<<info.status<<" ERROR_CODE="<<info.error_code<<"\n";
        throw std::runtime_error("FPGA convolution failed");
    }
    double driver_ms=elapsed(t);
    __asm__ volatile("fence iorw, iorw" ::: "memory");
    auto out=reinterpret_cast<volatile int32_t*>(f.ddr+0x80000);
    std::vector<float> feature(NOUT);
    for(int c=0;c<64;c++) for(int i=0;i<12544;i++)
        feature[c*12544+i]=static_cast<float>(out[c*12544+i])*(si*sw[c]);
    std::cout<<"Cycle count: "<<info.cycle_count<<"\nHardware time: "<<info.cycle_count/60000.0
             <<" ms\nDriver time: "<<driver_ms<<" ms\n";
    return feature;
}
void print_top5(const std::vector<float> &logits) {
    std::vector<int> idx(logits.size());
    std::iota(idx.begin(),idx.end(),0);
    std::sort(idx.begin(),idx.end(),[&](int a,int b){return logits[a]>logits[b];});
    float m=*std::max_element(logits.begin(),logits.end());
    double total=0;
    for(float v:logits) total+=std::exp(v-m);
    for(size_t i=0;i<std::min<size_t>(5,idx.size());i++)
        printf("%zu. index=%d score=%.6f%%\n",i+1,idx[i],std::exp(logits[idx[i]]-m)/total*100.0);
}
int main(int argc,char **argv) {
    if(argc!=2) {std::cerr<<"Usage: ./resnet50_app cpu|fpga\n";return 1;}
    try {
        Ort::Env env(ORT_LOGGING_LEVEL_WARNING,"ResNet50");
        Ort::SessionOptions opt;
        opt.SetIntraOpNumThreads(1); opt.SetInterOpNumThreads(1);
        opt.SetGraphOptimizationLevel(GraphOptimizationLevel::ORT_ENABLE_ALL);
        auto image=load<float>("resnet50.input.f32",NIN);
        std::vector<float> result;
        std::string mode=argv[1];
        if(mode=="cpu") {
            Ort::Session model(env,"resnet50_normalized.onnx",opt);
            std::cout<<"CPU ResNet50...\n";
            auto t=Clock::now();
            result=run_model(model,image,{1,3,224,224});
            std::cout<<"Inference time: "<<elapsed(t)<<" ms\n";
        } else if(mode=="fpga") {
            Ort::Session prefix(env,"resnet50_prefix.onnx",opt);
            Ort::Session suffix(env,"resnet50_suffix.onnx",opt);
            auto w=load<int8_t>("conv1_weight.i8",NW);
            auto sw=load<float>("conv1_weight_scale.f32",64);
            std::cout<<"FPGA ResNet50...\n";
            auto t=Clock::now();
            auto a=run_model(prefix,image,{1,3,224,224});
            auto features=run_fpga(a,w,sw);
            result=run_model(suffix,features,{1,64,112,112});
            std::cout<<"Inference time: "<<elapsed(t)<<" ms\n";
        } else throw std::runtime_error("Invalid mode");
        print_top5(result);
    } catch(const std::exception &e) {std::cerr<<"Error: "<<e.what()<<"\n";return 1;}
    return 0;
}
