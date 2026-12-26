#include "platform.hpp"

#include <atomic>
#include <thread>

#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#include <process.h>
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <shellapi.h>
#else
#include <cerrno>
#include <unistd.h>
#endif

namespace spkhost {

std::filesystem::path utf8_path(const std::string& utf8) {
    std::u8string u(utf8.begin(), utf8.end());
    std::filesystem::path path(u);
#ifdef _WIN32
    // Leave room for the temporary name used by atomic writes. File dialogs
    // and Rust return ordinary absolute paths, even beyond MAX_PATH.
    if (path.native().size() >= 220 && path.is_absolute()) {
        path.make_preferred();
        auto name = path.native();
        if (!name.starts_with(LR"(\\?\)") && !name.starts_with(LR"(\\.\)")) {
            name = path.lexically_normal().native();
            if (name.starts_with(LR"(\\)")) return LR"(\\?\UNC\)" + name.substr(2);
            return LR"(\\?\)" + name;
        }
    }
#endif
    return path;
}

std::string path_utf8(const std::filesystem::path& path) {
#ifdef _WIN32
    // Keep the public UTF-8 path stable when it crosses back to the webview.
    auto name = path.native();
    if (name.starts_with(LR"(\\?\UNC\)")) name = LR"(\\)" + name.substr(8);
    else if (name.starts_with(LR"(\\?\)") && name.size() > 6 && name[5] == L':') name.erase(0, 4);
    const auto u = std::filesystem::path(name).u8string();
#else
    const std::u8string u = path.u8string();
#endif
    return std::string(u.begin(), u.end());
}

void set_binary_stdio() {
#ifdef _WIN32
    _setmode(_fileno(stdin), _O_BINARY);
    _setmode(_fileno(stdout), _O_BINARY);
#endif
}

std::FILE* open_file(const std::filesystem::path& path, const char* mode) {
#ifdef _WIN32
    std::wstring wmode(mode, mode + std::char_traits<char>::length(mode));
    return _wfopen(path.c_str(), wmode.c_str());
#else
    return std::fopen(path.c_str(), mode);
#endif
}

bool read_file(const std::filesystem::path& path, std::vector<uint8_t>& out, std::string& error) {
    std::FILE* f = open_file(path, "rb");
    if (!f) { error = "cannot open " + path_utf8(path); return false; }
    out.clear();
    uint8_t chunk[1 << 16];
    size_t n;
    while ((n = std::fread(chunk, 1, sizeof chunk, f)) > 0) out.insert(out.end(), chunk, chunk + n);
    const bool bad = std::ferror(f) != 0;
    std::fclose(f);
    if (bad) { error = "read failed: " + path_utf8(path); return false; }
    return true;
}

static int process_id() {
#ifdef _WIN32
    return _getpid();
#else
    return int(getpid());
#endif
}

bool write_file_atomic(const std::filesystem::path& path, const std::vector<uint8_t>& bytes,
                       bool overwrite, std::string& error, const void* tail, size_t tailBytes) {
    namespace fs = std::filesystem;
    static std::atomic<unsigned> counter{0};
    std::error_code ec;
    if (!overwrite && fs::exists(path, ec)) {
        error = "destination exists: " + path_utf8(path);
        return false;
    }
    const fs::path dir = path.has_parent_path() ? path.parent_path() : fs::path(".");
    if (!fs::is_directory(dir, ec)) {
        error = "destination folder does not exist: " + path_utf8(dir);
        return false;
    }
    if(fs::exists(path,ec) && (!fs::is_regular_file(path,ec) || fs::hard_link_count(path,ec)!=1 || ec)){
        error="Refusing to replace a linked or special file";return false;
    }
#ifdef _WIN32
    for(auto p=path;!p.empty();p=p.parent_path()){
        const auto attrs=GetFileAttributesW(p.c_str());
        if(attrs!=INVALID_FILE_ATTRIBUTES && (attrs&FILE_ATTRIBUTE_REPARSE_POINT)){
            error="Destination uses a reparse point";return false;
        }
        if(p==p.parent_path())break;
    }
#endif
    const fs::path partial = dir / utf8_path(".fm-partial-" +
                                             std::to_string(process_id()) + "-" +
                                             std::to_string(counter++));
    std::FILE* f = open_file(partial, "wbx");
    if (!f) { error = "cannot create " + path_utf8(partial); return false; }
    const bool wrote = (bytes.empty() || std::fwrite(bytes.data(), 1, bytes.size(), f) == bytes.size()) &&
                       (!tailBytes || std::fwrite(tail, 1, tailBytes, f) == tailBytes);
    const bool closed = std::fclose(f) == 0;
    if (!wrote || !closed) {
        fs::remove(partial, ec);
        error = "write failed: " + path_utf8(partial);
        return false;
    }
#ifdef _WIN32
    const DWORD flags = MOVEFILE_WRITE_THROUGH | (overwrite ? MOVEFILE_REPLACE_EXISTING : 0);
    if (!MoveFileExW(partial.c_str(), path.c_str(), flags)) {
        const DWORD failure=GetLastError();
        fs::remove(partial, ec);
        error = "rename into place failed (" + std::to_string(failure) + "): " + path_utf8(path);
        return false;
    }
#else
    if (!overwrite) {
        // link(2) refuses an existing name atomically; rename would replace it.
        // Some filesystems (FAT, exFAT, some FUSE) have no hard links; there
        // the existence check above and a rename are the best available.
        if (::link(partial.c_str(), path.c_str()) != 0) {
            const int err = errno;
            if (err == EEXIST) {
                fs::remove(partial, ec);
                error = "destination exists: " + path_utf8(path);
                return false;
            }
            fs::rename(partial, path, ec);
            if (ec) {
                fs::remove(partial, ec);
                error = "rename into place failed: " + path_utf8(path);
                return false;
            }
            return true;
        }
        fs::remove(partial, ec);
    } else {
        fs::rename(partial, path, ec);
        if (ec) {
            fs::remove(partial, ec);
            error = "rename into place failed: " + path_utf8(path);
            return false;
        }
    }
#endif
    return true;
}

unsigned hardware_threads() {
    const unsigned n = std::thread::hardware_concurrency();
    return n ? n : 4;
}

std::vector<std::string> utf8_args(int argc, char** argv) {
    std::vector<std::string> out;
#ifdef _WIN32
    (void)argc; (void)argv;
    int n = 0;
    LPWSTR* wide = CommandLineToArgvW(GetCommandLineW(), &n);
    for (int i = 0; wide && i < n; ++i) {
        const int len = WideCharToMultiByte(CP_UTF8, 0, wide[i], -1, nullptr, 0, nullptr, nullptr);
        std::string s(len > 0 ? size_t(len - 1) : 0, '\0');
        if (len > 1) WideCharToMultiByte(CP_UTF8, 0, wide[i], -1, s.data(), len, nullptr, nullptr);
        out.push_back(std::move(s));
    }
    if (wide) LocalFree(wide);
#else
    for (int i = 0; i < argc; ++i) out.emplace_back(argv[i]);
#endif
    return out;
}

std::filesystem::path executable_dir(const char* argv0) {
#ifdef _WIN32
    (void)argv0;
    std::wstring buffer(32768, L'\0');
    const DWORD len = GetModuleFileNameW(nullptr, buffer.data(), DWORD(buffer.size()));
    buffer.resize(len);
    return std::filesystem::path(buffer).parent_path();
#else
    std::error_code ec;
    std::filesystem::path self = std::filesystem::read_symlink("/proc/self/exe", ec);
    if (ec) self = std::filesystem::canonical(argv0, ec);
    return self.parent_path();
#endif
}

void set_env(const char* name, const std::string& value) {
#ifdef _WIN32
    _putenv_s(name, value.c_str());
#else
    setenv(name, value.c_str(), 1);
#endif
}

}  // namespace spkhost
