#pragma once
#include "image_io.hpp"

namespace spkhost {
void load_lens_profiles(const std::filesystem::path& root);
bool lens_available(const Metadata& metadata);
bool correct_lens(const Metadata& metadata, FloatImage& image);
}
