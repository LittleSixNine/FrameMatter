#pragma once
#include <filesystem>
#include <vector>
#include <string>
#include <cstdint>
namespace winlab {
std::string fileStamp(const std::filesystem::path&);
std::string hash(const void*,size_t,const void* tail=nullptr,size_t tailBytes=0);
std::vector<std::string> profiles();
std::vector<uint8_t> profile(const std::string&);
bool convert(const std::vector<uint8_t>&,const std::vector<uint8_t>&,std::vector<uint16_t>&);
std::filesystem::path cacheRoot();
bool localPhoto(const std::filesystem::path&);
std::string directoryStamp(const std::filesystem::path&);
struct Usage{uint64_t resident=0,peak=0,available=0;};
Usage usage();
}
