#include "scancore/ecn2.hpp"

#include <CommonCrypto/CommonDigest.h>

#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <stdexcept>

#include "scancore/roll.hpp"

namespace scancore {
namespace {

std::string read_text_file(const std::string& path) {
    std::ifstream in(path, std::ios::binary);
    if (!in) throw std::runtime_error("ecn2 pack: cannot open " + path);
    return std::string((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
}

std::string sha256_hex(const std::string& data) {
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.data(), static_cast<CC_LONG>(data.size()), digest);
    char hex[CC_SHA256_DIGEST_LENGTH * 2 + 1];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; ++i) {
        std::snprintf(hex + i * 2, 3, "%02x", digest[i]);
    }
    return std::string(hex, CC_SHA256_DIGEST_LENGTH * 2);
}

const JsonValue& field(const JsonValue& v, const char* key, const std::string& where) {
    const JsonValue* p = v.find(key);
    if (p == nullptr) throw std::runtime_error("ecn2 pack: missing " + where + "." + key);
    return *p;
}

std::string as_string(const JsonValue& v, const std::string& what) {
    if (v.kind != JsonValue::Kind::String) throw std::runtime_error("ecn2 pack: expected string at " + what);
    return v.string;
}

double as_number(const JsonValue& v, const std::string& what) {
    if (v.kind == JsonValue::Kind::Int) return static_cast<double>(v.integer);
    if (v.kind == JsonValue::Kind::Double) return v.number;
    throw std::runtime_error("ecn2 pack: expected number at " + what);
}

int as_int(const JsonValue& v, const std::string& what) {
    if (v.kind == JsonValue::Kind::Int) return static_cast<int>(v.integer);
    throw std::runtime_error("ecn2 pack: expected int at " + what);
}

struct Loaded {
    std::vector<double> values;
    std::vector<long long> shape;
};

class ArrayTable {
public:
    ArrayTable(const std::string& folder, const JsonValue& arrays) : folder_(folder), arrays_(arrays) {}

    Loaded load_any(const std::string& name) const {
        const JsonValue* entry = arrays_.find(name);
        if (entry == nullptr) throw std::runtime_error("ecn2 pack: missing array " + name);
        const std::string dtype = as_string(field(*entry, "dtype", "arrays." + name), "dtype");
        if (dtype != "float64") throw std::runtime_error("ecn2 pack: array " + name + " dtype " + dtype);
        const JsonValue& shape_v = field(*entry, "shape", "arrays." + name);
        if (shape_v.kind != JsonValue::Kind::Array) {
            throw std::runtime_error("ecn2 pack: array " + name + " shape");
        }
        Loaded out;
        std::size_t count = 1;
        for (const JsonValue& dim : shape_v.array) {
            const long long n = dim.kind == JsonValue::Kind::Int
                                    ? dim.integer
                                    : (dim.kind == JsonValue::Kind::Double ? static_cast<long long>(dim.number) : -1);
            if (n < 0) throw std::runtime_error("ecn2 pack: array " + name + " bad shape");
            out.shape.push_back(n);
            count *= static_cast<std::size_t>(n);
        }
        const std::string file = as_string(field(*entry, "file", "arrays." + name), "file");
        const std::string sha = as_string(field(*entry, "sha256", "arrays." + name), "sha256");
        const std::string bytes = read_text_file(folder_ + "/" + file);
        if (bytes.size() != count * sizeof(double)) {
            throw std::runtime_error("ecn2 pack: array " + name + " size mismatch");
        }
        if (sha256_hex(bytes) != sha) {
            throw std::runtime_error("ecn2 pack: array " + name + " sha256 mismatch");
        }
        out.values.resize(count);
        if (count > 0) std::memcpy(out.values.data(), bytes.data(), count * sizeof(double));
        return out;
    }

