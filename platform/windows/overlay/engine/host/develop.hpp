#pragma once
#include <algorithm>
#include <array>
#include <cmath>
#include "image_io.hpp"
#include "json.hpp"

namespace spkhost {
// Inverse of the recentered K Rx Ry K^-1 used by RawPerspective.swift.
// Shrink the output sampling rectangle until all four corners fit.
inline void perspective(FloatImage& frame, double vertical, double horizontal) {
    if (vertical==0 && horizontal==0) return;
    const double w=frame.width,h=frame.height,f=std::max(w,h),cx=w/2,cy=h/2;
    const double a=vertical*std::acos(-1.)/180,b=horizontal*std::acos(-1.)/180;
    const double ca=std::cos(a),sa=std::sin(a),cb=std::cos(b),sb=std::sin(b);
    auto source=[&](double x,double y,double scale) {
        const double u=(x-cx)*scale/f+sb/(ca*cb), v=(y-cy)*scale/f-sa/ca;
        const double z=ca-sa*v, den=sb*u+cb*z;
        return std::array<double,3>{cx+f*(cb*u-sb*z)/den,cy+f*(ca*v+sa)/den,den};
    };
    auto fits=[&](double scale) {
        for(double x:{0.,w})for(double y:{0.,h}){
            auto p=source(x,y,scale);
            if(p[2]<=1e-9||p[0]<-1e-6||p[0]>w+1e-6||p[1]<-1e-6||p[1]>h+1e-6)return false;
        }
        return true;
    };
    double scale=1;
    if(!fits(scale)){
        double lo=0,hi=1;
        for(int i=0;i<48;i++){double mid=(lo+hi)/2;if(fits(mid))lo=mid;else hi=mid;}
        scale=std::max(lo,1e-3);
    }
    std::vector<float> result(frame.rgb.size());
    for(unsigned y=0;y<frame.height;y++)for(unsigned x=0;x<frame.width;x++){
        auto p=source(x+.5,y+.5,scale);
        double u=std::clamp(p[0]-.5,0.,w-1), v=std::clamp(p[1]-.5,0.,h-1);
        unsigned x0=unsigned(u), y0=unsigned(v);
        unsigned x1=std::min(x0+1,frame.width-1), y1=std::min(y0+1,frame.height-1);
        float dx=float(u-x0),dy=float(v-y0);
        for(int k=0;k<3;k++){
            auto row=[&](unsigned j){auto base=&frame.rgb[size_t(j)*frame.width*3+k];return base[3*x0]*(1-dx)+base[3*x1]*dx;};
            result[3*(size_t(y)*frame.width+x)+k]=row(y0)*(1-dy)+row(y1)*dy;
        }
    }
    frame.rgb.swap(result);
}
#ifdef _WIN32
extern "C" int fm_faces(const uint8_t*,int,int,uint32_t*,int);
inline std::string faceEvidence(const FloatImage& frame) {
    using spk::Json;
    const double scale=std::min(1.,1280./std::max(frame.width,frame.height));
    const unsigned w=std::max(1u,unsigned(frame.width*scale)), h=std::max(1u,unsigned(frame.height*scale));
    std::vector<uint8_t> gray(w*h);
    for(unsigned y=0;y<h;y++)for(unsigned x=0;x<w;x++){
        const auto px=&frame.rgb[3*((size_t(y)*frame.height/h)*frame.width+size_t(x)*frame.width/w)];
        const float l=std::clamp(.28804f*px[0]+.71187f*px[1]+.00009f*px[2],0.f,1.f);
        gray[y*w+x]=uint8_t(255*std::sqrt(l)+.5f);
    }
    uint32_t boxes[4096];
    int n=fm_faces(gray.data(),w,h,boxes,1024);
    if(n<0){std::fprintf(stderr,"FaceDetector unavailable: %d\n",n);return {};}
    Json info=Json::object(), faces=Json::array();
    info.set("version",Json(1.)); info.set("width",Json(double(frame.width)));info.set("height",Json(double(frame.height)));
    info.set("detector",Json(std::string("winrt-gray8-v1")));
    for(int i=0;i<n;i++){
        auto box=boxes+4*i;
        Json r=Json::object();
        r.set("x",Json(double(box[0])/w)); r.set("y",Json(1.-double(box[1]+box[3])/h));
        r.set("width",Json(double(box[2])/w));r.set("height",Json(double(box[3])/h));
        // WinRT returns accepted rectangles only, with no continuous score.
        r.set("confidence",Json(1.)); faces.push(std::move(r));
    }
    info.set("faces",std::move(faces));return info.dump();
}
#endif
}
