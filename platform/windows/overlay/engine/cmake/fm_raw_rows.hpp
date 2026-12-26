// Disjoint ranges only. No concurrent LibRaw objects or shared reductions.
// Include before LibRaw's internal macros. A failed thread start runs its
// remaining lanes inline using the same ranges, without a second pass.
#pragma once
#include <algorithm>
#include <array>
#include <memory>
#include <new>
#include <thread>
#include <system_error>
namespace fmraw {
inline unsigned lanes(size_t pixels) {
    if (pixels < 4u*1024*1024) return 1;
    return std::max(1u, std::min(6u, std::thread::hardware_concurrency()/2));
}
template<class Work>
void ranges(unsigned count, size_t n, const Work& work) {
    const auto run=[&](unsigned i){ work(i,n*i/count,n*(i+1)/count); };
    if (count==1) { run(0); return; }
    std::array<std::thread,5> threads;
    unsigned i=1;
    try {
        for(;i<count;++i)threads[i-1]=std::thread(run,i);
    } catch(const std::system_error&) {
        for(;i<count;++i)run(i);
    }
    run(0);
    for(auto& t:threads)if(t.joinable())t.join();
}
}
