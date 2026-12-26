// FrameMatter Windows, 2026-12-26. Scheduling for LibRaw 0.22.2 only.
// Compiled into the derived LGPL-2.1 AHD translation unit. No raw arithmetic.
#pragma once
#include <algorithm>
#include <thread>
#include <system_error>
#include <array>
#include <memory>
#include <new>

// Each scratch block has the same zero initialization as LibRaw's calloc.
// In low memory keep the lanes already allocated, or fail the decode cleanly.
struct FmAhdScratch {
    std::array<std::unique_ptr<char[]>,6> lanes;
    FmAhdScratch(int& count, size_t bytes) {
        for (int i=0;i<count;++i) {
            lanes[i].reset(new(std::nothrow) char[bytes]());
            if (!lanes[i]) { count=i; break; }
        }
    }
    char* operator[](int lane) const {return lanes[lane].get();}
};

static int fm_ahd_workers(int rows, bool progress) {
    if (progress || rows < 1536) return 1;
    const auto cpus = std::thread::hardware_concurrency();
    return std::max(1,std::min({6, int(cpus/2), (rows+1004)/1012}));
}

template<class F>
static void fm_ahd_rows(int count, int rows, int step, const F& tile) {
    if(count==1) {
        for(int top=2;top<rows-5;top+=step) tile(0,top);
        return;
    }
    // Neighbours overlap at their read borders. Complete even rows before
    // odd rows, so no worker writes another active row's input. AHD preserves
    // the sampled sensor component. The colour tables are initialized once
    // by LibRaw before this loop and are read-only until both joins.
    for(int parity=0;parity<2;++parity) {
        auto run=[&](int lane){
            for(int top=2+(2*lane+parity)*step;top<rows-5;top+=2*count*step)
                tile(lane,top);
        };
        std::array<std::thread,5> workers;
        int lane=1;
        try {
            for(;lane<count;++lane)workers[lane-1]=std::thread(run,lane);
        } catch(const std::system_error&) {
            for(;lane<count;++lane)run(lane);
        }
        run(0);
        for(auto& worker:workers)if(worker.joinable())worker.join();
    }
}
