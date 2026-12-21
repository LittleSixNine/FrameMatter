#include "pipeline.hpp"
#include "windows_unported.hpp"
namespace spk {
bool Pipeline::node_wide_leak(const Image& in, Image& out, std::string& error) {
    if (params_.print_render.wide_leaks.active) {
        error = windows_unported_error(params_);
        return false;
    }
    out = in;
    return true;
}
bool Pipeline::node_aging_texture(const Image& in, Image& out, std::string& error) {
    if (params_.print_render.aging.active) {
        error = windows_unported_error(params_);
        return false;
    }
    out = in;
    return true;
}
}
