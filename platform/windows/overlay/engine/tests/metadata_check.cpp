// Round-trip synthetic camera tags through the actual Windows metadata writer.
#include "platform.hpp"
#include <exiv2/exiv2.hpp>
#include <iostream>
#include <cassert>
namespace spkhost {void export_metadata(const std::filesystem::path&,std::vector<uint8_t>&,uint32_t,uint32_t,int);}
int main(int argc,char** argv){
    assert(argc==2);
    namespace fs=std::filesystem;
    const auto dir=fs::path(argv[1]);
    auto src=dir/"source.jpg";
    const char* tags[]={"Exif.Image.Make","Exif.Photo.DateTimeOriginal","Exif.Image.Artist","Exif.GPSInfo.GPSLatitudeRef"};
    {
      auto input=Exiv2::ImageFactory::open(src.string());
      input->readMetadata();
      auto& ex=input->exifData();
      ex[tags[0]]="Lab";
      ex[tags[1]]="2026:01:02 03:04:05";
      ex[tags[2]]="Test";
      ex[tags[3]]="N";
      ex["Exif.GPSInfo.GPSLatitude"]="40/1 30/1 5/1";
      input->writeMetadata();
    }
    for(const auto& ext:{"jpg","png","tif"}){
      for(int mask=0;mask<16;mask++){
        std::vector<uint8_t> bytes;
        std::string err;
        assert(spkhost::read_file(dir/("clean."+std::string(ext)),bytes,err));
        spkhost::export_metadata(src,bytes,40,30,mask);
        auto out=dir/(std::to_string(mask)+"."+ext);
        assert(spkhost::write_file_atomic(out,bytes,true,err));
        auto check=Exiv2::ImageFactory::open(out.string());
        check->readMetadata();
        const auto& fields=check->exifData();
        for(int i=0;i<4;i++){
          bool present=fields.findKey(Exiv2::ExifKey(tags[i]))!=fields.end();
          if(present!=bool(mask&(1<<i))){std::cerr<<ext<<" "<<mask<<" "<<tags[i]<<" failed\n";return 1;}
        }
      }
      std::cout<<ext<<": 16 privacy combinations passed\n";
    }
}
