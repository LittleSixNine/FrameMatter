#include "../host/linear_input.hpp"
#include <cassert>
using namespace linear_input;
int main(){
    Controls c;
    std::vector<float> v{.18f,.18f,.18f};auto copy=v;
    c.process(v);assert(v==copy);
    c.exposure=1;c.process(v);
    for(float ch:v)assert(std::abs(ch-.36)<1e-6);
    std::vector<float> bright{1.25f,1.25f,1.25f};
    c.process(bright);
    for(float ch:bright)assert(std::abs(ch-2.5)<1e-5);
    c.exposure=0;c.contrast=50;c.process(copy);assert(std::abs(copy[0]-.18)<1e-6);
    c.contrast=0;c.brightness=50;c.process(copy);assert(std::abs(copy[0]-.36)<1e-6);
    double t,g;assert(estimate({.1,.2,.4},false,t,g)&&t==100&&g==0);
    assert(!estimate({0,0,0},true,t,g)&&!estimate({1,1,1},true,t,g));
    double t2,g2;
    assert(estimate({.1,.2,.4},false,t2,g2)&&t2==t&&g2==g);
    assert(!estimate({0,.22,.25},true,t,g));
    assert(!estimate({.4,.8,.9},true,t,g));
    c={};c.warmth=100;auto a=c.apply({.1,.2,.4},c.gain());
    assert(std::abs(a[0]-a[1])<1e-6&&std::abs(a[1]-a[2])<1e-6);
}
