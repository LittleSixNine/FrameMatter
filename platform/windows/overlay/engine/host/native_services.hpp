#pragma once
#include <filesystem>
#include <vector>
#include <string>
#include <cstdint>
namespace winlab {
std::string hash(const void*,size_t);
std::vector<std::string> profiles();
std::vector<uint8_t> profile(const std::string&);
bool convert(const std::vector<uint8_t>&,const std::vector<uint8_t>&,std::vector<uint16_t>&);
std::filesystem::path cacheRoot();
struct Usage{uint64_t resident=0,peak=0,available=0;};
Usage usage();
}
