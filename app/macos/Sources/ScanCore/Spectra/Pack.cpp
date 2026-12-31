#include "scancore/spectra.hpp"

#include <CommonCrypto/CommonDigest.h>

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
    if (!in) throw std::runtime_error("cannot open " + path);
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

const JsonValue& require_field(const JsonValue& v, const std::string& key, const std::string& where) {
    const JsonValue* p = v.find(key);
    if (!p) throw std::runtime_error("pack manifest: missing " + where + "." + key);
    return *p;
}

std::string require_string(const JsonValue& v, const std::string& where) {
    if (v.kind != JsonValue::Kind::String) {
        throw std::runtime_error("pack manifest: expected string at " + where);
    }
    return v.string;
}

double require_number(const JsonValue& v, const std::string& where) {
    if (v.kind == JsonValue::Kind::Int) return static_cast<double>(v.integer);
    if (v.kind == JsonValue::Kind::Double) return v.number;
    throw std::runtime_error("pack manifest: expected number at " + where);
}

int require_int(const JsonValue& v, const std::string& where) {
    if (v.kind == JsonValue::Kind::Int) return static_cast<int>(v.integer);
    throw std::runtime_error("pack manifest: expected int at " + where);
}

bool require_bool(const JsonValue& v, const std::string& where) {
    if (v.kind != JsonValue::Kind::Bool) {
        throw std::runtime_error("pack manifest: expected bool at " + where);
    }
    return v.boolean;
}

std::vector<std::string> string_list(const JsonValue& v, const std::string& where) {
    if (v.kind != JsonValue::Kind::Array) {
        throw std::runtime_error("pack manifest: expected array at " + where);
    }
    std::vector<std::string> out;
    out.reserve(v.array.size());
    for (const JsonValue& item : v.array) out.push_back(require_string(item, where));
    return out;
}

struct ArrayData {
    std::vector<double> values;
    std::vector<long long> shape;
};

struct ArrayTable {
    const std::string& folder;
    const JsonValue& arrays;

    ArrayData load_any(const std::string& name) const {
        const JsonValue* entry = arrays.find(name);
        if (!entry) throw std::runtime_error("pack manifest: missing array " + name);
        const std::string dtype =
            require_string(require_field(*entry, "dtype", "arrays." + name), "dtype");
        if (dtype != "float64") {
            throw std::runtime_error("pack array " + name + ": unsupported dtype " + dtype);
        }
        const JsonValue& shape_v = require_field(*entry, "shape", "arrays." + name);
        if (shape_v.kind != JsonValue::Kind::Array) {
            throw std::runtime_error("pack array " + name + ": shape is not an array");
        }
        std::vector<long long> dims;
        std::size_t count = 1;
        for (const JsonValue& dim : shape_v.array) {
            const long long n = dim.kind == JsonValue::Kind::Int
                                    ? dim.integer
                                    : (dim.kind == JsonValue::Kind::Double &&
                                               dim.number == static_cast<double>(static_cast<long long>(dim.number))
                                           ? static_cast<long long>(dim.number)
                                           : -1);
            if (n < 0) throw std::runtime_error("pack array " + name + ": bad shape");
            dims.push_back(n);
            count *= static_cast<std::size_t>(n);
        }
        const std::string file =
            require_string(require_field(*entry, "file", "arrays." + name), "arrays." + name + ".file");
        const std::string path = folder + "/" + file;
        const JsonValue* sha = entry->find("sha256");
        if (sha == nullptr || sha->kind != JsonValue::Kind::String) {
            throw std::runtime_error("pack array " + name + ": sha256 missing " + path);
        }
        const std::string bytes = read_text_file(path);
        if (bytes.size() != count * sizeof(double)) {
            throw std::runtime_error("pack array " + name + ": file size does not match shape");
        }
        if (sha256_hex(bytes) != sha->string) {
            throw std::runtime_error("pack array " + name + ": sha256 mismatch " + path);
        }
        ArrayData out;
        out.values.resize(count);
        if (count > 0) std::memcpy(out.values.data(), bytes.data(), count * sizeof(double));
        out.shape = std::move(dims);
        return out;
    }

    static std::string shape_text(const std::vector<long long>& shape) {
        std::string s = "[";
        for (std::size_t i = 0; i < shape.size(); ++i) {
            if (i) s += ", ";
            s += std::to_string(shape[i]);
        }
        return s + "]";
    }

    // Loads an array and requires its declared shape to match exactly.
    std::vector<double> load(const std::string& name, const std::vector<long long>& want) const {
        ArrayData a = load_any(name);
        bool ok = a.shape.size() == want.size();
        for (std::size_t i = 0; ok && i < want.size(); ++i) ok = a.shape[i] == want[i];
        if (!ok) {
            throw std::runtime_error("pack array " + name + ": shape " + shape_text(a.shape) +
                                     " does not match expected " + shape_text(want));
        }
        return std::move(a.values);
    }

