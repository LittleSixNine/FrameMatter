// Included by the single render worker. Keys describe the frame actually
// opened, never the newer file that might now occupy the same pathname.
namespace cache {
using Bytes=std::vector<uint8_t>;
struct Entry{fs::path path;uint64_t bytes;fs::file_time_type time;};
uint64_t cap=0,reserve=512ULL<<20,limit=0;
bool exceed=false;
uint64_t decodeHits=0,printHits=0,misses=0,writes=0,corrupt=0,skipped=0;
double lastRender=0,lastDecode=0;
std::string key(const std::string& text){return winlab::hash(text.data(),text.size());}
std::string identity(const fs::path& file){
    std::error_code ec;
    auto size=fs::file_size(file,ec);
    if(ec)return {};
    auto stamp=fs::last_write_time(file,ec);
    if(ec)return {};
    return path_utf8(fs::absolute(file))+"|"+std::to_string(size)+"|"+std::to_string(stamp.time_since_epoch().count());
}
std::string source(const fs::path& path,const DecodeOptions& opt){
    std::ostringstream id;
    id.precision(17);
    id<<"windows-0.2/decode/5:"<<identity(g.resources/"spektrafilm_constants.bin")<<':'<<identity(path)<<':'<<opt.lens_correction<<":"<<opt.raw_mode<<':'<<opt.temperature_k.value_or(-1)<<':'
      <<opt.tint.value_or(-999)<<':'<<opt.vertical<<':'<<opt.horizontal<<':'<<opt.composition;
    if(!opt.composition.empty()){
        const auto c=parse_json(opt.composition.c_str());
        for(auto* h:{&c.at("pair").at("left"),&c.at("pair").at("right"),&c.at("overlay")}){
            if(!h->is_object())continue;
            auto stamp=identity(utf8_path(h->at("path").as_string()));
            if(stamp.empty())return {};
            id<<'|'<<stamp;
        }
    }
    return key(id.str());
}
uint64_t prune(uint64_t budget){
    const auto root=winlab::cacheRoot();
    if(root.empty())return 0;
    std::error_code ec;
    std::vector<Entry> entries;
    uint64_t total=0;
    for(fs::directory_iterator it(root,ec),end;!ec&&it!=end;it.increment(ec)){
        const auto path=it->path();
        auto name=path_utf8(path.stem());
        if(path.extension()!=".fmc"||name.size()!=64||name.find_first_not_of("0123456789abcdef")!=std::string::npos)continue;
        if(!it->is_regular_file(ec)||it->is_symlink(ec))continue;
        auto n=it->file_size(ec);if(ec)continue;
        entries.push_back({path,n,it->last_write_time(ec)});total+=n;
    }
    std::sort(entries.begin(),entries.end(),[](const Entry&a,const Entry&b){return a.time<b.time;});
    for(const auto& item:entries){
        if(total<=budget)break;
        if(fs::remove(item.path,ec))total-=item.bytes;
    }
    return total;
}
bool fits(uint64_t bytes){
    auto m=winlab::usage();
    return (exceed||m.available>reserve+bytes)&&(!limit||m.resident+bytes<limit);
}
// SHA-256 covers both the header and payload. Never trust a length or
// dimension from an incomplete entry. Cache problems fall through to render.
bool load(const std::string& id,Json& header,Bytes& result){
    if(!cap||id.size()!=64)return false;
    try{
        const auto root=winlab::cacheRoot();
        if(root.empty())return false;
        auto file=root/(id+".fmc");
        std::error_code ec;
        auto length=fs::file_size(file,ec);
        if(ec){++misses;return false;}
        if(length>cap||length>0x7fffffff||!fits(2*length)){++skipped;return false;}
        Bytes raw;std::string why;
        if(!read_file(file,raw,why))return false;
        if(raw.size()>68&&winlab::hash(raw.data()+64,raw.size()-64)==std::string(raw.begin(),raw.begin()+64)){
            uint32_t n=0;std::memcpy(&n,raw.data()+64,4);
            if(n<65536&&68+n<raw.size()&&Json::parse(std::string(raw.begin()+68,raw.begin()+68+n),header,why)&&header.at("key").as_string()==id){
                result.assign(raw.begin()+68+n,raw.end());
                fs::last_write_time(file,fs::file_time_type::clock::now(),ec);
                return true;
            }
        }
        ++corrupt;fs::remove(file,ec);
    }catch(...){}
    return false;
}
void save(const std::string& id,Json header,const void* data,size_t size){
    if(!cap||id.size()!=64||!size||size+65536>cap||size>0x7ffe0000||!fits(size)){++skipped;return;}
    try{
        const auto root=winlab::cacheRoot();
        if(root.empty())return;
        fs::create_directories(root);
        header.set("key",str(id));
        auto text=header.dump();
        if(text.size()>=65536)return;
        uint32_t n=uint32_t(text.size());
        Bytes raw(size+68+n);
        std::memcpy(raw.data()+64,&n,4);
        std::memcpy(raw.data()+68,text.data(),n);
        std::memcpy(raw.data()+68+n,data,size);
        auto checksum=winlab::hash(raw.data()+64,raw.size()-64);
        if(checksum.size()!=64)return;
        std::memcpy(raw.data(),checksum.data(),64);
        if(fs::space(root).available<raw.size()+536870912ULL)return;
        prune(cap-raw.size());
        std::string error;
        if(write_file_atomic(root/(id+".fmc"),raw,true,error))++writes;
    }catch(...){}
}
Json report(const Json& p){
    if(p.at("gb").is_number())cap=uint64_t(std::clamp(p.at("gb").as_int(),0,500))*1000000000ULL;
    if(p.at("reserve").is_number())reserve=uint64_t(std::clamp(p.at("reserve").as_int(),0,32768))<<20;
    if(p.at("limit").is_number())limit=uint64_t(std::clamp(p.at("limit").as_int(),0,262144))<<20;
    if(p.at("exceed").is_bool())exceed=p.at("exceed").as_bool();
    Json r=Json::object();
    auto m=winlab::usage();
    r.set("path",str(path_utf8(winlab::cacheRoot())));
    r.set("bytes",number(prune(p.at("clear").as_bool()?0:cap)));
    r.set("decodeHits",number(decodeHits));r.set("printHits",number(printHits));
    r.set("misses",number(misses));r.set("writes",number(writes));r.set("corrupt",number(corrupt));r.set("skipped",number(skipped));
    r.set("resident",number(m.resident));r.set("peak",number(m.peak));r.set("available",number(m.available));
    r.set("decodeMs",number(lastDecode));r.set("renderMs",number(lastRender));
    return r;
}
}
