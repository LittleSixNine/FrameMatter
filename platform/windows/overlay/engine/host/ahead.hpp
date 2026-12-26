// Included by the host's single command worker. One read-only decode at most.
// This is the *same* as-shot float input as a foreground open. No meter,
// geometry, film, colour adjustment, project file or cache write runs here.
namespace ahead {
struct Source {
    FloatImage frame;
    Probe probe;
};
struct Slot {
    fs::path path;
    std::string identity;
    std::shared_ptr<std::atomic<bool>> cancelled;
    std::future<Source> work;
    std::shared_ptr<Decoded> prepared;
};
Slot slot;
uint64_t started=0,hits=0;
bool ready(){
    return slot.prepared || (slot.work.valid() &&
        slot.work.wait_for(std::chrono::seconds(0))==std::future_status::ready);
}
void discard(bool drain=false){
    if(!slot.work.valid()&&!slot.prepared)return;
    slot.cancelled->store(true);
    if(drain||ready())slot=Slot{};
}
bool prepare(const fs::path& path,const DecodeOptions& options,bool cards=false) noexcept {
    try {
        if(!cache::cap||!options.composition.empty()||options.raw_mode!="compatible16"||
           options.temperature_k||!winlab::localPhoto(path)||(!cards&&sniff_kind(path)!=FileKind::Raw))
            return false;
        if(slot.work.valid()||slot.prepared){
            if(slot.path==path&&!slot.cancelled->load())return true;
            discard();
            if(slot.work.valid())return false;
        }
        const auto key=cache::source(path,options);
        const auto root=cache::currentRoot();
        std::error_code ec;
        if(key.empty()||root.empty()||fs::exists(root/(key+".fmc"),ec)||ec)return false;
        const auto identity=cache::identity(path);
        // Only idle hints get a per-photo estimate; leave the concurrent
        // RAW + foreground print guard unchanged. Probe off the command thread.
        const uint64_t floor=cards?(1536ULL<<20):(3584ULL<<20);
        if(identity.empty()||winlab::usage().available<cache::reserve+floor||
           !cache::fits(cards?floor:(2304ULL<<20)))return false;
        Slot next;
        next.path=path;
        next.identity=identity;
        next.cancelled=std::make_shared<std::atomic<bool>>(false);
        next.work=std::async(std::launch::async,[path,identity,cards,reserve=cache::reserve,limit=cache::limit,stop=next.cancelled]{
            Source out;
            std::string error;
            try {
                Probe p;
                if(stop->load() || !probe_file(path,p,error) || p.kind==FileKind::Unknown || (!cards&&p.kind!=FileKind::Raw) ||
                   !p.width || !p.height || uint64_t(p.width)*p.height>50000000 ||
                   stop->load() || cache::identity(path)!=identity) return Source{};
                if(cards){
                    const auto m=winlab::usage();
                    // Keep room for staging, the float image and an interactive
                    // turn. Neither the user reserve nor work-set cap is waived.
                    const uint64_t estimate=std::max<uint64_t>(1536ULL<<20,
                        (768ULL<<20)+uint64_t(p.width)*p.height*52);
                    if(m.available<=reserve+estimate||(limit&&m.resident+estimate>=limit))
                        return Source{};
                }
                if(!decode_linear_prophoto(path,DecodeOptions{},out.frame,out.probe,error) ||
                   stop->load() || out.frame.rgb.size()>150000000 ||
                   cache::identity(path)!=identity) return Source{};
            } catch(...) {return Source{};}
            return out;
        });
        slot=std::move(next);
        ++started;
        return true;
    } catch(...) {return false;}
}
// An idle preview may borrow the finished buffer without consuming it or
// writing a speculative decode to disk. Only the command worker touches it.
std::shared_ptr<Decoded> materialize(const fs::path& path){
    if(!cache::cap||path!=slot.path||!slot.cancelled||slot.cancelled->load())return {};
    if(!slot.prepared && slot.work.valid()){
        auto data=slot.work.get();
        if(data.frame.rgb.empty())return {};
        auto item=std::make_shared<Decoded>();
        item->frame=std::move(data.frame);
        item->probe=std::move(data.probe);
        slot.prepared=std::move(item);
    }
    if(slot.prepared&&cache::identity(path)!=slot.identity){discard();return {};}
    return slot.prepared;
}
bool neutral(const DecodeOptions& opts){
    return opts.composition.empty()&&opts.input.empty()&&!opts.temperature_k&&!opts.tint&&
        opts.raw_mode=="compatible16"&&!opts.vertical&&!opts.horizontal&&!opts.lens_correction;
}
std::shared_ptr<const Decoded> borrow(const fs::path& path,const DecodeOptions& opts){
    if(!neutral(opts)||!ready()||!winlab::localPhoto(path)||
       winlab::usage().available<=cache::reserve+(768ULL<<20)||!cache::fits(768ULL<<20))return {};
    auto d=materialize(path);
    if(!d)return {};
    auto key=cache::source(path,opts);
    if(key.empty()||(!d->source_key.empty()&&d->source_key!=key))return {};
    d->source_key=key;
    return d;
}
bool take(const fs::path& path,const DecodeOptions& options, FloatImage& frame,Probe& meta){
    if(!slot.work.valid()&&!slot.prepared)return false;
    if(slot.cancelled->load()||!cache::cap||path!=slot.path||options.temperature_k||
       options.raw_mode!="compatible16"||!options.composition.empty()){
        discard();
        return false;
    }
    try {
        auto data=materialize(path);
        if(!data)return false;
        frame=std::move(data->frame);
        meta=std::move(data->probe);
        slot=Slot{};
        ++hits;
        return true;
    } catch(...) {return false;}
}
}
