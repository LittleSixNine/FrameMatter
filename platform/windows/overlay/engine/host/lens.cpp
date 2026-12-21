#include "lens.hpp"
#include "platform.hpp"
#include <lensfun/lensfun.h>
#include <algorithm>
#include <cmath>
#include <memory>
#include <cstring>

namespace spkhost {
namespace {
std::unique_ptr<lfDatabase, decltype(&lf_db_destroy)> database(nullptr, lf_db_destroy);
struct Match { const lfLens* lens=nullptr; float crop=0; };
Match match(const Metadata& m) {
    if (!database || m.lens.empty() || !m.focal_mm || !(*m.focal_mm>0)) return {};
    const lfCamera* camera=nullptr;
    if (!m.model.empty()) {
        auto list=lf_db_find_cameras(database.get(),m.make.c_str(),m.model.c_str());
        if (list) { if(list[0] && !list[1])camera=list[0]; lf_free(list); }
    }
    // Require an unambiguous exact model, never the nearest fuzzy hit.
    auto choices=lf_db_get_lenses(database.get());
    const lfLens* lens=nullptr;
    for(auto it=choices;it && *it;++it){
        if(!(*it)->Model || std::strcmp((*it)->Model,m.lens.c_str()))continue;
        if(lens)return {};
        lens=*it;
    }
    if(!lens || lens->Type!=LF_RECTILINEAR)return {};
    float crop=camera?camera->CropFactor:m.equivalent_mm / *m.focal_mm;
    if(!std::isfinite(crop)||crop<0.5f||crop>15||crop<lens->CropFactor*0.95f)return {};
    lfLensCalibDistortion calibration{};
    if(!lf_lens_interpolate_distortion(lens,*m.focal_mm,&calibration))return {};
    return {lens,crop};
}
}
void load_lens_profiles(const std::filesystem::path& root) {
    database.reset(lf_db_new());
    std::error_code ec;
    for(std::filesystem::directory_iterator it(root,ec),end;it!=end&&!ec;it.increment(ec)){
        const auto& p=it->path();
        if(p.extension()!=".xml")continue;
        std::vector<uint8_t> bytes;
        std::string why;
        if(read_file(p,bytes,why))
            lf_db_load_data(database.get(),path_utf8(p).c_str(),reinterpret_cast<const char*>(bytes.data()),bytes.size());
    }
}
bool lens_available(const Metadata& m){return match(m).lens!=nullptr;}
bool correct_lens(const Metadata& m,FloatImage& image){
    const auto profile=match(m);
    if(!profile.lens)return true; // a portable edit may be opened without its calibration
    const int w=image.width,h=image.height;
    std::unique_ptr<lfModifier,decltype(&lf_modifier_destroy)> mod(
        lf_modifier_new(profile.lens,profile.crop,w,h),lf_modifier_destroy);
    if(!mod)return false;
    const int flags=lf_modifier_initialize(mod.get(),profile.lens,LF_PF_F32,*m.focal_mm,
        m.aperture.value_or(0),1000,0,LF_RECTILINEAR,LF_MODIFY_DISTORTION|LF_MODIFY_SCALE|LF_MODIFY_TCA,false);
    if(!(flags&LF_MODIFY_DISTORTION))return false;
    std::vector<float> row(size_t(w)*6),out(image.rgb.size());
    for(int y=0;y<h;++y){
        if(!lf_modifier_apply_subpixel_geometry_distortion(mod.get(),0,y,w,1,row.data()))return false;
        for(int i=0;i<w*3;++i){
            const float x=std::clamp(row[i*2],0.f,float(w-1)),v=std::clamp(row[i*2+1],0.f,float(h-1));
            if(!std::isfinite(x)||!std::isfinite(v))return false;
            const int x0=int(x),v0=int(v),x1=std::min(w-1,x0+1),v1=std::min(h-1,v0+1);
            auto line=[&](int j){
                auto a=image.rgb.data()+size_t(j)*w*3+i%3;
                return a[3*x0]+(a[3*x1]-a[3*x0])*(x-x0);
            };
            const float a=line(v0);
            out[size_t(y)*w*3+i]=a+(line(v1)-a)*(v-v0);
        }
    }
    image.rgb.swap(out);
    return true;
}
}
