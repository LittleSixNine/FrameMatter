// spektralab-host -- the engine as a child process (desktop/HOST-PROTOCOL.md).
//
// stdin/stdout carry length-prefixed frames (u32 header_len, u32 payload_len,
// JSON header, binary payload); stderr is a free-form log. A reader thread
// owns stdin: it answers `ping`, `cancel` and `shutdown` itself and queues
// everything else for one worker thread, which owns the engine. So requests
// run in order, a render can be cancelled while it runs, and a host that is
// busy still answers a liveness check.
//
// The engine is reached only through its C ABI (`spk_engine.h`), exactly as
// the macOS app reaches it -- the host is a client of the engine, not a
// second implementation of any of it.

#include "stb_image.h"
#include <algorithm>
#include <atomic>
#include <sstream>
#include <locale>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <filesystem>
#include <map>
#include <memory>
#include <mutex>
#include <optional>
#include <set>
#include <string>
#include <thread>
#include <future>
#include <vector>

#include "image_io.hpp"
#include "native_services.hpp"
#include "json.hpp"
#include "output.hpp"
#include "platform.hpp"
#include "lens.hpp"
namespace spkhost { void shooting_metadata(const std::filesystem::path&, Metadata&); void export_metadata(const std::filesystem::path&,std::vector<uint8_t>&,uint32_t,uint32_t,int); }
#include "develop.hpp"
#include "linear_input.hpp"
#include "spektrafilm/spk_engine.h"
extern "C" spk_session* fm_open_resident(spk_session*,const char*,const char*,char**);
extern "C" size_t fm_release_idle(spk_engine*);

#ifndef SPEKTRALAB_HOST_VERSION
#define SPEKTRALAB_HOST_VERSION "0.2.0"
#endif

using spk::Json;
#include <map>
namespace spk::gpu {
std::map<std::string,std::pair<uint64_t,double>> node_timings(int action,bool& supported,bool& enabled);
}
namespace fs = std::filesystem;
using namespace spkhost;

namespace {

constexpr int kProtocol = 1;
constexpr uint32_t kMaxHeader = 64u << 20;

using Clock = std::chrono::steady_clock;
double ms_since(Clock::time_point t) {
    return std::chrono::duration<double, std::milli>(Clock::now() - t).count();
}

// --- logging -------------------------------------------------------------------

int g_log_level = 1;   // 0 error, 1 info, 2 debug
std::mutex g_log_mutex;
void log_line(int level, const std::string& text) {
    if (level > g_log_level) return;
    std::lock_guard<std::mutex> lock(g_log_mutex);
    static const char* names[] = {"error", "info", "debug"};
    std::fprintf(stderr, "spektralab-host %s: %s\n", names[level], text.c_str());
    std::fflush(stderr);
}

// --- framing -------------------------------------------------------------------

std::mutex g_out_mutex;

void write_frame(const Json& header, const void* payload = nullptr, size_t payload_len = 0) {
    const std::string text = header.dump();
    uint8_t prefix[8];
    const uint32_t h = uint32_t(text.size()), p = uint32_t(payload_len);
    for (int i = 0; i < 4; ++i) { prefix[i] = uint8_t(h >> (8 * i)); prefix[4 + i] = uint8_t(p >> (8 * i)); }
    std::lock_guard<std::mutex> lock(g_out_mutex);
    std::fwrite(prefix, 1, 8, stdout);
    std::fwrite(text.data(), 1, text.size(), stdout);
    if (payload_len) std::fwrite(payload, 1, payload_len, stdout);
    std::fflush(stdout);
}

bool read_exact(void* dst, size_t n) {
    uint8_t* p = static_cast<uint8_t*>(dst);
    while (n) {
        const size_t got = std::fread(p, 1, n, stdin);
        if (got == 0) return false;
        p += got;
        n -= got;
    }
    return true;
}

struct Request {
    uint32_t id = 0;
    std::string method;
    Json params = Json::object();
    std::vector<uint8_t> payload;
};

struct HostError {
    std::string code, message;
};

Json number(double v) { return Json(v); }
Json str(const std::string& s) { return Json(s); }

void respond_ok(uint32_t id, Json result, const void* payload = nullptr, size_t n = 0) {
    Json h = Json::object();
    h.set("id", number(id));
    h.set("ok", Json(true));
    h.set("result", std::move(result));
    write_frame(h, payload, n);
}

void respond_error(uint32_t id, const std::string& code, const std::string& message) {
    Json e = Json::object();
    e.set("code", str(code));
    e.set("message", str(message));
    Json h = Json::object();
    h.set("id", number(id));
    h.set("ok", Json(false));
    h.set("error", std::move(e));
    write_frame(h);
    log_line(2, "request " + std::to_string(id) + " failed: " + code + ": " + message);
}

void emit_event(Json event) { write_frame(event); }

// --- state ---------------------------------------------------------------------

struct Session {
    // Only an exact decoded object returned by recent::open is shareable.
    // A pathname or even matching dimensions alone never establish identity.
    std::weak_ptr<const void> input;
    std::string source_key;
    Json cached_geometry;
    DecodeOptions decode;
    std::string id;
    spk_session* handle = nullptr;
    std::string path;
    uint32_t width = 0, height = 0;
    Metadata metadata;
    std::string output_space = "ProPhoto RGB";
};

struct State {
    fs::path resources;
    spk_engine* engine = nullptr;
    std::string engine_error;
    std::map<std::string, std::shared_ptr<Session>> sessions;
    std::mutex sessions_mutex;   // the reader thread reads `sessions` for cancel
    uint64_t next_session = 1;
    std::map<std::string, OutputTransform> transforms;

