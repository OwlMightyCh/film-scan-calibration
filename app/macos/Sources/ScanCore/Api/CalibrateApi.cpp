#include "Common.hpp"

#include <cmath>
#include <cstdint>
#include <cstring>
#include <fstream>
#include <limits>
#include <memory>
#include <string>
#include <vector>

#include "../parallel.hpp"
#include "scancore/calibrate.hpp"
#include "scancore/calibrate_full.hpp"
#include "scancore_calibrate.h"
#include "scancore/chart.hpp"
#include "scancore/frame_cache.hpp"
#include "scancore/io.hpp"
#include "scancore/residuals.hpp"
#include "scancore/roll.hpp"
#include "scancore/spectra.hpp"

namespace {

using namespace scancore;
using namespace scancore::api_detail;

std::vector<Vec2> corners_from_doubles(const double* values) {
    std::vector<Vec2> out;
    out.reserve(4);
    for (int i = 0; i < 4; ++i) {
        out.push_back(Vec2{values[2 * i], values[2 * i + 1]});
    }
    return out;
}

double half_bits_to_double(std::uint16_t h) {
    std::uint32_t sign = static_cast<std::uint32_t>(h >> 15) << 31;
    std::uint32_t exp = (h >> 10) & 0x1fu;
    std::uint32_t mant = h & 0x3ffu;
    std::uint32_t bits;
    if (exp == 0) {
        if (mant == 0) {
            bits = sign;
        } else {
            int e = -14;
            while ((mant & 0x400u) == 0) {
                mant <<= 1;
                --e;
            }
            mant &= 0x3ffu;
            bits = sign | (static_cast<std::uint32_t>(e + 127) << 23) | (mant << 13);
        }
    } else if (exp == 0x1fu) {
        bits = sign | 0x7f800000u | (mant << 13);
    } else {
        bits = sign | ((exp + 112u) << 23) | (mant << 13);
    }
    float value;
    std::memcpy(&value, &bits, sizeof(value));
    return static_cast<double>(value);
}

bool is_frame_cache_path(const std::string& path) {
    std::ifstream in(path, std::ios::binary);
    if (!in) throw IoError("cannot open " + path);
    char magic[4] = {0, 0, 0, 0};
    in.read(magic, 4);
    if (in.gcount() != 4) return false;
    std::uint32_t value = 0;
    std::memcpy(&value, magic, sizeof(value));
    return value == kFrameCacheMagic;
}

struct FrameImage {
    int height = 0;
    int width = 0;
    std::vector<float> rgb;
    std::string capture_metadata;
};

void read_frame_image(const std::string& path, FrameImage& out) {
    if (is_frame_cache_path(path)) {
        const FrameCacheView view = FrameCacheView::open(path);
        const FrameCacheHeader& header = view.header();
        if (header.channels != 3) {
            throw CodedError(SC_ERR_UNSUPPORTED, "frame cache is not three-channel RGB");
        }
        if (header.height <= 0 || header.width <= 0) {
            throw std::invalid_argument("empty frame cache");
        }
        out.height = header.height;
        out.width = header.width;
        out.capture_metadata = header.capture_metadata;
        const std::size_t count =
            static_cast<std::size_t>(out.height) * out.width * 3;
        out.rgb.resize(count);
        if (header.pixel_type == FramePixelType::Half) {
            const std::uint16_t* bits = view.half();
            for (std::size_t i = 0; i < count; ++i) {
                out.rgb[i] = static_cast<float>(half_bits_to_double(bits[i]));
            }
        } else if (header.pixel_type == FramePixelType::Float32) {
            const float* values = view.floats();
            std::memcpy(out.rgb.data(), values, count * sizeof(float));
        } else {
            const double* values = view.doubles();
            for (std::size_t i = 0; i < count; ++i) {
                out.rgb[i] = static_cast<float>(values[i]);
            }
        }
        return;
    }
    ExrImage image = read_exr_f32(path);
    if (image.height <= 0 || image.width <= 0) {
        throw std::invalid_argument("empty frame image");
    }
    out.height = image.height;
    out.width = image.width;
    out.rgb = std::move(image.rgb);
    const auto meta = image.header.find("capture_metadata");
    if (meta != image.header.end() && meta->second.type == "string") {
        out.capture_metadata = meta->second.string_value;
    }
}

void metadata_anchor(const std::string& metadata, bool& has_anchor, std::string& text) {
    has_anchor = false;
    text.clear();
    if (metadata.empty()) return;
    const JsonValue meta = parse_json(metadata);
    if (meta.kind == JsonValue::Kind::Null) return;
    if (meta.kind != JsonValue::Kind::Object) {
        throw std::runtime_error("capture_metadata is not a JSON object");
    }
    const JsonValue* anchor = meta.find("roll_anchor");
    if (anchor == nullptr) return;
    switch (anchor->kind) {
        case JsonValue::Kind::Null:
            return;
        case JsonValue::Kind::String:
            if (!anchor->string.empty()) {
                has_anchor = true;
                text = anchor->string;
            }
            return;
        case JsonValue::Kind::Bool:
            if (anchor->boolean) {
                has_anchor = true;
                text = "True";
            }
            return;
        case JsonValue::Kind::Int:
            if (anchor->integer != 0) {
                has_anchor = true;
                text = std::to_string(anchor->integer);
            }
            return;
        case JsonValue::Kind::Double:
            if (anchor->number != 0.0) {
                has_anchor = true;
                text = dump_json(*anchor);
            }
            return;
        case JsonValue::Kind::Array:
            if (!anchor->array.empty()) {
                has_anchor = true;
                text = dump_json(*anchor);
            }
            return;
        case JsonValue::Kind::Object:
            if (!anchor->object.empty()) {
                has_anchor = true;
                text = dump_json(*anchor);
            }
            return;
    }
}

JsonValue number_or_null(double value) {
    return std::isfinite(value) ? jv_double(value) : jv_null();
}

JsonValue block_stats_json(const BlockStats& block) {
    JsonValue out;
    out.kind = JsonValue::Kind::Object;
    out.object["mean"] = number_or_null(block.mean);
    out.object["colours"] = number_or_null(block.colours);
    out.object["greys"] = number_or_null(block.greys);
    out.object["max"] = number_or_null(block.max);
    out.object["max_patch"] = block.max_patch >= 0 ? jv_int(block.max_patch) : jv_null();
    return out;
}

JsonValue number_array_json(const std::vector<double>& values) {
    JsonValue out;
    out.kind = JsonValue::Kind::Array;
    out.array.reserve(values.size());
    for (double value : values) out.array.push_back(number_or_null(value));
    return out;
}

JsonValue stage_json(const StageReport& stage, const std::vector<std::string>& params) {
    JsonValue out;
    out.kind = JsonValue::Kind::Object;
    out.object["name"] = jv_string(stage.name);
    out.object["text"] = jv_string(stage.text);
    out.object["basis_label"] = jv_string(stage.basis_label);
    out.object["rms_density"] = number_or_null(stage.rms_density);
    out.object["rms_density_before"] = number_or_null(stage.rms_density_before);
    out.object["n_outside"] = jv_int(stage.n_outside);
    out.object["n_params"] = jv_int(static_cast<std::int64_t>(stage.n_params));
    out.object["eligible"] = jv_bool(stage.eligible);
    out.object["at_limit"] = jv_string_array(stage.at_limit);
    JsonValue values;
    values.kind = JsonValue::Kind::Object;
    for (std::size_t i = 0; i < params.size() && i < stage.values.size(); ++i) {
        values.object[params[i]] = number_or_null(stage.values[i]);
    }
    out.object["values"] = std::move(values);
    out.object["in"] = block_stats_json(stage.in_block);
    out.object["loo_mean"] = number_or_null(stage.loo_mean);
    out.object["loo_colours"] = number_or_null(stage.loo_colours);
    out.object["loo_greys"] = number_or_null(stage.loo_greys);
    out.object["loo_max"] = number_or_null(stage.loo_max);
    out.object["loo"] = number_array_json(stage.loo);
    out.object["de"] = number_array_json(stage.de);
    return out;
}

std::string report_json(const ChartReport& report, const RouteSetup& setup) {
    JsonValue out;
    out.kind = JsonValue::Kind::Object;
    JsonValue rec;
    rec.kind = JsonValue::Kind::Object;
    rec.object["name"] = jv_string(report.recommended.name);
    rec.object["text"] = jv_string(report.recommended.text);
    if (!report.recommended.basis_label.empty()) {
        rec.object["basis_label"] = jv_string(report.recommended.basis_label);
    }
    out.object["recommended"] = std::move(rec);

    JsonValue flags;
    flags.kind = JsonValue::Kind::Array;
    for (const FlagRow& flag : report.flags) {
        JsonValue row;
        row.kind = JsonValue::Kind::Object;
        row.object["flag"] = jv_string(flag.flag);
        row.object["where"] = jv_string(flag.where);
        row.object["detail"] = jv_string(flag.detail);
        flags.array.push_back(std::move(row));
    }
    out.object["flags"] = std::move(flags);

    JsonValue stages;
    stages.kind = JsonValue::Kind::Array;
    const std::vector<std::string>& params = setup.params();
    for (const StageReport& stage : report.stages) {
        stages.array.push_back(stage_json(stage, params));
    }
    out.object["stages"] = std::move(stages);

    JsonValue check;
    check.kind = JsonValue::Kind::Object;
    check.object["max_dk"] = number_or_null(report.compiled_check.max_dk);
    check.object["text"] = jv_string(report.compiled_check.text);
    out.object["compiled_check"] = std::move(check);
    out.object["exit_code"] = jv_int(report.exit_code);
    out.object["exposure_central"] = number_or_null(report.exposure_central);
    return dump_json(out);
}

JsonValue grid_state_json(const Grid& grid) {
    JsonValue out;
    out.kind = JsonValue::Kind::Object;
    JsonValue corners;
    corners.kind = JsonValue::Kind::Array;
    for (const Vec2& c : grid.corners) {
        JsonValue pair;
        pair.kind = JsonValue::Kind::Array;
        pair.array.push_back(jv_double(c[0]));
        pair.array.push_back(jv_double(c[1]));
        corners.array.push_back(std::move(pair));
    }
    out.object["corners"] = std::move(corners);
    JsonValue windows;
    windows.kind = JsonValue::Kind::Array;
    for (const Rect& rect : grid.windows) {
        JsonValue row;
        row.kind = JsonValue::Kind::Array;
        row.array.push_back(jv_int(rect.x0));
        row.array.push_back(jv_int(rect.y0));
        row.array.push_back(jv_int(rect.x1));
        row.array.push_back(jv_int(rect.y1));
        windows.array.push_back(std::move(row));
    }
    out.object["windows"] = std::move(windows);
    JsonValue inside;
    inside.kind = JsonValue::Kind::Array;
    for (bool value : grid.inside) inside.array.push_back(jv_bool(value));
    out.object["inside"] = std::move(inside);
    out.object["status"] = jv_string(grid.status);
    const std::optional<std::string> block = grid.blocker();
    out.object["blocker"] = block ? jv_string(*block) : jv_null();
    out.object["degenerate"] = jv_bool(grid.degenerate);
    out.object["grey_ok"] = jv_bool(grid.grey_ok);
    return out;
}

}  // namespace