    // Loads an array whose declared shape must be 1-D.
    std::vector<double> load_vector(const std::string& name, long long* length = nullptr) const {
        ArrayData a = load_any(name);
        if (a.shape.size() != 1) {
            throw std::runtime_error("pack array " + name + ": expected a 1-D array, got shape " +
                                     shape_text(a.shape));
        }
        if (length) *length = a.shape[0];
        return std::move(a.values);
    }
};

BandInfo load_band_info(const JsonValue& v, const std::string& where) {
    BandInfo info;
    info.first_traced_nm = require_number(require_field(v, "first_traced_nm", where), where + ".first_traced_nm");
    info.mode = require_string(require_field(v, "mode", where), where + ".mode");
    info.references = string_list(require_field(v, "references", where), where + ".references");
    const JsonValue& ratio = require_field(v, "ratio_at_380", where);
    info.ratio_median = require_number(require_field(ratio, "median", where + ".ratio_at_380"), where);
    info.ratio_min = require_number(require_field(ratio, "min", where + ".ratio_at_380"), where);
    info.ratio_max = require_number(require_field(ratio, "max", where + ".ratio_at_380"), where);
    return info;
}

std::vector<TailFill> load_tail(const JsonValue& list, const ArrayTable& arrays, long long wn,
                                const std::string& where) {
    if (list.kind != JsonValue::Kind::Array) {
        throw std::runtime_error("pack manifest: expected array at " + where);
    }
    std::vector<TailFill> out;
    for (const JsonValue& item : list.array) {
        TailFill t;
        t.layer = require_string(require_field(item, "layer", where), where + ".layer");
        t.edge = require_number(require_field(item, "edge", where), where + ".edge");
        t.references = string_list(require_field(item, "references", where), where + ".references");
        const std::string arr =
            require_string(require_field(item, "fill_array", where), where + ".fill_array");
        t.fill = arrays.load(arr, {wn});
        out.push_back(std::move(t));
    }
    return out;
}

}  // namespace

