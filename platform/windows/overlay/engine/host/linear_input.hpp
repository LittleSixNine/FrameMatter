#pragma once
#include <algorithm>
#include <array>
#include <cmath>
#include <vector>

namespace linear_input {
using RGB=std::array<double,3>;
// D50 PCS matrices from image_io.cpp, normalized for a neutral axis.
inline RGB p3(const float* px){
    auto r=px[0],g=px[1],b=px[2];
    return {1.63259229*r-.37971250*g-.25287979*b,-.15369681*r+1.16669834*g-.01300153*b,
        .01039857*r-.06281020*g+1.05241163*b};
}
inline void pro(const RGB& c,float* out){
    auto [r,g,b]=c;
    out[0]=float(.63167620*r+.21389834*g+.15442546*b);
    out[1]=float(.08320063*r+.88586345*g+.03093592*b);
    out[2]=float(-.00127582*r+.05075678*g+.95051904*b);
}
inline double luma(const RGB& c){return .228975*c[0]+.691739*c[1]+.079286*c[2];}
inline double smooth(double x){x=std::clamp(x*.25,0.,1.);return x*x*(3-2*x);}
struct Controls{
    double exposure=0,brightness=0,contrast=0,highlights=0,shadows=0,warmth=0,tint=0,saturation=0;
    RGB gain()const{
        RGB a={std::exp2(warmth/100),std::exp2(-tint/100),std::exp2(-warmth/100)};
        double k=std::exp2(exposure)/luma(a);
        for(auto& x:a)x*=k;
        return a;
    }
    RGB apply(RGB c,const RGB& g)const{
        for(int i=0;i<3;i++)c[i]*=g[i];
        double y=luma(c);
        if(y>1e-8&&(brightness||contrast||highlights||shadows)){
            double x=std::log2(y/.18);
            double a=contrast*.05*std::tanh(x/5);x+=a;
            double b=brightness/50/(1+x*x/9);x+=b;
            double k=std::exp2(a+b+(highlights*smooth(x)+shadows*smooth(-x))/50);
            for(auto& v:c)v*=k;
        }
        if(saturation){
            y=luma(c);
            double room=std::clamp(std::min({c[0],c[1],c[2]})/std::max(1e-8,y),0.,1.);
            for(auto& v:c)v+=(v-y)*saturation*.01*(saturation>0?room:1);
        }
        return c;
    }
    void process(std::vector<float>& pixels)const{
        if(!(exposure||brightness||contrast||highlights||shadows||warmth||tint||saturation))return;
        const auto g=gain();
        for(size_t i=0;i+2<pixels.size();i+=3)pro(apply(p3(&pixels[i]),g),&pixels[i]);
    }
};
inline bool estimate(const RGB& c,bool automatic,double& t,double& g){
    auto [r,m,b]=c;
    double lo=std::min({r,m,b}),hi=std::max({r,m,b});
    if(!(lo>(automatic?.008:.001)&&hi<(automatic?.94:.999))||(automatic&&lo<=.52*hi))return false;
    t=50*std::log2(b/r);g=100*std::log2(m/std::sqrt(r*b));
    return std::abs(t)<=100&&std::abs(g)<=100;
}
}
