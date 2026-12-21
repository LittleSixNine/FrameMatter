#define NOMINMAX
#include <windows.h>
#include <bcrypt.h>
#include <psapi.h>
#include <icm.h>
#include <shlobj.h>
#include <algorithm>
#include <cstring>
#include "native_services.hpp"
#include "platform.hpp"
namespace winlab {
namespace fs=std::filesystem;
using namespace spkhost;
std::string hash(const void* p,size_t n){
    if(n>ULONG_MAX)return {};
    BCRYPT_ALG_HANDLE alg=nullptr;
    if(BCryptOpenAlgorithmProvider(&alg,BCRYPT_SHA256_ALGORITHM,nullptr,0))return {};
    UCHAR digest[32];
    BCRYPT_HASH_HANDLE h=nullptr;
    auto failed=BCryptCreateHash(alg,&h,nullptr,0,nullptr,0,0)||
        BCryptHashData(h,(PUCHAR)p,ULONG(n),0)||BCryptFinishHash(h,digest,32,0);
    if(h)BCryptDestroyHash(h);
    BCryptCloseAlgorithmProvider(alg,0);
    if(failed)return {};
    std::string result;
    for(auto b:digest){result+="0123456789abcdef"[b>>4];result+="0123456789abcdef"[b&15];}
    return result;
}
fs::path cacheRoot(){
    wchar_t dir[MAX_PATH];
    if(FAILED(SHGetFolderPathW(nullptr,CSIDL_LOCAL_APPDATA,nullptr,SHGFP_TYPE_CURRENT,dir)))return {};
    return fs::path(dir)/L"FrameMatter"/L"DevelopCache";
}
Usage usage(){
    MEMORYSTATUSEX sys{};sys.dwLength=sizeof sys;
    PROCESS_MEMORY_COUNTERS self{};
    GlobalMemoryStatusEx(&sys);GetProcessMemoryInfo(GetCurrentProcess(),&self,sizeof self);
    return {self.WorkingSetSize,self.PeakWorkingSetSize,sys.ullAvailPhys};
}
static fs::path colorDir(){
    DWORD size=0;
    GetColorDirectoryW(nullptr,nullptr,&size);
    if(!size||size>65536)return {};
    std::vector<wchar_t> buf(size+1);
    if(!GetColorDirectoryW(nullptr,buf.data(),&size))return {};
    return fs::path(buf.data());
}
std::vector<uint8_t> profile(const std::string& name){
    const auto dir=colorDir(),file=utf8_path(name);
    if(dir.empty()||name.empty()||file.filename()!=file||name.find(':')!=std::string::npos)return {};
    auto ext=path_utf8(file.extension());
    std::transform(ext.begin(),ext.end(),ext.begin(),[](unsigned char c){return char(std::tolower(c));});
    if(ext!=".icc"&&ext!=".icm")return {};
    std::error_code ec;
    if(!fs::is_regular_file(dir/file,ec)||fs::file_size(dir/file,ec)>64*1024*1024)return {};
    std::string error;
    std::vector<uint8_t> bytes;
    if(!read_file(dir/file,bytes,error)||bytes.size()<132||std::memcmp(bytes.data()+36,"acsp",4)||std::memcmp(bytes.data()+16,"RGB ",4))return {};
    PROFILE source{PROFILE_MEMBUFFER,bytes.data(),DWORD(bytes.size())};
    auto h=OpenColorProfileW(&source,PROFILE_READ,FILE_SHARE_READ,OPEN_EXISTING);
    if(!h)return {};
    BOOL valid=FALSE;
    IsColorProfileValid(h,&valid);
    CloseColorProfile(h);
    return valid?std::move(bytes):std::vector<uint8_t>{};
}
std::vector<std::string> profiles(){
    std::vector<std::string> out;
    auto dir=colorDir();
    if(dir.empty())return out;
    std::error_code ec;
    for(fs::directory_iterator it(dir,ec),end;!ec&&it!=end;it.increment(ec)){
        auto name=path_utf8(it->path().filename());
        if(!profile(name).empty())out.push_back(name);
    }
    std::sort(out.begin(),out.end());return out;
}
// COLOR_RGB is three WORDs, unlike the 8-bit bitmap translation API.
bool convert(const std::vector<uint8_t>& src,const std::vector<uint8_t>& dst,std::vector<uint16_t>& rgba){
    auto open=[](const auto& bytes){
        PROFILE p{PROFILE_MEMBUFFER,const_cast<uint8_t*>(bytes.data()),DWORD(bytes.size())};
        return OpenColorProfileW(&p,PROFILE_READ,FILE_SHARE_READ,OPEN_EXISTING);
    };
    std::vector<COLOR> a(32768),b(a.size());
    HPROFILE pair[]={open(src),open(dst)};
    DWORD intent=INTENT_RELATIVE_COLORIMETRIC;
    auto link=pair[0]&&pair[1]?CreateMultiProfileTransform(pair,2,&intent,1,BEST_MODE,0):nullptr;
    bool ok=link!=nullptr;
    for(size_t i=0;ok&&i<rgba.size()/4;i+=a.size()){
        DWORD n=DWORD(std::min(a.size(),rgba.size()/4-i));
        for(size_t j=0;j<n;++j)std::memcpy(&a[j].rgb,&rgba[4*(i+j)],6);
        ok=TranslateColors(link,a.data(),n,COLOR_RGB,b.data(),COLOR_RGB);
        if(ok)for(size_t j=0;j<n;++j)std::memcpy(&rgba[4*(i+j)],&b[j].rgb,6);
    }
    if(link)DeleteColorTransform(link);
    for(auto p:pair)if(p)CloseColorProfile(p);
    return ok;
}
}
