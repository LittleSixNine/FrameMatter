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
    auto token=winlab::fileStamp(file);
    if(token.empty())return {};
    return token+"|"+path_utf8(fs::absolute(file))+"|"+std::to_string(size)+"|"+std::to_string(stamp.time_since_epoch().count());
}
std::string source(const fs::path& path,const DecodeOptions& opt){
    std::ostringstream id;
    id.precision(17);
    auto stamp=identity(path);
    if(stamp.empty())return {};
    static const auto constants=identity(g.resources/"spektrafilm_constants.bin");
    if(constants.empty())return {};
    id<<"win-b6/decode/8:"<<host_build_info()<<':'<<constants<<':'<<stamp<<':'<<opt.lens_correction<<":"<<opt.raw_mode<<':'<<opt.temperature_k.value_or(-1)<<':'
      <<opt.tint.value_or(-999)<<':'<<opt.vertical<<':'<<opt.horizontal<<':'<<opt.composition<<':'<<opt.direct<<':'<<opt.input;
    if(!opt.composition.empty()){
        const auto c=parse_json(opt.composition.c_str());
        // A metered pair already contains both exposure decisions. Reloading
        // that composite from disk would bypass per-hole metering after a
        // project change. Keep the two source decodes cacheable independently.
        const auto& pair=c.at("pair");
        if(pair.at("left").at("auto").as_bool()||pair.at("right").at("auto").as_bool())return {};
        for(auto* h:{&c.at("pair").at("left"),&c.at("pair").at("right"),&c.at("overlay")}){
            if(!h->is_object())continue;
            auto stamp=identity(utf8_path(h->at("path").as_string()));
            if(stamp.empty())return {};
            id<<'|'<<stamp;
        }
    }
    return key(id.str());
}
// A chosen location is created once, by explicit request. Never recreate a
// missing mount or adopt an existing folder. Fallback stays fixed until restart.
fs::path mounted;
std::string stamp;
bool configured=false,unavailable=false;
bool cacheName(const std::string& name){
    constexpr char prefix[]="FrameMatterCache-";
    return name.size()==sizeof(prefix)-1+32&&name.compare(0,sizeof(prefix)-1,prefix)==0&&
        name.find_first_not_of("0123456789abcdef",sizeof(prefix)-1)==std::string::npos;
}
fs::path currentRoot(){
    if(!mounted.empty()&&!unavailable){
        if(winlab::directoryStamp(mounted)==stamp)return mounted;
        unavailable=true;
    }
    return winlab::cacheRoot();
}
Json prepareLocation(const Json& p){
    auto parent=utf8_path(require_string(p,"parent"));
    auto name=require_string(p,"name");
    if(!cacheName(name)||winlab::directoryStamp(parent).empty())
        throw HostError{"bad_request","Select a local folder on an available drive"};
    auto dir=parent/utf8_path(name);
    std::error_code ec;
    if(!fs::create_directory(dir,ec))throw HostError{"io_error","Cannot create a new cache folder"};
    auto token=winlab::directoryStamp(dir);
    if(token.size()!=64)throw HostError{"io_error","Cannot verify cache folder"};
    Json value=Json::object();
    value.set("path",str(path_utf8(dir)));
    value.set("identity",str(token));
    return value;
}
void configureLocation(const Json& loc){
    if(configured||!loc.is_object())return;
    configured=true;
    const auto path=optional_string(loc,"path");
    if(path.empty())return;
    unavailable=true;
    try{
        auto dir=utf8_path(path);
        auto id=optional_string(loc,"identity");
        if(id.size()!=64||!cacheName(path_utf8(dir.filename()))||winlab::directoryStamp(dir)!=id)return;
        stamp=id;
        mounted=dir;
        unavailable=false;
    }catch(...){/* An unreadable location never prevents opening the editor. */}
}
uint64_t prune(uint64_t budget){
    const auto root=currentRoot();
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
    if(total<=budget)return total;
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
// Only the file bytes run off the render worker. The path, space check,
// pruning, accounting and lifetime of the source remain serialized.
std::future<bool> writer;
std::string writing;
void finishWrite(){
    if(!writer.valid())return;
    try{if(writer.get())++writes;}catch(...){++skipped;}
    writing.clear();
}
// SHA-256 covers both the header and payload. Never trust a length or
// dimension from an incomplete entry. Cache problems fall through to render.
template<class T>
bool load(const std::string& id,Json& header,std::vector<T>& result,std::string* stampOut=nullptr){
    if(!cap||id.size()!=64)return false;
    if(id==writing)finishWrite();
    try{
        const auto root=currentRoot();
        if(root.empty())return false;
        auto file=root/(id+".fmc");
        std::error_code ec;
        auto length=fs::file_size(file,ec);
        if(ec){++misses;return false;}
        if(length>cap||length>0x7fffffff||!fits(length)){++skipped;return false;}
        // Read directly into the final buffer. Authenticate the same byte
        // stream as the old format before publishing either header or pixels.
        std::unique_ptr<std::FILE,decltype(&std::fclose)> f(open_file(file,"rb"),std::fclose);
        if(!f)return false;
        char checksum[64];
        uint32_t n=0;
        if(length>68 && std::fread(checksum,1,64,f.get())==64 &&
           std::fread(&n,1,4,f.get())==4 && n<65536 && length>68+n &&
           (length-68-n)%sizeof(T)==0){
            const size_t size=length-68-n;
            Bytes prefix(4+n);
            std::memcpy(prefix.data(),&n,4);
            std::vector<T> data(size/sizeof(T));
            std::string why;
            if(std::fread(prefix.data()+4,1,n,f.get())==n &&
               std::fread(data.data(),1,size,f.get())==size &&
               std::fgetc(f.get())==EOF && !std::ferror(f.get()) &&
               winlab::hash(prefix.data(),prefix.size(),data.data(),size)==std::string(checksum,64) &&
               Json::parse(std::string(prefix.begin()+4,prefix.end()),header,why) && header.at("key").as_string()==id){
                f.reset();
                result=std::move(data);
                if(stampOut)stampOut->assign(checksum,64);
                fs::last_write_time(file,fs::file_time_type::clock::now(),ec);
                return true;
            }
        }
        f.reset();
        ++corrupt;fs::remove(file,ec);
    }catch(...){}
    return false;
}
void save(const std::string& id,Json header,const void* data,size_t size,std::string* stampOut=nullptr,
          std::shared_ptr<const void> source={},std::shared_ptr<std::string> identityOut={}){
    finishWrite();
    if(!cap||id.size()!=64||!size||size+65536>cap||size>0x7ffe0000||!fits(size)){++skipped;return;}
    try{
        const auto root=currentRoot();
        if(root.empty())return;
        if(root==winlab::cacheRoot())fs::create_directories(root);
        header.set("key",str(id));
        auto text=header.dump();
        if(text.size()>=65536)return;
        uint32_t n=uint32_t(text.size());
        Bytes raw(68+n);
        std::memcpy(raw.data()+64,&n,4);
        std::memcpy(raw.data()+68,text.data(),n);
        if(fs::space(root).available<raw.size()+size+536870912ULL)return;
        prune(cap-raw.size()-size);
        // Pin the original read-only float buffer, never a second full image.
        // A render stamp is synchronous because it is part of the reply.
        auto write=[file=root/(id+".fmc"),prefix=std::move(raw),data,size,
                    source,identityOut,stampOut]() mutable {
            auto checksum=winlab::hash(prefix.data()+64,prefix.size()-64,data,size);
            if(checksum.size()!=64)return false;
            std::memcpy(prefix.data(),checksum.data(),64);
            std::string error;
            if(!write_file_atomic(file,prefix,true,error,data,size))return false;
            if(stampOut)*stampOut=std::move(checksum);
            if(identityOut)*identityOut=identity(file);
            return true;
        };
        if(source && !stampOut){
            writing=id;
            try {
                writer=std::async(std::launch::async,write);
                return;
            } catch(...) {writing.clear();}
        }
        if(write())++writes;
    }catch(...){}
}
Json report(const Json& p){
    finishWrite();
    if(p.at("prepare").is_object())return prepareLocation(p.at("prepare"));
    configureLocation(p.at("location"));
    if(p.at("gb").is_number())cap=uint64_t(std::llround(std::clamp(p.at("gb").as_double(),0.,500.)*1e9));
    if(p.at("reserve").is_number())reserve=uint64_t(std::clamp(p.at("reserve").as_int(),0,32768))<<20;
    if(p.at("limit").is_number())limit=uint64_t(std::clamp(p.at("limit").as_int(),0,262144))<<20;
    if(p.at("exceed").is_bool())exceed=p.at("exceed").as_bool();
    Json r=Json::object();
    auto m=winlab::usage();
    r.set("path",str(path_utf8(currentRoot())));
    r.set("fallback",Json(unavailable));
    r.set("bytes",number(prune(p.at("clear").as_bool()?0:cap)));
    r.set("limitBytes",number(cap));
    r.set("decodeHits",number(decodeHits));r.set("printHits",number(printHits));
    r.set("misses",number(misses));r.set("writes",number(writes));r.set("corrupt",number(corrupt));r.set("skipped",number(skipped));
    r.set("resident",number(m.resident));r.set("peak",number(m.peak));r.set("available",number(m.available));
    r.set("decodeMs",number(lastDecode));r.set("renderMs",number(lastRender));
    return r;
}
}
