#include "platform.hpp"
#include "image_io.hpp"
#include <cmath>
#include <exiv2/exiv2.hpp>
#include <set>
#include <string_view>

namespace spkhost {
// Only local photos. A malformed optional EXIF field must not stop a decode.
void shooting_metadata(const std::filesystem::path& path, Metadata& m) {
    try {
        auto photo = Exiv2::ImageFactory::open(path_utf8(path),false);
        if (!photo) return;
        photo->readMetadata();
        const auto& exif = photo->exifData();
        auto number = [&](const char* key) -> std::optional<double> {
            try {
                const auto it = exif.findKey(Exiv2::ExifKey(key));
                if (it != exif.end() && it->count()) {
                    double x = it->toFloat();
                    if (std::isfinite(x)) return x;
                }
            } catch(const Exiv2::Error&) {}
            return {};
        };
        if (auto v=number("Exif.Photo.FNumber");v && *v>0) m.aperture=v;
        if (auto v=number("Exif.Photo.ExposureTime");v && *v>0) m.shutter_s=v;
        if (auto v=number("Exif.Photo.FocalLengthIn35mmFilm");v && *v>0) m.equivalent_mm=*v;
        m.exposure_bias=number("Exif.Photo.ExposureBiasValue");
        m.exposure_program=number("Exif.Photo.ExposureProgram");
        const auto date=exif.findKey(Exiv2::ExifKey("Exif.Photo.DateTimeOriginal"));
        if(date!=exif.end() && date->count()) m.datetime_original=date->toString();
    } catch(const std::exception&) {}
}
// Copy descriptive fields only. The encoder owns orientation, layout, ICC,
// bit depth and dimensions; never replay source edits or raw previews.
static bool descriptive(const Exiv2::Xmpdatum& d,int policy) {
    static const std::set<std::string> names{
        "dc.creator","dc.rights","dc.description","dc.subject","dc.title",
        "xmp.Rating","xmp.Label","xmp.CreateDate","exif.GPSProcessingMethod","exif.GPSAreaInformation",
        "photoshop.AuthorsPosition","photoshop.CaptionWriter","photoshop.Category","photoshop.City",
        "photoshop.Country","photoshop.Credit","photoshop.DateCreated","photoshop.Headline",
        "photoshop.Instructions","photoshop.Source","photoshop.State","photoshop.SupplementalCategories",
        "photoshop.TransmissionReference","photoshop.Urgency","iptc.CiAdrCity","iptc.CiAdrCtry",
        "iptc.CiAdrExtadr","iptc.CiAdrPcode","iptc.CiAdrRegion","iptc.CiEmailWork","iptc.CiTelWork",
        "iptc.CiUrlWork","iptc.CountryCode","iptc.IntellectualGenre","iptc.Location","iptc.Scene",
        "iptc.SubjectCode","iptc.CreatorContactInfo"
    };
    const auto tag=d.tagName();
    if(d.groupName()=="exif"&&tag.starts_with("GPS"))return policy&8;
    if(tag=="CreateDate"||tag=="DateCreated")return policy&2;
    if(!(policy&4))return false;
    return names.contains(d.groupName()+"."+tag.substr(0,tag.find_first_of("[/")));
}

void export_metadata(const std::filesystem::path& path, std::vector<uint8_t>& bytes, uint32_t w, uint32_t h,int policy) {
    if(policy<0||policy>15)throw std::runtime_error("Invalid metadata policy");
    static const bool xmp=Exiv2::XmpParser::initialize();
    Exiv2::ExifData fields;
    Exiv2::IptcData iptc;
    Exiv2::XmpData tags;
    if(!path.empty()){
        std::vector<uint8_t> input;
        std::string why;
        if(read_file(path,input,why) && !input.empty()){
            try {
                auto src=Exiv2::ImageFactory::open(input.data(),input.size());
                src->readMetadata();
                static const std::set<std::string> image{"Make","Model","Artist","Copyright","ImageDescription","DateTime"};
                for(const auto& d:src->exifData()){
                    const auto group=d.groupName(), name=d.tagName();
                    const bool date=name.find("Time")!=std::string::npos&&name!="ExposureTime"&&name!="SelfTimerMode";
                    const bool author=name=="Artist"||name=="Copyright"||name=="CameraOwnerName"||name=="ImageDescription"||name=="UserComment";
                    if(!(policy & (group=="GPSInfo"?8:author?4:date?2:1))) continue;
                    if((group=="Image" && image.contains(name)) || group=="GPSInfo" ||
                       (group=="Photo" && name!="MakerNote" && name!="ColorSpace" &&
                        name!="ComponentsConfiguration" && name!="CompressedBitsPerPixel" && name!="CFAPattern" &&
                        name!="PixelXDimension" && name!="PixelYDimension" && name!="InteroperabilityTag" &&
                        !name.starts_with("0x"))) fields.add(d);
                }
                // Do not forward opaque IPTC payloads when any category is private.
                for(const auto& v:src->iptcData()){
                    const auto name=v.tagName();
                    if(policy==15 || ((policy&4)&&(name=="Byline"||name=="Copyright"||name=="Credit")) ||
                       ((policy&2)&&(name=="DateCreated"||name=="TimeCreated")))iptc.add(v);
                }
                if(xmp){
                    for(const auto& d:src->xmpData()) if(descriptive(d,policy)) tags.add(d);
                    // PNG stores IPTC in a legacy raw profile. Also provide the
                    // equivalent descriptive fields for XMP-only readers.
                    Exiv2::XmpData mapped;
                    Exiv2::copyIptcToXmp(iptc,mapped);
                    for(const auto& d:mapped)
                        if(descriptive(d,policy) && tags.findKey(Exiv2::XmpKey(d.key()))==tags.end()) tags.add(d);
                }
            } catch(const Exiv2::Error&) {
                // LibRaw also supports formats that Exiv2 cannot identify.
                // Keep the original encoder's camera fields for these.
                fields.clear();iptc.clear();tags.clear();
            }
        }
    }
    auto out=Exiv2::ImageFactory::open(bytes.data(),bytes.size());
    out->readMetadata();
    auto& ex=out->exifData();
    for(const auto& d:fields){
        const auto key=Exiv2::ExifKey(d.key());
        auto existing=ex.findKey(key);
        if(existing!=ex.end()) ex.erase(existing);
        ex.add(d);
    }
    ex["Exif.Image.Software"]="FrameMatter 0.2.0";
    ex["Exif.Photo.ColorSpace"]=uint16_t(65535);
    ex["Exif.Image.Orientation"]=uint16_t(1);
    ex["Exif.Photo.PixelXDimension"]=w;
    ex["Exif.Photo.PixelYDimension"]=h;
    out->setIptcData(iptc);
    out->setXmpData(tags);
    out->writeMetadata();
    auto& io=out->io();
    if(io.open()!=0 || !io.size())throw std::runtime_error("Cannot read encoded metadata");
    std::vector<uint8_t> result(io.size());
    if(io.read(result.data(),result.size())!=result.size())throw std::runtime_error("Incomplete metadata write");
    bytes.swap(result);
}
}