ModelPack load_model_pack(const std::string& folder) {
    const JsonValue manifest = parse_json(read_text_file(folder + "/manifest.json"));
    if (manifest.kind != JsonValue::Kind::Object) {
        throw std::runtime_error("pack manifest: root is not an object");
    }
    const JsonValue& format = require_field(manifest, "format", "manifest");
    if (require_int(format, "format") != 2) {
        throw std::runtime_error("pack manifest: unsupported format version");
    }
    const JsonValue& arrays = require_field(manifest, "arrays", "manifest");
    const ArrayTable table{folder, arrays};

    ModelPack pack;
    pack.folder = folder;
    pack.stock = require_string(require_field(manifest, "stock", "manifest"), "stock");
    pack.sensor = require_string(require_field(manifest, "sensor", "manifest"), "sensor");
    pack.light = require_string(require_field(manifest, "light", "manifest"), "light");
    pack.light_label = require_string(require_field(manifest, "label", "manifest"), "label");
    pack.stem = require_string(require_field(manifest, "stem", "manifest"), "stem");

    const JsonValue& cube = require_field(manifest, "cube", "manifest");
    pack.cube_path = require_string(require_field(cube, "path", "cube"), "cube.path");
    pack.cube_sha256 = require_string(require_field(cube, "sha256", "cube"), "cube.sha256");
    if (pack.cube_path.empty()) throw std::runtime_error("pack manifest: empty cube path");

    const JsonValue& constants = require_field(manifest, "constants", "manifest");
    pack.dmax = require_number(require_field(constants, "dmax", "constants"), "constants.dmax");
    pack.n5 = require_int(require_field(constants, "n5", "constants"), "constants.n5");
    pack.k_mid = require_number(require_field(constants, "k_mid", "constants"), "constants.k_mid");
    pack.lo = require_number(require_field(constants, "lo", "constants"), "constants.lo");
    pack.hi = require_number(require_field(constants, "hi", "constants"), "constants.hi");
    pack.central_index = require_int(require_field(constants, "central_index", "constants"),
                                     "constants.central_index");
    pack.has_light_below_contrib = require_bool(
        require_field(constants, "has_light_below_contrib", "constants"),
        "constants.has_light_below_contrib");
    const std::vector<std::string> layers =
        string_list(require_field(constants, "layers", "constants"), "constants.layers");
    const std::vector<std::string> band_modes =
        string_list(require_field(constants, "band_modes", "constants"), "constants.band_modes");
    const std::vector<std::string> ref_names =
        string_list(require_field(constants, "refs", "constants"), "constants.refs");
    const std::vector<std::string> light_names =
        string_list(require_field(constants, "light_names", "constants"), "constants.light_names");

    long long wn_ll = 0, gn_ll = 0, sn_ll = 0;
    pack.wl = table.load_vector("wl", &wn_ll);
    if (pack.wl.empty()) throw std::runtime_error("pack array wl is empty");
    const std::size_t wn = pack.wl.size();
    pack.grid = table.load_vector("grid", &gn_ll);
    if (pack.grid.empty()) throw std::runtime_error("pack array grid is empty");
    const std::size_t gn = pack.grid.size();
    pack.sheet_lh = table.load_vector("sheet_lh", &sn_ll);
    const std::size_t sn = pack.sheet_lh.size();
    if (sn < 2) throw std::runtime_error("pack manifest: sheet series has fewer than 2 samples");
    const long long wnl = static_cast<long long>(wn);
    const long long gnl = static_cast<long long>(gn);
    const long long snl = static_cast<long long>(sn);
    pack.sheet_amounts = table.load("sheet_amounts", {snl, 3});
    pack.sheet_phi = table.load("sheet_phi", {3, gnl});
    pack.sheet_dye = table.load("sheet_dye", {3, gnl});
    pack.sens_traced = table.load("sens_traced", {3, wnl});

    for (const std::string& mode : band_modes) {
        pack.sens_modes[mode] = table.load("sens_" + mode, {3, wnl});
    }
    if (!pack.sens_modes.count("prior")) {
        throw std::runtime_error("pack manifest: no prior sensitivity mode");
    }
    const JsonValue& bi = require_field(manifest, "band_info", "manifest");
    if (bi.kind != JsonValue::Kind::Object) {
        throw std::runtime_error("pack manifest: band_info is not an object");
    }
    for (const auto& mode_entry : bi.object) {
        if (mode_entry.second.kind != JsonValue::Kind::Object) {
            throw std::runtime_error("pack manifest: band_info." + mode_entry.first + " is not an object");
        }
        for (const auto& layer_entry : mode_entry.second.object) {
            pack.band_info[mode_entry.first][layer_entry.first] =
                load_band_info(layer_entry.second, "band_info." + mode_entry.first + "." + layer_entry.first);
        }
    }

    for (const std::string& layer : layers) {
        long long wlen = 0, vlen = 0;
        std::vector<double> w = table.load_vector("traced_wl_" + layer, &wlen);
        std::vector<double> v = table.load_vector("traced_val_" + layer, &vlen);
        if (w.empty() || wlen != vlen) {
            throw std::runtime_error("pack array traced_" + layer + ": bad shape");
        }
        pack.traced[layer] = {std::move(w), std::move(v)};
    }
    for (const std::string& name : ref_names) {
        pack.refs[name] = table.load("ref_" + name, {24, wnl});
    }
    for (const std::string& name : light_names) {
        long long slen = 0, lolen = 0, hilen = 0;
        std::vector<double> s = table.load_vector("spd_" + name, &slen);
        std::vector<double> lo = table.load_vector("light_low_" + name, &lolen);
        std::vector<double> hi = table.load_vector("light_high_" + name, &hilen);
        const long long want_lo = static_cast<long long>(pack.wl.front() - 300.0) + 1;
        const long long want_hi = static_cast<long long>(831.0 - pack.wl.back());
        if (slen != wnl || lolen != want_lo || hilen != want_hi) {
            throw std::runtime_error("pack light " + name + ": bad shape");
        }
        pack.spds[name] = std::move(s);
        pack.light_low[name] = std::move(lo);
        pack.light_high[name] = std::move(hi);
    }
    if (pack.has_light_below_contrib) {
        pack.light_below_contrib = table.load("light_below_contrib", {3});
    }
    pack.short_tails =
        load_tail(require_field(manifest, "short_tails", "manifest"), table, wnl, "short_tails");
    pack.long_tails =
        load_tail(require_field(manifest, "long_tails", "manifest"), table, wnl, "long_tails");

    const JsonValue& cases = require_field(manifest, "cases", "manifest");
    if (cases.kind != JsonValue::Kind::Array || cases.array.empty()) {
        throw std::runtime_error("pack manifest: cases must be a non-empty array");
    }
    for (const JsonValue& item : cases.array) {
        LightCase c;
        c.reference = require_string(require_field(item, "reference", "cases"), "cases.reference");
        c.light = require_string(require_field(item, "light", "cases"), "cases.light");
        c.cut = require_number(require_field(item, "cut", "cases"), "cases.cut");
        if (!pack.refs.count(c.reference) || !pack.spds.count(c.light)) {
            throw std::runtime_error("pack case names a missing reference or light");
        }
        pack.cases.push_back(std::move(c));
    }
    if (pack.central_index < 0 || static_cast<std::size_t>(pack.central_index) >= pack.cases.size()) {
        throw std::runtime_error("pack manifest: central_index out of range");
    }
    return pack;
}

const std::vector<double>& pack_reference(const ModelPack& pack, const std::string& name) {
    const auto it = pack.refs.find(name);
    if (it == pack.refs.end()) throw std::runtime_error("pack: unknown reference spectrum " + name);
    return it->second;
}

const std::vector<double>& pack_spd(const ModelPack& pack, const std::string& light_name) {
    const auto it = pack.spds.find(light_name);
    if (it == pack.spds.end()) throw std::runtime_error("pack: unknown light " + light_name);
    return it->second;
}

}  // namespace scancore