    // cancellation
    std::mutex cancel_mutex;
    bool stop_requested=false;
    std::string running_session, running_progress;
    std::set<std::pair<std::string, std::string>> cancelled;   // (session, progress_id) not yet started
} g;

std::shared_ptr<Session> find_session(const Json& params) {
    const std::string id = params.at("session").as_string();
    std::lock_guard<std::mutex> lock(g.sessions_mutex);
    auto it = g.sessions.find(id);
    if (it == g.sessions.end()) throw HostError{"not_found", "no session '" + id + "'"};
    return it->second;
}

[[noreturn]] void engine_fail(spk_status status, const std::string& what) {
    const std::string message = what + ": " + spk_last_error(g.engine);
    if (status == SPK_ERR_CANCELLED) throw HostError{"cancelled", message};
    if (status == SPK_ERR_UNSUPPORTED) throw HostError{"unsupported", message};
    if (status == SPK_ERR_INVALID_ARG || status == SPK_ERR_USER) throw HostError{"bad_request", message};
    if (status == SPK_ERR_IO) throw HostError{"io_error", message};
    throw HostError{"engine_error", message};
}

void need_engine() {
    if (!g.engine) throw HostError{"engine_error", "the engine did not start: " + g.engine_error};
}

Json parse_json(const char* text) {
    Json out;
    std::string error;
    if (!text || !Json::parse(text, out, error)) throw HostError{"internal", "engine returned unparsable JSON: " + error};
    return out;
}

Json take_json(char* text) {
    Json out;
    std::string error;
    const bool ok = text && Json::parse(text, out, error);
    if (text) spk_string_free(text);
    if (!ok) throw HostError{"internal", "engine returned unparsable JSON: " + error};
    return out;
}

const std::string& require_string(const Json& params, const char* key) {
    const Json& v = params.at(key);
    if (!v.is_string() || v.as_string().empty()) throw HostError{"bad_request", std::string("missing string '") + key + "'"};
    return v.as_string();
}

std::string optional_string(const Json& params, const char* key, const std::string& fallback = {}) {
    const Json& v = params.at(key);
    return v.is_string() ? v.as_string() : fallback;
}

std::string iso_datetime(const std::string& exif) {
    // "YYYY:MM:DD HH:MM:SS" -> "YYYY-MM-DDTHH:MM:SS"
    if (exif.size() >= 19 && exif[4] == ':' && exif[7] == ':') {
        std::string s = exif.substr(0, 19);
        s[4] = '-'; s[7] = '-'; s[10] = 'T';
        return s;
    }
    return exif;
}

Json metadata_json(const Metadata& m) {
    Json j = Json::object();
    if (!m.make.empty()) j.set("make", str(m.make));
    if (!m.model.empty()) j.set("model", str(m.model));
    j.set("lens_supported",Json(lens_available(m)));
    if (!m.lens.empty()) j.set("lens", str(m.lens));
    if (m.exposure_program) j.set("exposure_program",number(*m.exposure_program));
    if (m.exposure_bias) j.set("exposure_bias",number(*m.exposure_bias));
    if (m.equivalent_mm>0) j.set("equivalent_mm",number(m.equivalent_mm));
    if (m.iso) j.set("iso", number(*m.iso));
    if (m.shutter_s) j.set("shutter_s", number(*m.shutter_s));
    if (m.aperture) j.set("aperture", number(*m.aperture));
    if (m.focal_mm) j.set("focal_mm", number(*m.focal_mm));
    if (!m.datetime_original.empty()) j.set("datetime_original", str(iso_datetime(m.datetime_original)));
    j.set("orientation", number(m.orientation));
    if (m.as_shot_temperature_k && m.as_shot_tint) {
        Json a = Json::object();
        a.set("temperature_k", number(std::round(*m.as_shot_temperature_k)));
        a.set("tint", number(std::round(*m.as_shot_tint * 10) / 10));
        j.set("as_shot", std::move(a));
    }
    return j;
}

Exif exif_of(const Metadata& m) {
    Exif e;
    e.make = m.make;
    e.model = m.model;
    e.lens = m.lens;
    e.datetime_original = m.datetime_original;
    e.iso = m.iso.value_or(0);
    e.shutter_s = m.shutter_s.value_or(0);
    e.aperture = m.aperture.value_or(0);
    e.focal_mm = m.focal_mm.value_or(0);
    return e;
}

std::string output_space_of(const Json& params) {
    const Json& nested = params.path("io.output_color_space");
    if (nested.is_string()) return nested.as_string();
    const Json& flat = params.at("output_color_space");
    if (flat.is_string()) return flat.as_string();
    return "ProPhoto RGB";
}

const OutputTransform& transform(const std::string& src, const std::string& dst) {
    const std::string key = src + "->" + dst;
    auto it = g.transforms.find(key);
    if (it != g.transforms.end()) return it->second;
    OutputTransform t;
    std::string error;
    if (!t.fetch(g.engine, src, dst, error)) throw HostError{"engine_error", "output transform " + key + ": " + error};
    return g.transforms.emplace(key, std::move(t)).first->second;
}

// Holds a spk_result and frees it.
struct Result {
    spk_result r{};
    ~Result() { if (r.texture) spk_result_free(&r); }
};

// Engine pixels -> the requested wire format. Fills `image` and `payload`.
void package_pixels(const spk_result& r, const std::string& source_space, const Json& params, Json& image,
                    std::vector<uint8_t>& payload) {
    const std::string format = optional_string(params, "format", "rgba8");
    std::string display = optional_string(params, "display");
    if (format != "rgba8" && format != "rgba16") throw HostError{"bad_request", "format must be rgba8 or rgba16"};
    if (format == "rgba8" && display.empty()) display = "srgb";
    const uint32_t w = r.width, h = r.height, stride = r.row_stride_px ? r.row_stride_px : r.width;
    image = Json::object();
    image.set("width", number(w));
    image.set("height", number(h));
    image.set("format", str(format));
    if (format == "rgba16" && display.empty()) {
        payload.resize(size_t(w) * h * 8);
        for (uint32_t y = 0; y < h; ++y) {
            const uint16_t* row = r.rgba16 + size_t(y) * stride * 4;
            uint8_t* out = &payload[size_t(y) * w * 8];
            for (size_t i = 0; i < size_t(w) * 4; ++i) { out[2 * i] = uint8_t(row[i]); out[2 * i + 1] = uint8_t(row[i] >> 8); }
        }
        image.set("color_space", str(source_space));
        image.set("row_bytes", number(double(w) * 8));
        return;
    }
    const std::string target = engine_space_name(display);
    if (target.empty()) throw HostError{"bad_request", "display must be srgb, display-p3 or prophoto"};
    if(source_space=="ProPhoto RGB" && target==source_space){
        const size_t bytes=format=="rgba8"?4:8;
        payload.resize(size_t(w)*h*bytes);
        for(uint32_t y=0;y<h;y++){
            const auto row=r.rgba16+size_t(y)*stride*4;
            auto dst=payload.data()+size_t(y)*w*bytes;
            if(bytes==8)std::memcpy(dst,row,size_t(w)*8);
            else for(size_t i=0;i<size_t(w)*4;++i)dst[i]=uint8_t((row[i]+128)/257);
        }
        image.set("color_space",str(target));image.set("row_bytes",number(double(w)*bytes));return;
    }
    const OutputTransform& t = transform(source_space, target);
    std::vector<float> lin;
    t.to_linear(r.rgba16, w, h, stride, lin);
    if (format == "rgba8") {
        t.encode_rgba8(lin, payload);
        image.set("row_bytes", number(double(w) * 4));
    } else {
        std::vector<uint16_t> px;
        t.encode_rgba16(lin, px);
        payload.resize(px.size() * 2);
        for (size_t i = 0; i < px.size(); ++i) { payload[2 * i] = uint8_t(px[i]); payload[2 * i + 1] = uint8_t(px[i] >> 8); }
        image.set("row_bytes", number(double(w) * 8));
    }
    image.set("color_space", str(target));
}

void progress_event(const Session& s, const std::string& progress_id, double fraction, const char* stage) {
    if (progress_id.empty()) return;
    Json e = Json::object();
    e.set("event", str("progress"));
    e.set("session", str(s.id));
    e.set("progress_id", str(progress_id));
    e.set("fraction", number(fraction));
    e.set("stage", str(stage));
    emit_event(std::move(e));
}

// Marks the session/progress pair as the one in flight; throws if it was
// cancelled while queued.
struct Running {
    Running(const std::string& session, const std::string& progress) {
        std::lock_guard<std::mutex> lock(g.cancel_mutex);
        if (!progress.empty() && g.cancelled.erase({session, progress}))
            throw HostError{"cancelled", "cancelled before it started"};
        g.stop_requested=false;
        g.running_session = session;
        g.running_progress = progress;
    }
    void checkpoint() const {
        std::lock_guard<std::mutex> lock(g.cancel_mutex);
        if(g.stop_requested)throw HostError{"cancelled","request superseded"};
    }
    ~Running() {
        std::lock_guard<std::mutex> lock(g.cancel_mutex);
        g.running_session.clear();
        g.running_progress.clear();
    }
};

// --- methods -------------------------------------------------------------------

const std::string& host_build_info() {
    static const auto build = std::string(spk_build_info()) + " / host " FM_HOST_REVISION;
    return build;
}

Json m_hello(const Request&) {
    Json r = Json::object();
    r.set("protocol", number(kProtocol));
    r.set("host_version", str(SPEKTRALAB_HOST_VERSION));
    r.set("build_info", str(host_build_info()));
    r.set("resources_dir", str(path_utf8(g.resources)));
    Json backend = Json::object();
    backend.set("api", str("vulkan"));
    if (!g.engine) {
        backend.set("available", Json(false));
        backend.set("error", str(g.engine_error));
        r.set("backend", std::move(backend));
        r.set("capabilities", Json());
        return r;
    }
    Json caps = parse_json(spk_capabilities(g.engine));
    const Json& b = caps.at("backend");
    backend.set("available", Json(true));
    backend.set("device_name", str(b.at("gpu").as_string()));
    backend.set("math_mode", str(b.at("math_mode").as_string()));
    backend.set("render_core", str(b.at("render_core").as_string()));
    r.set("backend", std::move(backend));
    r.set("capabilities", std::move(caps));
    Json methods = Json::array();
    for (const char* m : {"hello", "ping", "shutdown", "params_schema", "print_lut_catalog", "memory_report", "gpu_timings",
                          "probe", "display_lut", "pick_neutral", "input_balance", "clear_meter", "draft_ev", "thumbnail", "prime_raw", "prime_card", "open", "redecode", "close", "set_params", "get_params", "solve", "render",
                          "scene_latitude", "overscan_geometry", "preview_stock_lut", "cancel", "progress",
                          "export_image", "export_cube", "export_di", "write_image", "native_print_output", "soft_proof","system_profiles","develop_cache","cache_location"})
        methods.push(str(m));
    r.set("methods", std::move(methods));
    return r;
}

Json m_params_schema(const Request&) { need_engine(); return parse_json(spk_params_schema(g.engine)); }
Json m_print_lut_catalog(const Request&) { need_engine(); return parse_json(spk_print_lut_catalog(g.engine)); }
Json m_memory_report(const Request&) { need_engine(); return parse_json(spk_memory_report(g.engine)); }

Json m_probe(const Request& q) {
    Probe p;
    std::string error;
    const fs::path path = utf8_path(require_string(q.params, "path"));
    if (!probe_file(path, p, error)) {
        std::error_code ec;
        throw HostError{fs::exists(path, ec) ? "decode_failed" : "not_found", error};
    }
    Json r = Json::object();
    r.set("kind", str(kind_name(p.kind)));
    r.set("width", number(p.width));
    r.set("height", number(p.height));
    shooting_metadata(path,p.metadata);
    r.set("metadata", metadata_json(p.metadata));
    return r;
}

Json m_thumbnail(const Request& q, std::vector<uint8_t>& payload) {
    const fs::path path = utf8_path(require_string(q.params, "path"));
    const uint32_t long_edge = uint32_t(std::max(1, q.params.at("long_edge").as_int(256)));
    Rgba8 t;
    std::string source, error;
    std::error_code ec;
    if (!fs::exists(path, ec)) throw HostError{"not_found", "not found: " + path_utf8(path)};
    if (!thumbnail(path, long_edge, t, source, error)) throw HostError{"decode_failed", error};
    Json image = Json::object();
    image.set("width", number(t.width));
    image.set("height", number(t.height));
    image.set("format", str("rgba8"));
    image.set("color_space", str("sRGB"));
    image.set("row_bytes", number(double(t.width) * 4));
    Json r = Json::object();
    r.set("image", std::move(image));
    r.set("source", str(source));
    r.set("orientation_applied", Json(true));
    payload = std::move(t.rgba);
    return r;
}

linear_input::Controls controls(const Json& j){
    auto field=[&](const char* key,double max=100.){
        auto& v=j.at(key);
        if(!j.has(key))return 0.;
        if(!v.is_number()||!(std::abs(v.as_double())<=max))throw HostError{"bad_request","Invalid linear input"};
        return v.as_double();
    };
    return {field("exposure",5),field("brightness",50),field("contrast",50),field("highlights"),
            field("shadows"),field("warmth"),field("tint"),field("saturation")};
}
DecodeOptions decode_options(const Json& decode) {
    DecodeOptions options;
    if (decode.is_null()) return options;
    if (!decode.is_object()) throw HostError{"bad_request", "decode must be an object"};
    options.raw_mode = optional_string(decode, "raw_mode", "compatible16");
    if (options.raw_mode != "compatible16" && options.raw_mode != "headroom")
        throw HostError{"bad_request", "decode.raw_mode must be compatible16 or headroom"};
    for (const auto& kv : decode.fields()) {
        if(kv.first=="direct"&&kv.second.is_bool()){options.direct=kv.second.as_bool();continue;}
        if(kv.first=="input"&&kv.second.is_object()){controls(kv.second);options.input=kv.second.dump();continue;}
        if (kv.first == "raw_mode") continue;
        if(kv.first=="lens_correction" && kv.second.is_bool()){
            options.lens_correction=kv.second.as_bool();continue;
        }
        if (kv.first == "composition" && kv.second.is_object()){
            options.composition=kv.second.dump();continue;
        }
        if (kv.first=="perspective"){
            const auto& axes=kv.second;
            if(!axes.at("vertical").is_number()||!axes.at("horizontal").is_number())
                throw HostError{"bad_request","Missing perspective angles"};
            options.vertical=axes.at("vertical").as_double();
            options.horizontal=axes.at("horizontal").as_double();
            if(!(std::abs(options.vertical)<=30 && std::abs(options.horizontal)<=30))
                throw HostError{"bad_request","Perspective outside ±30 degrees"};
            continue;
        }
        if (kv.first == "white_balance") {
            const Json& wb = kv.second;
            const std::string mode = optional_string(wb, "mode", "as_shot");
            if (mode == "as_shot") continue;
            if (mode != "custom") throw HostError{"bad_request", "white_balance.mode must be as_shot or custom"};
            const double t = wb.at("temperature_k").as_double(0);
            if (!(t >= 2000 && t <= 50000)) throw HostError{"bad_request", "white_balance.temperature_k must be 2000..50000"};
            const double tint = wb.at("tint").as_double(0);
            if (!(tint >= -150 && tint <= 150)) throw HostError{"bad_request", "white_balance.tint must be -150..150"};
            options.temperature_k = t;
            options.tint = tint;
        } else if (kv.first == "lens_correction") {
            throw HostError{"bad_request", "decode.lens_correction must be a boolean"};
        } else {
            throw HostError{"unsupported", "decode." + kv.first + " is not supported by this host"};
        }
    }
    return options;
}

#include "develop_cache.hpp"
struct Decoded {
    std::string source_key;
    FloatImage frame;
    Probe probe;
    double decode_ms = 0;
};

#include "ahead.hpp"
void compose(Decoded&,const std::string&);
Decoded decode_frame(const fs::path& path, const DecodeOptions& options, std::vector<uint8_t>* visible=nullptr, bool* pendingRaw=nullptr) {
    std::error_code ec;
    if (!fs::exists(path, ec)) throw HostError{"not_found", "not found: " + path_utf8(path)};
    const auto t0 = Clock::now();
    Decoded d;
    std::string error;
    d.source_key=cache::source(path,options);
    {
        Json h;std::vector<float> pixels;
        if(!visible&&cache::load(d.source_key,h,pixels)){
            const int w=h.at("width").as_int(),height=h.at("height").as_int();
            if(w>0&&height>0&&pixels.size()==uint64_t(w)*height*3&&probe_file(path,d.probe,error)){
                d.frame.width=w;d.frame.height=height;
                d.frame.rgb=std::move(pixels);
                d.decode_ms=cache::lastDecode=ms_since(t0);++cache::decodeHits;shooting_metadata(path,d.probe.metadata);
                return d;
            }
        }
    }
    if (!(pendingRaw && ahead::take(path,options,d.frame,d.probe)) &&
        !decode_linear_prophoto(path, options, d.frame, d.probe, error, visible)) {
        const std::string prefix = kUnsupportedPrefix;
        if (error.rfind(prefix, 0) == 0) throw HostError{"unsupported", error.substr(prefix.size())};
        throw HostError{"decode_failed", error};
    }
    shooting_metadata(path,d.probe.metadata);
    if(options.lens_correction && d.probe.kind==FileKind::Raw && !correct_lens(d.probe.metadata,d.frame))
        throw HostError{"decode_failed","Lens correction failed"};
    if(options.vertical!=0||options.horizontal!=0){
        if(d.probe.kind!=FileKind::Raw) throw HostError{"bad_request","Perspective requires a single RAW file"};
        perspective(d.frame,options.vertical,options.horizontal);
    }
    if(!options.input.empty())controls(parse_json(options.input.c_str())).process(d.frame.rgb);
    if(!options.composition.empty()) compose(d,options.composition);
    Json h=Json::object();
    h.set("width",number(d.frame.width));h.set("height",number(d.frame.height));
    if(!visible&&d.source_key==cache::source(path,options)){
        if(pendingRaw && d.probe.kind==FileKind::Raw && d.frame.rgb.size()>=12u*1024*1024)
            *pendingRaw=true;
        else cache::save(d.source_key,h,d.frame.rgb.data(),d.frame.rgb.size()*4);
    }
    else d.source_key.clear();
    d.decode_ms = cache::lastDecode=ms_since(t0);
    return d;
}

std::map<std::string,std::string> faceCache;
spk_session* engine_open(const FloatImage& frame,const std::string& sourceKey,bool direct, const std::string& delta, Json& opened, double& open_ms,std::string* printSource=nullptr,spk_session* resident=nullptr) {
    const auto t1 = Clock::now();
    spk_image image{frame.rgb.data(), frame.width, frame.height, 3};
    char* reply = nullptr;
    Json settings=Json::object();
    std::string parse_error;
    if (!delta.empty() && !Json::parse(delta, settings, parse_error))
        throw HostError{"bad_request",parse_error};
    settings.set("product_defaults",Json(true));
    spk_session* handle=nullptr;
    if(printSource)*printSource=sourceKey;
#ifdef _WIN32
    std::string evidence;
    if(!direct){
        auto it=faceCache.find(sourceKey);
        if(it!=faceCache.end())evidence=it->second;
        else{
            evidence=faceEvidence(frame);
            if(!evidence.empty()&&!sourceKey.empty()){
                if(faceCache.size()>=128)faceCache.erase(faceCache.begin());
                faceCache.emplace(sourceKey,evidence);
            }
        }
    }

    // A decoded frame can survive a detector update. A print can only be
    // reused if the detector identity and the measured boxes also match.
    // Preserve the empty key that disables caching for untracked inputs.
    if(printSource&&!direct&&!sourceKey.empty())
        *printSource=cache::key(sourceKey+":faces:"+evidence);
    if(!evidence.empty())handle=resident
        ?fm_open_resident(resident,evidence.c_str(),settings.dump().c_str(),&reply)
        :spk_open_with_faces(g.engine,&image,evidence.c_str(),settings.dump().c_str(),&reply);
    else
#endif
    {
        if(!direct&&settings.at("auto_exposure_method").as_string()=="adaptive")
            throw HostError{"meter_unavailable","Adaptive metering requires a working system face detector"};
        handle=resident?fm_open_resident(resident,nullptr,settings.dump().c_str(),&reply)
            :spk_open(g.engine,&image,settings.dump().c_str(),&reply);
    }
    if (!handle) {
        if (reply) spk_string_free(reply);
        throw HostError{"engine_error", std::string("open: ") + spk_last_error(g.engine)};
    }
    opened = take_json(reply);
    open_ms = ms_since(t1);
    return handle;
}

#include "composition.hpp"

Json open_reply(const Session& s, const Decoded& d, const Json& opened, double open_ms,double decode_ms) {
    Json r = Json::object();
    r.set("session", str(s.id));
    r.set("width", number(d.frame.width));
    r.set("height", number(d.frame.height));
    r.set("kind", str(kind_name(d.probe.kind)));
    r.set("metadata", metadata_json(d.probe.metadata));
    r.set("params", opened.at("params"));
    r.set("detected_input", opened.at("detected_input"));
    r.set("output_color_space", str(s.output_space));
    Json timings = Json::object();
    timings.set("decode", number(decode_ms));
    timings.set("open", number(open_ms));
    r.set("timings_ms", std::move(timings));
    return r;
}

// Solve against the actual camera decoder, never against the graded print.
Json m_input_balance(const Request& q){
    auto s=find_session(q.params);
    auto options=s->decode;
    options.input.clear();
    const auto path=utf8_path(s->path);
    auto ext=path_utf8(path.extension());
    std::transform(ext.begin(),ext.end(),ext.begin(),[](unsigned char ch){return char(std::tolower(ch));});
    std::vector<uint8_t> visible;
    const bool alpha=options.composition.empty()&&(ext==".png"||ext==".tif"||ext==".tiff");
    auto image=decode_frame(path,options,alpha?&visible:nullptr).frame;
    const auto valid=[&](int x,int y){return visible.empty()||visible[size_t(y)*image.width+x];};
    const int w=image.width,h=image.height;
    auto pixel=[&](int x,int y){return linear_input::p3(&image.rgb[3*(size_t(y)*w+x)]);};
    double t=0,g=0;
    if(q.params.at("automatic").as_bool()){
        std::vector<double> ts,gs;
        const double scale=std::min(1.,160./std::max(w,h));
        int nx=std::max(1,int(w*scale)),ny=std::max(1,int(h*scale));
        for(int j=0;j<ny;j++)for(int i=0;i<nx;i++){
            if(valid(i*w/nx,j*h/ny)&&linear_input::estimate(pixel(i*w/nx,j*h/ny),true,t,g)){ts.push_back(t);gs.push_back(g);}
        }
        if(ts.size()<size_t(std::max(1,nx*ny/100)))throw HostError{"bad_request","No neutral samples"};
        std::sort(ts.begin(),ts.end());std::sort(gs.begin(),gs.end());t=ts[ts.size()/2];g=gs[gs.size()/2];
    }else{
        double x=q.params.at("x").as_double(-1),y=q.params.at("y").as_double(-1);
        if(!(x>=0&&x<=1&&y>=0&&y<=1))throw HostError{"bad_request","Point outside image"};
        int cx=int(x*(w-1)),cy=int(y*(h-1)),n=0;
        linear_input::RGB c{};
        for(int j=std::max(0,cy-4);j<std::min(h,cy+4);j++)for(int i=std::max(0,cx-4);i<std::min(w,cx+4);i++){
            if(!valid(i,j))continue;
            auto v=pixel(i,j);for(int k=0;k<3;k++)c[k]+=v[k];++n;
        }
        if(!n)throw HostError{"bad_request","No visible samples"};
        for(auto& v:c)v/=n;
        if(!linear_input::estimate(c,false,t,g))throw HostError{"bad_request","Choose an unclipped neutral patch"};
    }
    Json r=Json::object();r.set("warmth",number(t));r.set("tint",number(g));return r;
}
Json m_neutral(const Request& q){
    auto s=find_session(q.params);
    double x=q.params.at("x").as_double(-1), y=q.params.at("y").as_double(-1);
    if(!(x>=0&&x<=1&&y>=0&&y<=1))throw HostError{"bad_request","Point outside frame"};
    auto sample=[&](double t,double tint){
        auto options=s->decode;
        options.temperature_k=t; options.tint=tint;
        const auto path=utf8_path(s->path);
    auto ext=path_utf8(path.extension());
    std::transform(ext.begin(),ext.end(),ext.begin(),[](unsigned char ch){return char(std::tolower(ch));});
    std::vector<uint8_t> visible;
    const bool alpha=options.composition.empty()&&(ext==".png"||ext==".tif"||ext==".tiff");
    auto image=decode_frame(path,options,alpha?&visible:nullptr).frame;
    const auto valid=[&](int x,int y){return visible.empty()||visible[size_t(y)*image.width+x];};
        int cx=int(x*(image.width-1)), cy=int(y*(image.height-1));
        double rgb[3]={};
        for(int j=std::max(0,cy-2);j<=std::min(int(image.height)-1,cy+2);j++)
            for(int i=std::max(0,cx-2);i<=std::min(int(image.width)-1,cx+2);i++)
                for(int k=0;k<3;k++)rgb[k]+=image.rgb[3*(size_t(j)*image.width+i)+k];
        if(*std::min_element(rgb,rgb+3)<1e-5)throw HostError{"bad_request","Sample is too dark"};
        return std::array<double,2>{std::log(rgb[0]/rgb[1]),std::log(rgb[2]/rgb[1])};
    };
    double t=s->decode.temperature_k.value_or(s->metadata.as_shot_temperature_k.value_or(5500));
    double tint=s->decode.tint.value_or(s->metadata.as_shot_tint.value_or(0));
    t=std::clamp(t,2000.,50000.);tint=std::clamp(tint,-150.,150.);
    for(int step=0;step<4;step++){
        auto p=sample(t,tint);
        if(std::hypot(p[0],p[1])<.002)break;
        const double dt=t>48000?-500:100, dg=tint>145?-3:3;
        auto a=sample(t+dt,tint),b=sample(t,tint+dg);
        for(int i=0;i<2;i++){a[i]-=p[i];b[i]-=p[i];}
        double det=a[0]*b[1]-a[1]*b[0];
        if(std::abs(det)<1e-10)throw HostError{"bad_request","Choose an unclipped neutral patch"};
        t=std::clamp(t+dt*(b[0]*p[1]-b[1]*p[0])/det,2000.,50000.);
        tint=std::clamp(tint+dg*(a[1]*p[0]-a[0]*p[1])/det,-150.,150.);
    }
    Json reply=Json::object();reply.set("temperature_k",number(std::round(t)));reply.set("tint",number(tint));return reply;
}

// The render worker owns this small MRU. Cache immutable linear data only,
// never exposure decisions, live sessions or a composite. A source revision
// and a valid disk entry are required, even for a RAM hit.
namespace recent {
uint64_t sharedUploads=0,reclaimed=0,avoidedBytes=0;
bool releaseWhenIdle=false;
void releaseIdle(){
    if(releaseWhenIdle && g.sessions.empty()){
        reclaimed+=fm_release_idle(g.engine);
        releaseWhenIdle=false;
    }
}
struct Item {
    std::shared_ptr<const Decoded> input;
    fs::path file;
    std::shared_ptr<std::string> stamp;
};
std::deque<Item> frames;
uint64_t hits=0;
uint64_t bytes(){
    uint64_t n=0;
    for(auto& i:frames)n+=i.input->frame.rgb.capacity()*sizeof(float);
    return n;
}
void trim(){
    const auto budget=std::min<uint64_t>(cache::cap,896ULL<<20);
    while(!frames.empty()&&(frames.size()>2||bytes()>budget||
          !cache::fits(512ULL<<20)||winlab::usage().available<cache::reserve+(1536ULL<<20)))
        frames.pop_back();
}
std::shared_ptr<const Decoded> open(const fs::path& path,const DecodeOptions& options){
    cache::finishWrite();
    trim();
    if(!cache::cap||!options.composition.empty())
        return std::make_shared<Decoded>(decode_frame(path,options));
    const auto start=Clock::now();
    const auto key=cache::source(path,options);
    const auto file=cache::currentRoot()/(key+".fmc");
    if(!key.empty()){
        for(auto it=frames.begin();it!=frames.end();++it){
            if(it->input->source_key!=key)continue;
            Item item=std::move(*it);
            frames.erase(it);
            if(item.file!=file||item.stamp->empty()||cache::identity(file)!=*item.stamp)break;
            ++hits;
            ++cache::decodeHits;
            frames.push_front(std::move(item));
            cache::lastDecode=ms_since(start);
            return frames.front().input;
        }
    }
    // Make space before decoding, not after allocating a third large frame.
    if(frames.size()>=2)frames.pop_back();
    bool writeRaw=false;
    auto decoded=std::make_shared<Decoded>(decode_frame(path,options,nullptr,&writeRaw));
    if(!key.empty()&&decoded->source_key==key){
        auto stamp=std::make_shared<std::string>();
        if(writeRaw){
            Json h=Json::object();
            h.set("width",number(decoded->frame.width));
            h.set("height",number(decoded->frame.height));
            cache::save(key,h,decoded->frame.rgb.data(),decoded->frame.rgb.size()*sizeof(float),
                        nullptr,decoded,stamp);
        }else *stamp=cache::identity(file);
        // While pending only the writer accesses the stamp. The next open
        // joins it before inspecting the file identity, even after eviction.
        if(writeRaw||!stamp->empty()){
            frames.push_front({decoded,file,std::move(stamp)});
            trim();
        }
    }
    return decoded;
}
}

Json m_open(const Request& q) {
    need_engine();
    const fs::path path = utf8_path(require_string(q.params, "path"));
    const DecodeOptions options = decode_options(q.params.at("decode"));
    const auto start=Clock::now();
    const bool speculative=q.params.at("card_only").as_bool();
    std::shared_ptr<const Decoded> input;
    if(speculative){
        input=ahead::borrow(path,options);
        if(!input)throw HostError{"not_ready","Speculative input no longer available"};
    } else if(q.params.at("card").as_bool()&&cache::cap&&options.composition.empty()){
        // The editor may still be writing its first decode. Only borrow the
        // live source after checking its full key. Never read a pending stamp.
        const auto key=cache::source(path,options);
        for(auto& item:recent::frames){
            if(key.empty()||key!=cache::writing||key!=item.input->source_key)continue;
            for(const auto& kv:g.sessions){
                if(kv.second->input.lock().get()==item.input.get()){input=item.input;break;}
            }
            break;
        }
    }
    if(speculative)log_line(1,"card prefetch: resident input");
    if(!input)input=recent::open(path,options);
    const auto& d=*input;
    const double decode_ms=ms_since(start);
    std::string delta;
    const Json& params = q.params.at("params");
    if (params.is_object()) delta = params.dump();
    Json opened;
    double open_ms = 0;
    std::string printSource;
    spk_session* resident=nullptr;
    for(const auto& entry:g.sessions){
        if(entry.second->input.lock().get()==input.get()){
            resident=entry.second->handle;
            break;
        }
    }
    spk_session* handle = engine_open(d.frame,d.source_key,options.direct, delta, opened, open_ms,&printSource,resident);
    if(resident)++recent::sharedUploads;

    auto s = std::make_shared<Session>();
    s->input=input;
    s->handle = handle;
    s->path = path_utf8(path);
    s->width = d.frame.width;
    s->height = d.frame.height;
    s->decode = options;
    s->source_key=std::move(printSource);s->cached_geometry=Json();
    s->metadata = d.probe.metadata;
    s->output_space = output_space_of(opened.at("params"));
    {
        std::lock_guard<std::mutex> lock(g.sessions_mutex);
        s->id = "s" + std::to_string(g.next_session++);
        g.sessions[s->id] = s;
    }
    log_line(1, "open " + s->id + " " + s->path + " " + std::to_string(d.frame.width) + "x" +
                    std::to_string(d.frame.height) + " decode " + std::to_string(int(decode_ms)) + " ms, open " +
                    std::to_string(int(open_ms)) + " ms");
    return open_reply(*s, d, opened, open_ms,decode_ms);
}

// R2: decode the session's file again with other decode settings, keeping its
// id and its params. The engine session is replaced (a new source means a new
// negative); on any failure the old one is untouched.
Json m_redecode(const Request& q) {
    auto s = find_session(q.params);
    const DecodeOptions options = decode_options(q.params.at("decode"));
    Decoded d = decode_frame(utf8_path(s->path), options);
    char* current = nullptr;
    const spk_status st = spk_get_params(s->handle, &current);
    if (st != SPK_OK) engine_fail(st, "get_params");
    Json params = take_json(current);
    Json opened;
    double open_ms = 0;
    std::string printSource;
    spk_session* handle = engine_open(d.frame,d.source_key,options.direct, params.dump(), opened, open_ms,&printSource);
    spk_session* old = nullptr;
    {
        std::lock_guard<std::mutex> lock(g.sessions_mutex);
        old = s->handle;
        s->input.reset();
        s->handle = handle;
    }
    spk_session_release(old);
    s->width = d.frame.width;
    s->height = d.frame.height;
    s->decode = options;
    s->source_key=std::move(printSource);s->cached_geometry=Json();
    s->metadata = d.probe.metadata;
    s->output_space = output_space_of(opened.at("params"));
    return open_reply(*s, d, opened, open_ms,d.decode_ms);
}

Json m_close(const Request& q) {
    std::shared_ptr<Session> s;
    {
        std::lock_guard<std::mutex> lock(g.sessions_mutex);
        const std::string id = q.params.at("session").as_string();
        auto it = g.sessions.find(id);
        if (it == g.sessions.end()) throw HostError{"not_found", "no session '" + id + "'"};
        s = it->second;
        g.sessions.erase(it);
    }
    {
        std::lock_guard<std::mutex> lock(g.cancel_mutex);
        std::erase_if(g.cancelled,[&](const auto& item){return item.first==s->id;});
    }
    cache::finishWrite();
    spk_session_release(s->handle);
    s->handle = nullptr;
    recent::releaseIdle();
    return Json::object();
}

Json m_set_params(const Request& q) {
    auto s = find_session(q.params);
    const Json& delta = q.params.at("delta");
    if (!delta.is_object()) throw HostError{"bad_request", "delta must be an object"};
    char* reply = nullptr;
    const spk_status st = spk_set_params(s->handle, delta.dump().c_str(), &reply);
    if (st != SPK_OK) { if (reply) spk_string_free(reply); engine_fail(st, "set_params"); }
    Json out = take_json(reply);
    s->output_space = output_space_of(out.at("params"));
    Json r = Json::object();
    r.set("params", out.at("params"));
    if (out.has("invalidated")) r.set("invalidated", out.at("invalidated"));
    return r;
}

Json m_get_params(const Request& q) {
    auto s = find_session(q.params);
    char* reply = nullptr;
    const spk_status st = spk_get_params(s->handle, &reply);
    if (st != SPK_OK) engine_fail(st, "get_params");
    Json r = Json::object();
    r.set("params", take_json(reply));
    return r;
}

Json m_solve(const Request& q) {
    auto s = find_session(q.params);
    const std::string target = optional_string(q.params, "target", "both");
    char* reply = nullptr;
    const spk_status st = spk_solve(s->handle, target.c_str(), &reply);
    if (st != SPK_OK) engine_fail(st, "solve");
    return take_json(reply);
}

std::string tier_of(const Json& params, const char* fallback) {
    const std::string tier = optional_string(params, "tier", fallback);
    if (tier != "live" && tier != "preview" && tier != "full") throw HostError{"bad_request", "tier must be live, preview or full"};
    return tier;
}

constexpr const char* di_names[]={"FrameMatter DI view, Cineon to ProPhoto RGB.cube","FrameMatter DI view, Cineon to Rec709.cube"};
// Build 6 DI view. Ordinary pictures must never touch this table.
const std::vector<float>& di_table() {
    static const auto table=[] {
        std::vector<uint8_t> data;
        std::string error;
        if(!read_file(g.resources/"DI"/di_names[0],data,error))
            throw HostError{"io_error",error};
        std::istringstream rows(std::string(data.begin(),data.end()));
        rows.imbue(std::locale::classic());
        std::string line;
        bool size_ok=false;
        while(std::getline(rows,line)){
            if(line.find("LUT_3D_SIZE 65")==0)size_ok=true;
            if(line.find("DOMAIN_MAX")==0)break;
        }
        std::vector<float> lut(65*65*65*3);
        if(!size_ok)throw HostError{"io_error","Invalid DI view size"};
        for(float& v:lut)
            if(!(rows>>v)||!std::isfinite(v))throw HostError{"io_error","Invalid DI view data"};
        rows>>std::ws;
        if(!rows.eof())throw HostError{"io_error","Unexpected DI view data"};
        return lut;
    }();
    return table;
}

// Rendered textures are owned by the engine. Decode into separate storage
// before display conversion and post adjustments. Never modify the negative.
struct ViewedFrame {
    spk_result image;
    std::vector<uint16_t> buffer;
    std::string space;
    ViewedFrame(const spk_result& raw,const std::string& source,bool cineon)
        :image(raw),space(source) {
        if(!cineon)return;
        const auto& lut=di_table();
        const size_t stride=raw.row_stride_px?raw.row_stride_px:raw.width;
        buffer.resize(size_t(raw.width)*raw.height*4);
        for(uint32_t y=0;y<raw.height;y++){
            const uint16_t* src=raw.rgba16+size_t(y)*stride*4;
            uint16_t* dst=buffer.data()+size_t(y)*raw.width*4;
            for(uint32_t x=0;x<raw.width;x++,src+=4,dst+=4){
                const auto rgb=cineon_view(src,lut);
                for(int c=0;c<3;c++)dst[c]=uint16_t(std::clamp(rgb[c],0.f,1.f)*65535.f+.5f);
                dst[3]=src[3];
            }
        }
        image.rgba16=buffer.data();
        image.row_stride_px=raw.width;
        space="ProPhoto RGB";
    }
};

Json m_render(const Request& q, std::vector<uint8_t>& payload) {
    auto s = find_session(q.params);
    const std::string tier = tier_of(q.params, "preview");
    const std::string progress_id = optional_string(q.params, "progress_id");
    Running running(s->id, progress_id);
    // Film bypass uses the same decoded source and output transform at every tier.
    // Never substitute an embedded camera JPEG for the full-resolution export.
    if (q.params.at("no_film").as_bool(false)) {
        const auto input=recent::open(utf8_path(s->path),s->decode);
        const auto& frame=input->frame;
        if (frame.width != s->width || frame.height != s->height)
            throw HostError{"bad_request", "Image dimensions changed; reopen the file"};
        std::vector<uint16_t> pixels;
        transform("ProPhoto RGB", "ProPhoto RGB").encode_rgba16(frame.rgb, pixels);
        spk_result original{};
        original.width = frame.width;
        original.height = frame.height;
        original.rgba16 = pixels.data();
        Json image;
        package_pixels(original, "ProPhoto RGB", q.params, image, payload);
        Json reply = Json::object();
        reply.set("image", std::move(image));
        reply.set("tier", str(tier));
        reply.set("reprinted", Json(false));
        return reply;
    }
    std::string cacheKey,printStamp;
    // Optional fast path only for editor RGBA8. A match requires a
    // successfully read and verified entry for the *current* source and
    // exact print parameters. Old clients, proofs and exports receive bytes.
    const bool displayFrame=tier=="full" && optional_string(q.params,"format","rgba8")=="rgba8" &&
        q.params.at("retain_print").as_bool();
    auto mayRetain=[&]{
        return displayFrame && printStamp.size()==64 &&
            winlab::usage().available>cache::reserve+(2048ULL<<20) && cache::fits(320ULL<<20);
    };
    s->cached_geometry=Json();
    if(q.params.at("cache").as_bool()&&cache::cap&&!s->source_key.empty()){
        auto params=m_get_params(q);
        cacheKey=cache::key((q.params.at("picture_mask").as_bool()?"print.mask.v7:":"print.v6:")+s->source_key+":"+params.dump()+":"+tier+":"+q.params.at("format").dump()+":"+q.params.at("display").dump());
        Json hit;
        if(cache::load(cacheKey,hit,payload,&printStamp)){
            const auto& im=hit.at("image");
            if(im.at("height").as_int()>0&&size_t(im.at("row_bytes").as_int())*im.at("height").as_int()==payload.size()){
                s->cached_geometry=hit.at("geometry");
                running.checkpoint();
                ++cache::printHits;
                hit.set("cache_hit",Json(true));hit.set("negative_was_cached",Json(false));
                hit.set("reprinted",Json(false));hit.set("engine_progress_id",str(""));
                hit.set("timings_ms",Json::object());
                if(mayRetain()){
                    hit.set("print_stamp",str(printStamp));
                    if(q.params.at("retained_stamp").as_string()==printStamp) {
                        hit.set("same_print",Json(true));
                        recent::avoidedBytes+=payload.size();
                        payload.clear();
                    }
                }
                return hit;
            }
            payload.clear();
        }
    }
    running.checkpoint();
    const bool want_reprint = q.params.at("reprint").as_bool(false);
    progress_event(*s, progress_id, 0.0, "render");
    const auto t0 = Clock::now();
    Result result;
    bool reprinted = false;
    spk_status st = SPK_ERR_USER;
    if (want_reprint) {
        st = spk_reprint(s->handle, tier.c_str(), &result.r);
        reprinted = st == SPK_OK;
        if (st == SPK_ERR_CANCELLED) engine_fail(st, "reprint");
    }
    if (!reprinted) {
        result.r = spk_result{};
        st = spk_render(s->handle, tier.c_str(), &result.r);
        if (st != SPK_OK) engine_fail(st, "render");
    }
    running.checkpoint();
    const double render_ms = ms_since(t0);
    progress_event(*s, progress_id, 0.9, "transform");
    const auto t1 = Clock::now();
    Json image;
    const bool cineon=spk_session_outputs_cineon(s->handle)!=0;
    const ViewedFrame frame(result.r,s->output_space,cineon);
    package_pixels(frame.image,frame.space,q.params,image,payload);
    image.set("cineon_view",Json(cineon));
    // Only the WebGL view requests a coverage channel. Exports stay opaque.
    if (q.params.at("picture_mask").as_bool() && optional_string(q.params,"format","rgba8")=="rgba8") {
        const uint32_t w=result.r.width, h=result.r.height;
        const double scale=std::min(1.0,1024.0/std::max(w,h));
        const uint32_t mw=std::max(1u,uint32_t(w*scale)), mh=std::max(1u,uint32_t(h*scale));
        std::vector<uint8_t> mask(size_t(mw)*mh);
        if (spk_overscan_picture_mask(s->handle,mask.data(),mw,mh)!=SPK_OK)
            throw HostError{"engine_error","Cannot determine exposure preview area"};
        for(uint32_t y=0;y<h;y++) for(uint32_t x=0;x<w;x++)
            payload[4*(size_t(y)*w+x)+3]=mask[size_t(y*mh/h)*mw+x*mw/w];
    }
    Json r = Json::object();
    r.set("image", std::move(image));
    r.set("tier", str(tier));
    r.set("reprinted", Json(reprinted));
    r.set("negative_was_cached", Json(result.r.negative_was_cached != 0));
    r.set("engine_progress_id", str(result.r.progress_id));
    Json timings = Json::object();
    timings.set("engine", number(result.r.elapsed_ms));
    timings.set("render", number(render_ms));
    timings.set("transform", number(ms_since(t1)));
    r.set("timings_ms", std::move(timings));
    running.checkpoint();
    cache::lastRender=render_ms;
    if(!cacheKey.empty()){
        char* geometry=nullptr;
        if(spk_overscan_geometry(s->handle,&geometry)==SPK_OK)r.set("geometry",take_json(geometry));
        cache::save(cacheKey,r,payload.data(),payload.size(),&printStamp);
        if(mayRetain())r.set("print_stamp",str(printStamp));
        running.checkpoint();
    }
    progress_event(*s, progress_id, 1.0, "done");
    return r;
}

Json m_scene_latitude(const Request& q) {
    auto s = find_session(q.params);
    const Json& request = q.params.at("request");
    const std::string text = request.is_object() ? request.dump() : std::string();
    char* reply = nullptr;
    const spk_status st = spk_scene_latitude(s->handle, text.empty() ? nullptr : text.c_str(), &reply);
    if (st != SPK_OK) engine_fail(st, "scene_latitude");
    return take_json(reply);
}

Json m_overscan_geometry(const Request& q) {
    auto s = find_session(q.params);
    char* reply = nullptr;
    if(s->cached_geometry.is_object())return s->cached_geometry;
    const spk_status st = spk_overscan_geometry(s->handle, &reply);
    if (st != SPK_OK) engine_fail(st, "overscan_geometry");
    return take_json(reply);
}

std::string lut_output_space(const std::string& stock) {
    Json catalog = parse_json(spk_print_lut_catalog(g.engine));
    const Json& entry = catalog.at(stock);
    if (!entry.is_object()) throw HostError{"not_found", "no print LUT for '" + stock + "'"};
    const std::string space = entry.at("output_color_space").as_string();
    return space.empty() ? "Display P3" : space;
}

Json m_preview_stock_lut(const Request& q, std::vector<uint8_t>& payload) {
    auto s = find_session(q.params);
    const std::string stock = require_string(q.params, "print_stock");
    const std::string tier = tier_of(q.params, "preview");
    const std::string space = lut_output_space(stock);
    Result result;
    char* reply = nullptr;
    const spk_status st = spk_preview_stock_lut(s->handle, stock.c_str(), tier.c_str(), &result.r, &reply);
    if (st != SPK_OK) { if (reply) spk_string_free(reply); engine_fail(st, "preview_stock_lut"); }
    Json info = take_json(reply);
    Json image;
    package_pixels(result.r, space, q.params, image, payload);
    Json r = Json::object();
    r.set("image", std::move(image));
    r.set("lut", std::move(info));
    return r;
}

Json m_progress(const Request& q) {
    auto s = find_session(q.params);
    const std::string id = optional_string(q.params, "engine_progress_id");
    char* reply = nullptr;
    const spk_status st = spk_progress(s->handle, id.empty() ? nullptr : id.c_str(), &reply);
    if (st != SPK_OK) engine_fail(st, "progress");
    return take_json(reply);
}

// --- export ---------------------------------------------------------------------

struct Encoded {
    std::vector<uint8_t> bytes;
};

// Linear target RGB -> file bytes in `format`.
void encode_file(const OutputTransform& t, std::vector<float>& lin, uint32_t w, uint32_t h,
                 const std::string& format, int quality, const std::vector<uint8_t>& icc, std::vector<uint8_t>& out,
                 const Exif* exif) {
    std::string error;
    if (format == "tiff16") {
        std::vector<uint16_t> rgba;
        t.encode_rgba16(lin, rgba);
        std::vector<uint16_t> rgb(size_t(w) * h * 3);
        for (size_t p = 0; p < size_t(w) * h; ++p) for (int c = 0; c < 3; ++c) rgb[p * 3 + c] = rgba[p * 4 + c];
        if (!encode_tiff(rgb.data(), w, h, 16, icc, out, error, exif)) throw HostError{"io_error", error};
        return;
    }
    std::vector<uint8_t> rgba;
    t.encode_rgba8(lin, rgba);
    std::vector<uint8_t> rgb(size_t(w) * h * 3);
    for (size_t p = 0; p < size_t(w) * h; ++p) for (int c = 0; c < 3; ++c) rgb[p * 3 + c] = rgba[p * 4 + c];
    bool ok = false;
    if (format == "tiff8") ok = encode_tiff(rgb.data(), w, h, 8, icc, out, error, exif);
    else if (format == "png") ok = encode_png8(rgb.data(), w, h, icc, out, error, exif);
    else if (format == "jpeg") ok = encode_jpeg(rgb.data(), w, h, quality, icc, out, error, exif);
    else throw HostError{"bad_request", "format must be tiff16, tiff8, jpeg or png"};
    if (!ok) throw HostError{"io_error", error};
}

void check_format(const std::string& format) {
    if (format != "tiff16" && format != "tiff8" && format != "jpeg" && format != "png")
        throw HostError{"bad_request", "format must be tiff16, tiff8, jpeg or png"};
}

void shrink_to(std::vector<float>& lin, uint32_t& w, uint32_t& h, uint32_t long_edge) {
    const uint32_t l = std::max(w, h);
    if (!long_edge || l <= long_edge) return;
    const double scale = double(long_edge) / l;
    const uint32_t dw = std::max(1u, uint32_t(std::lround(w * scale)));
    const uint32_t dh = std::max(1u, uint32_t(std::lround(h * scale)));
    std::vector<float> out;
    resize_area(lin.data(), w, h, 3, dw, dh, out);
    lin.swap(out);
    w = dw; h = dh;
}

Json written(const fs::path& path, uint32_t w, uint32_t h, size_t bytes, const std::string& space) {
    Json r = Json::object();
    r.set("path", str(path_utf8(path)));
    r.set("width", number(w));
    r.set("height", number(h));
    r.set("bytes", number(double(bytes)));
    if (!space.empty()) r.set("color_space", str(space));
    return r;
}

// Protect every live input at the writer boundary, including secondary exposures
// and filesystem aliases not visible to the UI's lexical path check.
void protect_sources(const fs::path& destination) {
    std::error_code ec;
    const bool present=fs::exists(destination,ec);
    if(ec)throw HostError{"io_error","Cannot verify output path"};
    auto check=[&](const std::string& file) {
        if(file.empty())return;
        const auto source=utf8_path(file);
        if(source.lexically_normal()==destination.lexically_normal()||
           (present&&fs::equivalent(destination,source,ec)))
            throw HostError{"io_error","Cannot replace source photo"};
        if(ec&&ec!=std::errc::no_such_file_or_directory)
            throw HostError{"io_error","Cannot verify source identity"};
        ec.clear();
    };
    // Session mutations are serialized by the host worker.
    for(const auto& entry:g.sessions){
        const auto& session=*entry.second;
        check(session.path);
        if(session.decode.composition.empty())continue;
        const auto c=parse_json(session.decode.composition.c_str());
        for(auto* frame:{&c.at("pair").at("left"),&c.at("pair").at("right"),&c.at("overlay")})
            if(frame->is_object())check(optional_string(*frame,"path"));
    }
}
Json m_export_image(const Request& q) {
    auto s = find_session(q.params);
    const fs::path path = utf8_path(require_string(q.params, "path"));
    protect_sources(path);
    const std::string format = optional_string(q.params, "format", "tiff16");
    check_format(format);
    const std::string space = engine_space_name(optional_string(q.params, "color_space", "sRGB"));
    if (space.empty()) throw HostError{"bad_request", "color_space must be sRGB, display-p3 or prophoto"};
    const int quality = q.params.at("quality").as_int(92);
    const uint32_t long_edge = uint32_t(std::max(0, q.params.at("long_edge").as_int(0)));
    const bool overwrite = q.params.at("overwrite").as_bool(false);
    std::error_code ec;
    if (!overwrite && fs::exists(path, ec)) throw HostError{"io_error", "destination exists: " + path_utf8(path)};
    const std::string progress_id = optional_string(q.params, "progress_id");
    Running running(s->id, progress_id);
    progress_event(*s, progress_id, 0.0, "render");
    Result result;
    const spk_status st = spk_render(s->handle, "full", &result.r);
    if (st != SPK_OK) engine_fail(st, "render full");
    progress_event(*s, progress_id, 0.7, "encode");
    const ViewedFrame frame(result.r,s->output_space,spk_session_outputs_cineon(s->handle)!=0);
    const OutputTransform& t = transform(frame.space,space);
    std::vector<float> lin;
    uint32_t w = frame.image.width, h = frame.image.height;
    t.to_linear(frame.image.rgba16,w,h,frame.image.row_stride_px?frame.image.row_stride_px:w,lin);
    shrink_to(lin, w, h, long_edge);
    std::vector<uint8_t> icc, bytes;
    std::string error;
    if (!icc_for(space, g.resources, icc, error)) throw HostError{"io_error", error};
    const Exif exif = exif_of(s->metadata);
    encode_file(t, lin, w, h, format, quality, icc, bytes, (q.params.at("privacy").as_int(7)&3)==3?&exif:nullptr);
    spkhost::export_metadata(utf8_path(s->path),bytes,w,h,q.params.at("privacy").as_int(7));
    if (!write_file_atomic(path, bytes, overwrite, error)) throw HostError{"io_error", error};
    progress_event(*s, progress_id, 1.0, "done");
    return written(path, w, h, bytes.size(), space);
}

// R1: the app renders, applies geometry and Layer 2, and hands the host the
// finished pixels (rgba16 LE, top row first, encoded in `color_space`).
Json m_write_image(const Request& q,std::vector<uint8_t>* proof=nullptr) {
    const fs::path path = proof?fs::path{}:utf8_path(require_string(q.params, "path"));
    if(!proof)protect_sources(path);
    const std::string format = optional_string(q.params, "format", "tiff16");
    check_format(format);
    const auto wire=require_string(q.params,"color_space");
    const bool custom=wire.starts_with("icc:");
    const std::string space=custom?wire:engine_space_name(wire);
    if(space.empty())throw HostError{"bad_request","Unknown export profile"};
    const int w = q.params.at("width").as_int(0), h = q.params.at("height").as_int(0);
    if (w <= 0 || h <= 0) throw HostError{"bad_request", "width and height are required"};
    if (q.payload.size() != size_t(w) * size_t(h) * 8)
        throw HostError{"bad_request", "payload must be width*height*8 bytes of rgba16"};
    const bool overwrite = q.params.at("overwrite").as_bool(false);
    const int quality = q.params.at("quality").as_int(92);
    std::vector<uint8_t> icc, bytes;
    std::string error;
    if(custom){
        icc=winlab::profile(wire.substr(4));
        if(icc.empty())throw HostError{"io_error","The selected RGB profile is missing or invalid"};
    }else if (!icc_for(space, g.resources, icc, error)) throw HostError{"io_error", error};
    // R1: the shooting data of the photograph the pixels came from.
    std::optional<Exif> exif;
    const std::string source = proof?"":optional_string(q.params, "source_path");
    if (!source.empty()) {
        std::error_code ec;
        if(fs::equivalent(path,utf8_path(source),ec))throw HostError{"io_error","Cannot replace source photo"};
        Probe probe;
        std::string why;
        if (probe_file(utf8_path(source), probe, why)) exif = exif_of(probe.metadata);
        else log_line(1, "write_image: no EXIF from " + source + ": " + why);
    }
    const Exif* ex = exif && (q.params.at("privacy").as_int(7)&3)==3 ? &*exif : nullptr;
    const size_t pixels = size_t(w) * h;
    std::vector<uint16_t> converted;
    if(custom){
        if(!q.params.at("working_prophoto").as_bool())throw HostError{"bad_request","Expected ProPhoto input"};
        std::vector<uint8_t> sourceICC;
        converted.resize(pixels*4);
        std::memcpy(converted.data(),q.payload.data(),pixels*8);
        if(!icc_for("ProPhoto RGB",g.resources,sourceICC,error)||!winlab::convert(sourceICC,icc,converted))
            throw HostError{"io_error","Windows ICC conversion failed"};
    }else if(q.params.at("working_prophoto").as_bool(false) && space!="ProPhoto RGB"){
        // Apply the engine's complete output transform after grading, in strips.
        const auto& t=transform("ProPhoto RGB",space);
        converted.reserve(pixels*4);
        for(int y=0;y<h;y+=128){
            const int rows=std::min(h-y,128);
            std::vector<uint16_t> src(size_t(w)*rows*4),dst;
            std::memcpy(src.data(),q.payload.data()+size_t(y)*w*8,src.size()*2);
            std::vector<float> linear;
            t.to_linear(src.data(),w,rows,w,linear);
            t.encode_rgba16(linear,dst);
            converted.insert(converted.end(),dst.begin(),dst.end());
        }
    }
    auto sample = [&](size_t i) { if(!converted.empty())return converted[i]; return uint16_t(q.payload[2 * i] | (q.payload[2 * i + 1] << 8)); };
    if(proof){
        const bool actual=q.params.at("actual_size").as_bool(false);
        const double k=actual?1.:std::min(1.,1400./std::max(w,h));
        std::unique_ptr<stbi_uc,void(*)(void*)> decoded(nullptr,stbi_image_free);
        if(format=="jpeg"&&q.params.at("compression").as_bool(false)){
            std::vector<uint8_t> rgb(pixels*3);
            for(size_t i=0;i<pixels;i++)for(int c=0;c<3;c++)
                rgb[3*i+c]=uint8_t((sample(4*i+c)+128)/257);
            if(!encode_jpeg(rgb.data(),w,h,quality,icc,bytes,error,nullptr))
                throw HostError{"io_error",error};
            int dw=0,dh=0,channels=0;
            decoded.reset(stbi_load_from_memory(bytes.data(),int(bytes.size()),&dw,&dh,&channels,3));
            if(!decoded||dw!=w||dh!=h)throw HostError{"io_error","JPEG proof decode failed"};
        }
        const unsigned pw=std::max(1u,unsigned(w*k+.5)),ph=std::max(1u,unsigned(h*k+.5));
        size_t clipped=0;
        const bool eight=format!="tiff16";
        auto code=[&](size_t i){
            if(decoded)return uint16_t(257u*decoded.get()[(i/4)*3+i%4]);
            uint16_t v=sample(i);return eight?uint16_t(((v+128)/257)*257):v;};
        for(size_t i=0;i<pixels;++i){
            for(int c=0;c<3;++c){
                auto v=code(i*4+c);
                if(v==0||v==65535){++clipped;break;}
            }
        }
        std::vector<uint8_t> srgb;
        if(custom&&!icc_for("sRGB",g.resources,srgb,error))throw HostError{"io_error",error};
        const auto& screen=transform(custom?"sRGB":space,"sRGB");
        proof->clear();
        proof->reserve(size_t(pw)*ph*4);
        for(unsigned y0=0;y0<ph;y0+=256){
            const unsigned rows=std::min(256u,ph-y0);
            std::vector<uint16_t> small(size_t(pw)*rows*4,65535);
            for(unsigned y=0;y<rows;++y)for(unsigned x=0;x<pw;++x){
                size_t i=(size_t(y+y0)*h/ph*w+size_t(x)*w/pw)*4;
                for(int c=0;c<3;c++)small[(size_t(y)*pw+x)*4+c]=code(i+c);
            }
            if(custom&&!winlab::convert(icc,srgb,small))throw HostError{"io_error","Windows proof conversion failed"};
            std::vector<float> linear;
            std::vector<uint8_t> stripe;
            screen.to_linear(small.data(),pw,rows,pw,linear);
            screen.encode_rgba8(linear,stripe);
            proof->insert(proof->end(),stripe.begin(),stripe.end());
        }
        Json reply=Json::object();
        reply.set("width",number(pw));reply.set("height",number(ph));
        reply.set("clipped",number(double(clipped)/pixels));
        return reply;
    }
    bool ok;
    if (format == "tiff16") {
        std::vector<uint16_t> rgb(pixels * 3);
        for (size_t p = 0; p < pixels; ++p) for (int c = 0; c < 3; ++c) rgb[p * 3 + c] = sample(p * 4 + c);
        ok = encode_tiff(rgb.data(), uint32_t(w), uint32_t(h), 16, icc, bytes, error, ex,q.params.at("lzw").as_bool(),q.params.at("preview_page").as_bool());
    } else {
        std::vector<uint8_t> rgb(pixels * 3);
        for (size_t p = 0; p < pixels; ++p)
            for (int c = 0; c < 3; ++c) rgb[p * 3 + c] = uint8_t((uint32_t(sample(p * 4 + c)) * 255 + 32767) / 65535);
        if (format == "tiff8") ok = encode_tiff(rgb.data(), uint32_t(w), uint32_t(h), 8, icc, bytes, error, ex,q.params.at("lzw").as_bool(),q.params.at("preview_page").as_bool());
        else if (format == "png") ok = encode_png8(rgb.data(), uint32_t(w), uint32_t(h), icc, bytes, error, ex);
        else ok = encode_jpeg(rgb.data(), uint32_t(w), uint32_t(h), quality, icc, bytes, error, ex);
    }
    if (!ok) throw HostError{"io_error", error};
    spkhost::export_metadata(utf8_path(source),bytes,w,h,q.params.at("privacy").as_int(7));
    if (!write_file_atomic(path, bytes, overwrite, error)) throw HostError{"io_error", error};
    Json r = written(path, uint32_t(w), uint32_t(h), bytes.size(), space);
    r.set("exif_copied", Json(ex != nullptr));
    return r;
}

Json m_export_cube(const Request& q) {
    need_engine();
    const std::string stock = require_string(q.params, "print_stock");
    const fs::path path = utf8_path(require_string(q.params, "path"));
    protect_sources(path);
    const float* table = nullptr;
    uint32_t size = 0;
    const spk_status st = spk_print_lut_table(g.engine, stock.c_str(), &table, &size);
    if (st != SPK_OK) engine_fail(st, "print_lut_table");
    const std::string text = cube_text(table, size, "SpektraLab print LUT " + stock);
    std::string error;
    if (!write_file_atomic(path, std::vector<uint8_t>(text.begin(), text.end()), q.params.at("overwrite").as_bool(false), error))
        throw HostError{"io_error", error};
    Json r = Json::object();
    r.set("path", str(path_utf8(path)));
    r.set("size", number(size));
    return r;
}

Json m_export_di(const Request& q) {
    auto s = find_session(q.params);
    const fs::path path = utf8_path(require_string(q.params, "path"));
    protect_sources(path);
    const std::string stock = optional_string(q.params, "print_stock");
    std::error_code ec;
    if(fs::equivalent(path,utf8_path(s->path),ec))throw HostError{"io_error","Cannot replace source photo"};
    Result result;
    char* reply = nullptr;
    // The editor requests Build 6 Cineon codes and their companion views.
    // Preserve the original density package for legacy host clients.
    const bool include_views=q.params.at("include_views").as_bool();
    const spk_status st = include_views
        ? spk_render_digital_intermediate(s->handle,&result.r,&reply)
        : spk_export_di(s->handle,stock.empty()?nullptr:stock.c_str(),&result.r,&reply);
    if (st != SPK_OK) { if (reply) spk_string_free(reply); engine_fail(st, "export_di"); }
    Json info = take_json(reply);
    const uint32_t w = result.r.width, h = result.r.height, stride = result.r.row_stride_px ? result.r.row_stride_px : w;
    std::vector<uint16_t> rgb(size_t(w) * h * 3);
    for (uint32_t y = 0; y < h; ++y)
        for (uint32_t x = 0; x < w; ++x)
            for (int c = 0; c < 3; ++c) rgb[(size_t(y) * w + x) * 3 + c] = result.r.rgba16[(size_t(y) * stride + x) * 4 + c];
    std::vector<uint8_t> bytes;
    std::string error;
    // Both Cineon codes and legacy densities are stored without a display ICC.
    std::vector<uint8_t> icc,views[2];
    const std::vector<float>* lut=nullptr;
    if(include_views){
        for(int i=0;i<2;++i)
            if(!read_file(g.resources/"DI"/di_names[i],views[i],error))throw HostError{"io_error",error};
        if(!icc_for("ProPhoto RGB",g.resources,icc,error))throw HostError{"io_error",error};
        lut=&di_table();
        for(int i=0;i<2;i++){
            auto dst=path.parent_path()/di_names[i];
            if(fs::exists(dst)){
                std::vector<uint8_t> existing;
                if(!read_file(dst,existing,error)||existing!=views[i])throw HostError{"io_error","Different DI view already exists"};
            }else if(!write_file_atomic(dst,views[i],false,error))throw HostError{"io_error",error};
        }
    }
    if (!encode_tiff(rgb.data(), w, h, 16, {}, bytes, error,nullptr,false,include_views,lut,&icc)) throw HostError{"io_error", error};
    spkhost::export_metadata(utf8_path(s->path),bytes,w,h,q.params.at("privacy").as_int(7));
    if (!write_file_atomic(path, bytes, q.params.at("overwrite").as_bool(false), error)) throw HostError{"io_error", error};
    Json r = written(path, w, h, bytes.size(), "");
    r.set("di", std::move(info));
    return r;
}

// A full, unscaled, ungraded print needs no WebView round trip. Both
// dispatch paths still use m_render's exact 16-bit print, m_write_image's
// transform/metadata policy, destination checks and atomic writer.
Json output_request(const Request& q,std::vector<uint8_t>* proof=nullptr){
    if(!q.params.at("native_print").as_bool())return m_write_image(q,proof);
    if(!q.payload.empty())throw HostError{"bad_request","Unexpected pixels for native print"};
    Request render,output;
    output.params=q.params;
    render.params.set("session",str(require_string(q.params,"session")));
    render.params.set("tier",str("full"));
    render.params.set("format",str("rgba16"));
    render.params.set("display",str("prophoto"));
    render.params.set("cache",Json(q.params.at("cache").as_bool()));
    render.params.set("no_film",Json(q.params.at("no_film").as_bool()));
    const auto frame=m_render(render,output.payload);
    const auto& im=frame.at("image");
    const int w=im.at("width").as_int(),h=im.at("height").as_int();
    if(w<=0||h<=0||im.at("format").as_string()!="rgba16"||
        size_t(im.at("row_bytes").as_int())!=size_t(w)*8||output.payload.size()!=size_t(w)*h*8)
        throw HostError{"engine_error","Invalid native print"};
    output.params.set("width",number(w));
    output.params.set("height",number(h));
    output.params.set("working_prophoto",Json(true));
    auto result=m_write_image(output,proof);
    result.set("print_width",number(w));
    result.set("print_height",number(h));
    return result;
}

void dispatch(const Request& q) {
    std::vector<uint8_t> payload;
    Json result;
    const std::string& m = q.method;
    if (m == "hello") result = m_hello(q);
    else if (m == "params_schema") result = m_params_schema(q);
    else if (m == "print_lut_catalog") result = m_print_lut_catalog(q);
    else if (m == "gpu_timings") {
        need_engine();
        bool supported=false,enabled=false;
        const auto& value=q.params.at("enabled");
        const int action=value.is_bool()?int(value.as_bool()):-1;
        auto entries=spk::gpu::node_timings(action,supported,enabled);
        result=Json::object();
        result.set("enabled",Json(enabled));result.set("supported",Json(supported));
        Json nodes=Json::array();
        for(const auto& [name,t]:entries){
            Json row=Json::object();row.set("name",str(name));row.set("calls",number(t.first));row.set("ms",number(t.second));nodes.push(std::move(row));
        }
        result.set("nodes",std::move(nodes));
    }
    else if (m == "memory_report") result = m_memory_report(q);
    else if (m == "probe") result = m_probe(q);
    else if(m=="develop_cache"){
        if(q.params.at("clear").as_bool()||q.params.at("location").is_object())recent::frames.clear();
        if(q.params.at("clear").as_bool() || q.params.at("location").is_object() ||
           q.params.at("gb").is_number() || q.params.at("limit").is_number() ||
           q.params.at("reserve").is_number())ahead::discard(true);
        result=cache::report(q.params);
        result.set("rawPrefetchStarted",number(ahead::started));
        result.set("rawPrefetchHits",number(ahead::hits));
        recent::trim();
        result.set("ramDecodeHits",number(recent::hits));
        result.set("sharedSourceUploads",number(recent::sharedUploads));
        result.set("poolReleasedBytes",number(recent::reclaimed));
        result.set("ramDecodeBytes",number(recent::bytes()));
        result.set("retainedPrintBytesSaved",number(recent::avoidedBytes));
    }
    else if(m=="system_profiles"){
        Json profiles=Json::array();
        for(const auto& name:winlab::profiles())profiles.push(str(name));
        result=Json::object();result.set("profiles",std::move(profiles));
    }
    else if(m=="display_lut"){
        need_engine();
        constexpr int n=65;
        std::vector<uint16_t> grid(n*n*n*4,65535);
        for(int i=0;i<n*n*n;i++){
            int value=i;
            for(int ch=0;ch<3;ch++,value/=n)grid[i*4+ch]=uint16_t(std::round((value%n)*65535./(n-1)));
        }
        const auto& t=transform("ProPhoto RGB","sRGB");
        std::vector<float> linear;
        t.to_linear(grid.data(),n*n,n,n*n,linear);
        t.encode_rgba8(linear,payload);
        result=Json::object();result.set("size",number(n));
    }
    else if (m == "pick_neutral") result=m_neutral(q);
    else if (m == "thumbnail") result = m_thumbnail(q, payload);
    else if(m=="prime_card"){
        auto s=find_session(q.params);
        auto path=utf8_path(require_string(q.params,"path"));
        const DecodeOptions opts=decode_options(q.params.at("decode"));
        const bool started=path!=utf8_path(s->path)&&ahead::neutral(opts)&&ahead::prepare(path,opts,true);
        result=Json::object();
        if(!started)log_line(1,"card prefetch: skipped, free MiB "+std::to_string(winlab::usage().available>>20));
        result.set("started",Json(started));
        result.set("ready",Json(started&&ahead::ready()));
    }
    else if(m=="prime_raw"){
        auto s=find_session(q.params);
        auto path=utf8_path(require_string(q.params,"path"));
        result=Json::object();
        result.set("started",Json(path!=utf8_path(s->path)&&ahead::prepare(path,s->decode)));
    }
    else if (m == "open") result = m_open(q);
    else if (m == "close") result = m_close(q);
    else if (m == "redecode") result = m_redecode(q);
    else if (m == "set_params") result = m_set_params(q);
    else if (m == "get_params") result = m_get_params(q);
    else if (m == "solve") result = m_solve(q);
    else if(m=="input_balance")result=m_input_balance(q);
    else if(m=="clear_meter"){ahead::discard(true);cache::finishWrite();faceCache.clear();recent::frames.clear();recent::releaseWhenIdle=true;recent::releaseIdle();result=Json::object();}
    else if(m=="render"&&q.params.has("draft_ev")){
        double ev=q.params.at("draft_ev").as_double(100);
        if(!(std::abs(ev)<=4)||tier_of(q.params,"preview")!="live")throw HostError{"bad_request","Bad draft"};
        auto old=m_get_params(q).at("params").at("exposure_compensation_ev");
        if(!old.is_number())throw HostError{"engine_error","Unknown original exposure"};
        Request change=q;
        auto apply=[&](const Json& value){
            Json delta=Json::object();delta.set("exposure_compensation_ev",value);
            change.params.set("delta",delta);m_set_params(change);
        };
        apply(number(ev));
        try{result=m_render(q,payload);}catch(...){apply(old);throw;}
        apply(old);
    }
    else if (m == "render") result = m_render(q, payload);
    else if (m == "scene_latitude") result = m_scene_latitude(q);
    else if (m == "overscan_geometry") result = m_overscan_geometry(q);
    else if (m == "preview_stock_lut") result = m_preview_stock_lut(q, payload);
    else if (m == "progress") result = m_progress(q);
    else if (m == "export_image") result = m_export_image(q);
    else if (m == "soft_proof") result=output_request(q,&payload);
    else if (m == "write_image") result = output_request(q);
    else if (m == "export_cube") result = m_export_cube(q);
    else if (m == "export_di") result = m_export_di(q);
    else throw HostError{"unsupported", "unknown method '" + m + "'"};
    respond_ok(q.id, std::move(result), payload.data(), payload.size());
}

// --- threads ---------------------------------------------------------------------

std::mutex g_queue_mutex;
std::condition_variable g_queue_cv;
std::deque<Request> g_queue;
bool g_queue_closed = false;

void worker() {
    for (;;) {
        Request q;
        {
            std::unique_lock<std::mutex> lock(g_queue_mutex);
            g_queue_cv.wait(lock, [] { return g_queue_closed || !g_queue.empty(); });
            if (g_queue.empty()) return;
            q = std::move(g_queue.front());
            g_queue.pop_front();
        }
        const auto t0 = Clock::now();
        try {
            dispatch(q);
        } catch (const HostError& e) {
            respond_error(q.id, e.code, e.message);
        } catch (const std::bad_alloc&) {
            respond_error(q.id, "internal", "out of memory");
        } catch (const std::exception& e) {
            respond_error(q.id, "internal", e.what());
        }
        log_line(2, q.method + " #" + std::to_string(q.id) + " " + std::to_string(int(ms_since(t0))) + " ms");
    }
}

void handle_cancel(const Request& q) {
    const std::string session = q.params.at("session").as_string();
    const std::string progress = q.params.at("progress_id").as_string();
    bool running = false;
    {
        std::lock_guard<std::mutex> lock(g.cancel_mutex);
        running = g.running_session == session && (progress.empty() || g.running_progress == progress);
        // Hold the running token until the signal has been delivered, so
        // a late cancel can never apply to a following render or export.
        std::lock_guard<std::mutex> sessions(g.sessions_mutex);
        auto it = g.sessions.find(session);
        if(it!=g.sessions.end() && it->second->handle){
            if(running){
                g.stop_requested=true;
                spk_cancel(it->second->handle, nullptr);
            }else if(!progress.empty() && g.cancelled.size()<1024){
                g.cancelled.insert({session,progress});
            }
        }
    }
    Json r = Json::object();
    r.set("was_running", Json(running));
    respond_ok(q.id, std::move(r));
}

[[noreturn]] void quit(int code) {
    std::fflush(stdout);
    std::fflush(stderr);
    // The worker may be inside a render; the GPU driver and the OS reclaim
    // everything. Destroying the engine under a live render would race it.
    std::_Exit(code);
}

void reader() {
    for (;;) {
        uint8_t prefix[8];
        if (!read_exact(prefix, 8)) { log_line(1, "stdin closed; exiting"); quit(0); }
        uint32_t h = 0, p = 0;
        for (int i = 0; i < 4; ++i) { h |= uint32_t(prefix[i]) << (8 * i); p |= uint32_t(prefix[4 + i]) << (8 * i); }
        if (h > kMaxHeader) { log_line(0, "header length " + std::to_string(h) + " exceeds bound; exiting"); quit(2); }
        std::string text(h, '\0');
        Request q;
        q.payload.resize(p);
        if (!read_exact(text.data(), h) || (p && !read_exact(q.payload.data(), p))) {
            log_line(0, "stdin closed inside a frame; exiting");
            quit(2);
        }
        Json header;
        std::string error;
        if (!Json::parse(text, header, error) || !header.is_object()) {
            log_line(0, "unparsable request header: " + error);
            continue;
        }
        q.id = uint32_t(header.at("id").as_double(0));
        q.method = header.at("method").as_string();
        if (header.at("params").is_object()) q.params = header.at("params");
        if (q.method.empty()) { respond_error(q.id, "bad_request", "missing method"); continue; }
        if (q.method == "ping") { respond_ok(q.id, Json::object()); continue; }
        if (q.method == "cancel") {
            try { handle_cancel(q); } catch (const std::exception& e) { respond_error(q.id, "internal", e.what()); }
            continue;
        }
        if (q.method == "shutdown") {
            respond_ok(q.id, Json::object());
            log_line(1, "shutdown requested");
            quit(0);
        }
        {
            std::lock_guard<std::mutex> lock(g_queue_mutex);
            g_queue.push_back(std::move(q));
        }
        g_queue_cv.notify_one();
    }
}

void usage() {
    std::fprintf(stderr,
                 "usage: spektralab-host --resources <engine-resources-dir> [--device <index>] "
                 "[--log-level error|info|debug]\n"
                 "Speaks desktop/HOST-PROTOCOL.md on stdin/stdout.\n");
}

}  // namespace