struct sc_chart_grid {
    std::unique_ptr<scancore::Grid> grid;
};

extern "C" {

int sc_analyse_chart(const char* frame_path, const char* frame_name,
                     const double* corners, double window,
                     const int* exclude, int exclude_count,
                     const char* setup_dir, const char* model_dir,
                     const char* engine_root, int threads,
                     sc_calibrate_progress_fn on_progress, void* progress_context,
                     sc_calibrate_cancel_fn cancel, void* cancel_context,
                     char** out_json) {
    if (out_json != nullptr) *out_json = nullptr;
    return guard(SC_ERR_INTERNAL, [&]() {
        if (out_json == nullptr) throw std::invalid_argument("out_json is null");
        if (frame_path == nullptr || frame_name == nullptr || corners == nullptr ||
            setup_dir == nullptr || model_dir == nullptr || engine_root == nullptr) {
            throw std::invalid_argument("null argument");
        }
        if (exclude_count < 0) throw std::invalid_argument("negative exclude count");
        if (exclude_count > 0 && exclude == nullptr) {
            throw std::invalid_argument("exclude is null");
        }
        FrameImage image;
        read_frame_image(frame_path, image);
        ChartInput input;
        input.width = image.width;
        input.height = image.height;
        input.rgb = image.rgb.data();
        input.frame_name = frame_name;
        metadata_anchor(image.capture_metadata, input.has_roll_anchor, input.roll_anchor);
        input.corners = corners_from_doubles(corners);
        input.window = window;
        if (exclude_count > 0) {
            input.exclude.assign(exclude, exclude + exclude_count);
        }
        const RouteSetup setup = RouteSetup::load(setup_dir, engine_root);
        const ModelPack pack = load_model_pack(model_dir);
        ProgressCallback progress;
        if (on_progress != nullptr) {
            progress = [on_progress, progress_context](int k, int n, const std::string& text,
                                                       bool step) {
                on_progress(k, n, text.c_str(), step ? 1 : 0, progress_context);
            };
        }
        std::function<bool()> cancel_fn;
        if (cancel != nullptr) {
            cancel_fn = [cancel, cancel_context]() { return cancel(cancel_context) != 0; };
        }
        const std::size_t nthreads =
            threads > 0 ? static_cast<std::size_t>(threads) : scan_workers();
        ChartReport report;
        try {
            report = analyse_chart(input, pack, setup, engine_root, nthreads, progress,
                                   cancel_fn);
        } catch (const CalibrationCancelled& e) {
            throw CodedError(SC_ERR_CALIB_CANCELLED, e.what());
        } catch (const RouteAbort& e) {
            throw CodedError(SC_ERR_CALIB_VERDICT, e.what());
        } catch (const ChartError& e) {
            if (e.kind() == ChartError::Kind::Fail) {
                throw CodedError(SC_ERR_CALIB_VERDICT, e.what());
            }
            throw;
        }
        set_out_string(out_json, report_json(report, setup));
    });
}

int sc_chart_grid_default_corners(int width, int height, double* out_corners) {
    return guard(SC_ERR_INVALID, [&]() {
        if (out_corners == nullptr) throw std::invalid_argument("out_corners is null");
        const std::vector<Vec2> corners = Grid::default_corners(width, height);
        for (std::size_t i = 0; i < corners.size(); ++i) {
            out_corners[2 * i] = corners[i][0];
            out_corners[2 * i + 1] = corners[i][1];
        }
    });
}

int sc_chart_grid_open(const char* frame_path, const double* corners, double window,
                       sc_chart_grid** out_grid) {
    if (out_grid != nullptr) *out_grid = nullptr;
    return guard(SC_ERR_INVALID, [&]() {
        if (out_grid == nullptr) throw std::invalid_argument("out_grid is null");
        if (frame_path == nullptr || corners == nullptr)
            throw std::invalid_argument("null argument");
        FrameImage image;
        read_frame_image(frame_path, image);
        const ChartImage view{image.height, image.width, image.rgb.data()};
        std::unique_ptr<sc_chart_grid> handle(new sc_chart_grid());
        handle->grid = std::make_unique<Grid>(corners_from_doubles(corners), view, window);
        *out_grid = handle.release();
    });
}

int sc_chart_grid_from_pixels(const float* rgb, int height, int width,
                              const double* corners, double window,
                              sc_chart_grid** out_grid) {
    if (out_grid != nullptr) *out_grid = nullptr;
    return guard(SC_ERR_INVALID, [&]() {
        if (out_grid == nullptr) throw std::invalid_argument("out_grid is null");
        if (corners == nullptr) throw std::invalid_argument("corners is null");
        if (height <= 0 || width <= 0) throw std::invalid_argument("invalid image shape");
        if (rgb == nullptr) throw std::invalid_argument("rgb is null");
        const ChartImage view{height, width, rgb};
        std::unique_ptr<sc_chart_grid> handle(new sc_chart_grid());
        handle->grid = std::make_unique<Grid>(corners_from_doubles(corners), view, window);
        *out_grid = handle.release();
    });
}

void sc_chart_grid_close(sc_chart_grid* grid) { delete grid; }

int sc_chart_grid_set_corners(sc_chart_grid* grid, const double* corners) {
    return guard(SC_ERR_INVALID, [&]() {
        if (grid == nullptr || corners == nullptr)
            throw std::invalid_argument("null argument");
        grid->grid->corners = corners_from_doubles(corners);
        grid->grid->update();
    });
}

int sc_chart_grid_rotate(sc_chart_grid* grid) {
    return guard(SC_ERR_INVALID, [&]() {
        if (grid == nullptr) throw std::invalid_argument("grid is null");
        grid->grid->rotate();
    });
}

int sc_chart_grid_flip(sc_chart_grid* grid) {
    return guard(SC_ERR_INVALID, [&]() {
        if (grid == nullptr) throw std::invalid_argument("grid is null");
        grid->grid->flip();
    });
}

int sc_chart_grid_state(const sc_chart_grid* grid, char** out_json) {
    if (out_json != nullptr) *out_json = nullptr;
    return guard(SC_ERR_INVALID, [&]() {
        if (grid == nullptr || out_json == nullptr)
            throw std::invalid_argument("null argument");
        set_out_string(out_json, dump_json(grid_state_json(*grid->grid)));
    });
}

int sc_calibrate(const char* request_json,
                 sc_calibrate_progress_fn on_progress, void* progress_context,
                 sc_calibrate_cancel_fn cancel, void* cancel_context,
                 char** out_json) {
    if (out_json != nullptr) *out_json = nullptr;
    return guard(SC_ERR_INTERNAL, [&]() {
        if (request_json == nullptr || out_json == nullptr) {
            throw std::invalid_argument("null argument");
        }
        ProgressCallback progress;
        if (on_progress != nullptr) {
            progress = [on_progress, progress_context](int k, int n, const std::string& text, bool step) {
                int kind = step ? 1 : 0;
                if (k == -1) kind = 2;       // a say line
                else if (k == -2) kind = 3;  // chart_check.png point
                on_progress(k < 0 ? 0 : k, n, text.c_str(), kind, progress_context);
            };
        }
        std::function<bool()> cancel_fn;
        if (cancel != nullptr) {
            cancel_fn = [cancel, cancel_context]() { return cancel(cancel_context) != 0; };
        }
        try {
            const CalibrateRunResult result = run_calibrate_request(request_json, progress, cancel_fn);
            set_out_string(out_json, result.json);
        } catch (const CalibrationCancelled& e) {
            throw CodedError(SC_ERR_CALIB_CANCELLED, e.what());
        } catch (const RouteAbort& e) {
            throw CodedError(SC_ERR_CALIB_VERDICT, e.what());
        } catch (const ChartError& e) {
            if (e.kind() == ChartError::Kind::Fail) {
                throw CodedError(SC_ERR_CALIB_VERDICT, e.what());
            }
            const char* type = "RuntimeError";
            if (e.kind() == ChartError::Kind::ValueError) type = "ValueError";
            else if (e.kind() == ChartError::Kind::OverflowError) type = "OverflowError";
            else if (e.kind() == ChartError::Kind::LinAlgError) type = "LinAlgError";
            throw CodedError(SC_ERR_CALIB_EXCEPTION, std::string(type) + "\n" + e.what());
        }
    });
}

int sc_calibrate_render(const char* request_json, const float* pixels, int height, int width,
                        unsigned char* out_rgb8) {
    return guard(SC_ERR_RENDER, [&]() {
        if (request_json == nullptr) throw std::invalid_argument("request_json is null");
        if (height < 0 || width < 0) throw std::invalid_argument("invalid image shape");
        if (height > 0 && width > 0 && (pixels == nullptr || out_rgb8 == nullptr)) {
            throw std::invalid_argument("null pixel buffer");
        }
        render_calibrate_request(request_json, pixels, height, width, out_rgb8);
    });
}

}  // extern "C"
