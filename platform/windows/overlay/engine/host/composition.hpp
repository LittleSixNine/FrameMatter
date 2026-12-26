// Included by the Windows host next to engine_open. Composition owns scene-linear
// radiance only. Development, grain, sprockets and date processing happen later.
double limited(const Json& v,double fallback,double lo,double hi){
    double n=v.as_double(fallback);
    return std::isfinite(n)?std::clamp(n,lo,hi):fallback;
}
struct Placement {
    int turns;
    bool flip;
    double scale,x,y;
    Placement(const Json& p,bool overlay):turns(int(limited(p.at("turns"),0,0,3))),
        flip(p.at("flipped").as_bool()),scale(limited(p.at("scale"),1,1,4)),
        x(limited(p.at("x"),0,-1,1)),y(limited(p.at("y"),0,-1,1)*(overlay?-1:1)){}
    void paint(const FloatImage& src,FloatImage& dst,unsigned ox,unsigned oy,unsigned w,unsigned h,
               double gain,double keep) const {
        double sw=turns%2?src.height:src.width,sh=turns%2?src.width:src.height;
        double step=1/(scale*std::max(w/sw,h/sh));
        double sx=(sw-w*step)*(.5+.5*x),sy=(sh-h*step)*(.5+.5*y);
        for(unsigned j=0;j<h;j++)for(unsigned i=0;i<w;i++){
            double u=sx+(i+.5)*step,v=sy+(j+.5)*step;
            if(flip)u=sw-u;
            double a=u,b=v;
            if(turns==1){a=v;b=sw-u;}
            if(turns==2){a=sw-u;b=sh-v;}
            if(turns==3){a=sh-v;b=u;}
            a=std::clamp(a-.5,0.,double(src.width-1));
            b=std::clamp(b-.5,0.,double(src.height-1));
            unsigned x0=unsigned(a),y0=unsigned(b),x1=std::min(x0+1,src.width-1),y1=std::min(y0+1,src.height-1);
            for(unsigned k=0;k<3;k++){
                auto line=[&](unsigned r){auto p=src.rgb.data()+size_t(r)*src.width*3+k;
                    return p[x0*3]*(1-(a-x0))+p[x1*3]*(a-x0);};
                auto& out=dst.rgb[3*(size_t(j+oy)*dst.width+i+ox)+k];
                out=float(keep*out+gain*(line(y0)*(1-(b-y0))+line(y1)*(b-y0)));
            }
        }
    }
};
// Inverse map of the original photograph's crop before the half-frame fit.
void frameHole(FloatImage& src,const Json& g,double gate=0,int orientation=0){
    if(!g.is_object())return;
    const auto& crop=g.at("crop");
    const double x=limited(crop.at("x"),0,0,1),y=limited(crop.at("y"),0,0,1);
    const double w=limited(crop.at("width"),1,0,1),h=limited(crop.at("height"),1,0,1);
    const double angle=limited(g.at("angle"),0,-45,45)*3.141592653589793/180;
    const auto turns=int(limited(g.at("quarterTurns"),0,0,3));
    const bool flipH=g.at("flipH").as_bool(),flipV=g.at("flipV").as_bool();
    if(!gate&&!turns&&!flipH&&!flipV&&w==1&&h==1&&x==0&&y==0&&angle==0)return;
    if(!w||!h||w+x>1.0001||h+y>1.0001)throw HostError{"bad_request","Invalid half-frame crop"};
    FloatImage out;
    out.width=std::max(1u,unsigned(src.width*w+.5));out.height=std::max(1u,unsigned(src.height*h+.5));
    // Fit inside the user's source crop before projecting onto film.
    if(gate>0){
        const bool across=orientation?orientation>0:out.width>=out.height;
        const double ratio=across?gate:1/gate;
        out.width=std::min(out.width,unsigned(std::round(out.height*ratio)));
        out.height=std::min(out.height,unsigned(std::round(out.width/ratio)));
        if(!out.width||!out.height)throw HostError{"bad_request","Crop too small for film gate"};
    }
    const double spanX=gate?out.width:w*src.width,spanY=gate?out.height:h*src.height;
    if(turns%2)std::swap(out.width,out.height);
    out.rgb.resize(size_t(out.width)*out.height*3);
    const double cs=std::cos(angle),sn=std::sin(angle);
    for(unsigned j=0;j<out.height;++j)for(unsigned i=0;i<out.width;++i){
        double u=(i+.5)/out.width-.5,v=(j+.5)/out.height-.5;
        if(flipH)u=-u;
        if(flipV)v=-v;
        for(int n=0;n<turns;n++){std::swap(u,v);v=-v;}
        const double a=u*spanX,b=v*spanY;
        const double sx=std::clamp((x+w*.5)*src.width+a*cs-b*sn-.5,0.,double(src.width-1));
        const double sy=std::clamp((y+h*.5)*src.height+a*sn+b*cs-.5,0.,double(src.height-1));
        const unsigned l=unsigned(sx),t=unsigned(sy);
        for(int c=0;c<3;c++){
            auto row=[&](unsigned r){auto p=src.rgb.data()+size_t(r)*src.width*3+c;
              return (1-(sx-l))*p[l*3]+(sx-l)*p[std::min(l+1,src.width-1)*3];};
            out.rgb[(size_t(j)*out.width+i)*3+c]=float((1-(sy-t))*row(t)+(sy-t)*row(std::min(t+1,src.height-1)));
        }
    }
    src=std::move(out);
}
double holeExposure(const FloatImage& frame,const Json& hole,const std::string& key){
    const double ev=limited(hole.at("ev"),0,-5,5);
    if(!hole.at("auto").as_bool())return ev;
    Json params=Json::object(),opened;
    params.set("auto_exposure",Json(true));
    params.set("auto_exposure_method",hole.at("meter"));
    double ms=0;
    auto* meter=engine_open(frame,key,false,params.dump(),opened,ms);
    char* reply=nullptr;
    auto status=spk_solve(meter,"exposure",&reply);
    spk_session_release(meter);
    if(status!=SPK_OK){if(reply)spk_string_free(reply);engine_fail(status,"half frame metering");}
    return ev+take_json(reply).at("solved_params").at("exposure_compensation_ev").as_double();
}
void compose(Decoded& d,const std::string& text){
    Json recipe;
    std::string err;
    if(!Json::parse(text,recipe,err))throw HostError{"bad_request",err};
    const auto& pair=recipe.at("pair");
    if(pair.is_object()){
        bool vertical=pair.at("turned").as_bool();
        double gap=pair.at("strip").as_bool()?1:limited(pair.at("spacing"),1,.5,2);
        double across=1e10,longest=0;
        FloatImage sources[2];
        double gains[2]={};
        const Json* holes[]={&pair.at("left"),&pair.at("right")};
        for(int i=0;i<2;i++){
            const Json& hole=*holes[i];
            if(!hole.is_object())continue;
            auto opt=decode_options(hole.at("decode"));
            opt.composition.clear();
            opt.horizontal=opt.vertical=0;
            auto& frame=sources[i];
            auto decoded=decode_frame(utf8_path(require_string(hole,"path")),opt);
            frame=std::move(decoded.frame);
            frameHole(frame,hole.at("geometry"));
            const Placement p(hole,false);
            double w=p.turns%2?frame.height:frame.width,h=p.turns%2?frame.width:frame.height;
            across=std::min(across,vertical?std::min(w,h*4/3):std::min(h,w*4/3));
            longest=std::max({longest,w,h});
            gains[i]=std::exp2(holeExposure(frame,hole,decoded.source_key.empty()?"":cache::key(decoded.source_key+hole.at("geometry").dump())));
        }
        if(!longest)throw HostError{"bad_request","Half-frame pair needs a photo"};
        unsigned a=std::max(8u,unsigned(std::min(across,longest*24/37)));
        unsigned along=unsigned(std::round(a*.75)),advance=unsigned(std::round(along*(18+gap)/18));
        unsigned w=vertical?a:along,h=vertical?along:a;
        auto& f=d.frame;
        f.width=w+(vertical?0:advance);f.height=h+(vertical?advance:0);
        f.rgb.assign(size_t(f.width)*f.height*3,0.f);
        for(int i=0;i<2;i++)if(holes[i]->is_object())
            Placement(*holes[i],false).paint(sources[i],f,vertical?0:i*advance,vertical?i*advance:0,w,h,gains[i],0);
    }
    const auto& gate=recipe.at("gate");
    if(!pair.is_object()&&gate.is_object())
        frameHole(d.frame,gate.at("geometry"),limited(gate.at("ratio"),0,0,3),int(limited(gate.at("orientation"),0,-1,1)));
    const auto& layer=recipe.at("overlay");
    if(layer.is_object()){
        auto top=decode_frame(utf8_path(require_string(layer,"path")),DecodeOptions{}).frame;
        double balance=limited(layer.at("balance"),.5,.1,.9);
        Placement(layer,true).paint(top,d.frame,0,0,d.frame.width,d.frame.height,balance,1-balance);
    }
}