int main(int argc, char** argv) {
    set_binary_stdio();
    const std::vector<std::string> args = utf8_args(argc, argv);
    std::string resources;
    for (size_t i = 1; i < args.size(); ++i) {
        const std::string& a = args[i];
        const bool has_value = i + 1 < args.size();
        if (a == "--resources" && has_value) resources = args[++i];
        else if (a == "--device" && has_value) set_env("SPEKTRAFILM_VULKAN_DEVICE", args[++i]);
        else if (a == "--log-level" && has_value) {
            const std::string& v = args[++i];
            g_log_level = v == "error" ? 0 : v == "debug" ? 2 : 1;
        } else if (a == "--version") {
            std::printf("spektralab-host %s (%s)\n", SPEKTRALAB_HOST_VERSION, host_build_info().c_str());
            return 0;
        } else if (a == "--help" || a == "-h") {
            usage();
            return 0;
        } else {
            usage();
            return 2;
        }
    }
    // Default: beside the executable, as build/host-<os>-x64/ stages it.
    if (resources.empty()) resources = path_utf8(executable_dir(argv[0]) / "engine");
    g.resources = utf8_path(resources);
    load_lens_profiles(g.resources/"lensfun");
    const auto t0 = Clock::now();
    g.engine = spk_engine_create(resources.c_str(), nullptr);
    if (!g.engine) {
        g.engine_error = spk_last_error(nullptr);
        log_line(0, "engine did not start: " + g.engine_error);
    } else {
        Json caps = parse_json(spk_capabilities(g.engine));
        log_line(1, "engine up in " + std::to_string(int(ms_since(t0))) + " ms on " +
                        caps.at("backend").at("gpu").as_string() + " (" +
                        caps.at("backend").at("math_mode").as_string() + ")");
    }
    std::thread work(worker);
    reader();   // never returns: exits through quit()
    work.join();
    return 0;
}