    std::vector<double> load(const std::string& name, const std::vector<long long>& want) const {
        Loaded a = load_any(name);
        bool ok = a.shape.size() == want.size();
        for (std::size_t i = 0; ok && i < want.size(); ++i) ok = a.shape[i] == want[i];
        if (!ok) throw std::runtime_error("ecn2 pack: array " + name + " shape mismatch");
        return std::move(a.values);
    }

    std::vector<double> load_vector(const std::string& name, long long* length = nullptr) const {
        Loaded a = load_any(name);
        if (a.shape.size() != 1) throw std::runtime_error("ecn2 pack: array " + name + " is not 1-D");
        if (length != nullptr) *length = a.shape[0];
        return std::move(a.values);
    }

private:
    std::string folder_;
    const JsonValue& arrays_;
};

std::vector<double> load_matrix3(const ArrayTable& table, const std::string& name) {
    return table.load(name, {3, 3});
}

std::vector<TailFill> load_tail(const JsonValue& list, const ArrayTable& table, long long wn,
                                const std::string& where) {
    if (list.kind != JsonValue::Kind::Array) {
        throw std::runtime_error("ecn2 pack: expected array at " + where);
    }
    std::vector<TailFill> out;
    for (const JsonValue& item : list.array) {
        TailFill t;
        t.layer = as_string(field(item, "layer", where), "layer");
        t.edge = as_number(field(item, "edge", where), "edge");
        const JsonValue& refs = field(item, "references", where);
        if (refs.kind != JsonValue::Kind::Array) throw std::runtime_error("ecn2 pack: " + where + ".references");
        for (const JsonValue& r : refs.array) t.references.push_back(as_string(r, "reference"));
        const std::string arr = as_string(field(item, "fill_array", where), "fill_array");
        t.fill = table.load(arr, {wn});
        out.push_back(std::move(t));
    }
    return out;
}

}  // namespace

Ecn2Pack load_ecn2_pack(const std::string& folder) {
    const JsonValue manifest = parse_json(read_text_file(folder + "/manifest.json"));
    if (manifest.kind != JsonValue::Kind::Object) throw std::runtime_error("ecn2 pack: root is not an object");
    const std::string format = as_string(field(manifest, "format", "manifest"), "format");
    if (format != "filmscan.calib.ecn2") throw std::runtime_error("ecn2 pack: unknown format " + format);
    if (as_int(field(manifest, "version", "manifest"), "version") != 1) {
        throw std::runtime_error("ecn2 pack: unsupported version");
    }
    const JsonValue& arrays_v = field(manifest, "arrays", "manifest");
    const ArrayTable table(folder, arrays_v);
    Ecn2Pack pack;
    pack.folder = folder;
    pack.stock = as_string(field(manifest, "stock", "manifest"), "stock");
    pack.camera = as_string(field(manifest, "camera", "manifest"), "camera");
    pack.display_name = as_string(field(manifest, "display_name", "manifest"), "display_name");
    pack.stem = as_string(field(manifest, "stem", "manifest"), "stem");
    const JsonValue& cube = field(manifest, "cube", "manifest");
    pack.cube_path = as_string(field(cube, "path", "cube"), "cube.path");
    pack.cube_sha256 = as_string(field(cube, "sha256", "cube"), "cube.sha256");
    const JsonValue& constants = field(manifest, "constants", "manifest");
    pack.logH_mid = as_number(field(constants, "logH_mid", "constants"), "logH_mid");
    pack.n5 = as_int(field(constants, "n5", "constants"), "n5");
    pack.divide = as_number(field(constants, "divide", "constants"), "divide");

    long long wn = 0;
    pack.wl = table.load_vector("wl", &wn);
    if (pack.wl.empty()) throw std::runtime_error("ecn2 pack: empty wl");
    pack.wn = pack.wl.size();
    const long long wnl = wn;
    for (const char* name : {"babel_average", "cc_ohta"}) {
        pack.refs[name] = table.load(std::string("ref_") + name, {24, wnl});
    }
    pack.sens_traced = table.load("sens_traced", {3, wnl});
    const char* layers[3] = {"cyan", "magenta", "yellow"};
    for (int l = 0; l < 3; ++l) {
        Ecn2Pack::Layer& L = pack.layers[l];
        L.traced_wl = table.load_vector(std::string("traced_wl_") + layers[l]);
        L.traced_val = table.load_vector(std::string("traced_val_") + layers[l]);
        if (L.traced_wl.size() != L.traced_val.size() || L.traced_wl.empty()) {
            throw std::runtime_error("ecn2 pack: bad traced curve");
        }
        L.uv_wl = table.load_vector(std::string("uv_wl_") + layers[l]);
        L.uv_val = table.load_vector(std::string("uv_val_") + layers[l]);
        if (L.uv_wl.size() != L.uv_val.size() || L.uv_wl.empty()) {
            throw std::runtime_error("ecn2 pack: bad uv curve");
        }
        L.amount = table.load_vector(std::string("neutral_amount_") + layers[l]);
        L.logh = table.load_vector(std::string("neutral_logh_") + layers[l]);
        if (L.amount.size() != L.logh.size() || L.amount.size() < 2) {
            throw std::runtime_error("ecn2 pack: bad neutral table");
        }
    }
    long long gdn = 0;
    pack.dye_grid = table.load_vector("dye_grid", &gdn);
    pack.dye = table.load("dye", {3, gdn});
    pack.phi = table.load("phi", {3, gdn});
    pack.short_tails = load_tail(field(manifest, "short_tails", "manifest"), table, wnl, "short_tails");
    pack.long_tails = load_tail(field(manifest, "long_tails", "manifest"), table, wnl, "long_tails");
    if (const JsonValue* wl = manifest.find("warnings")) {
        if (wl->kind == JsonValue::Kind::Array) {
            for (const JsonValue& item : wl->array) {
                if (item.kind == JsonValue::Kind::String) pack.warnings.push_back(item.string);
            }
        }
    }

    long long ilen = 0;
    pack.illum_wl = table.load_vector("illum_wl", &ilen);
    for (const char* name : {"A", "D50", "D55", "D65"}) {
        std::vector<double> v = table.load_vector(std::string("illum_") + name);
        if (static_cast<long long>(v.size()) != ilen) throw std::runtime_error("ecn2 pack: illum shape");
        pack.illums[name] = std::move(v);
    }
    pack.daylight_basis_wl = table.load_vector("daylight_basis_wl");
    pack.s0 = table.load_vector("daylight_basis_s0");
    pack.s1 = table.load_vector("daylight_basis_s1");
    pack.s2 = table.load_vector("daylight_basis_s2");
    const std::size_t bn = pack.daylight_basis_wl.size();
    if (pack.s0.size() != bn || pack.s1.size() != bn || pack.s2.size() != bn) {
        throw std::runtime_error("ecn2 pack: daylight basis shape");
    }
    auto load9 = [&](const char* name, std::array<double, 9>& dst) {
        std::vector<double> v = load_matrix3(table, name);
        for (std::size_t i = 0; i < 9; ++i) dst[i] = v[i];
    };
    if (arrays_v.find("xt_sn_inv") != nullptr) {
        std::vector<double> v = load_matrix3(table, "xt_sn_inv");
        for (std::size_t i = 0; i < 9; ++i) pack.sn_inv[i] = v[i];
        pack.has_sn_inv = true;
    }
    load9("p3_xyz_to_rgb", pack.p3_xyz_to_rgb);
    load9("aces_rgb_to_xyz", pack.aces_rgb_to_xyz);
    load9("aces_cat_d65", pack.aces_cat_d65);
    std::vector<double> wp = table.load("d65_wp_xyz", {3});
    for (std::size_t i = 0; i < 3; ++i) pack.d65_wp[i] = wp[i];
    return pack;
}

}  // namespace scancore
