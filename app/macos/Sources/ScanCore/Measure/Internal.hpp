#pragma once

#include <cstdint>
#include <string>
#include <vector>

#include "scancore/measure.hpp"

namespace scancore {
namespace measure_detail {

// Python-compatible numeric helpers.
double py_round(double x, int ndigits);
std::int64_t py_round_int(double x);
std::string py_float_repr(double x);
std::string py_str(const JsonValue& value);
bool py_float_parse(const std::string& text, double* out);
std::string py_repr_str(const std::string& text);
std::string py_format_g(double x);

double pairwise_sum(const double* values, std::size_t count);
double np_mean(const std::vector<double>& values);
double np_std(const std::vector<double>& values, int ddof);
double np_percentile_sorted(const std::vector<double>& sorted, double q);
double np_percentile(const std::vector<double>& values, double q);
// As np_percentile; reorders work.
double np_percentile_in_place(std::vector<double>& work, double q);
double np_interp(double x, const std::vector<double>& xp, const std::vector<double>& fp);
std::vector<double> np_linspace(double start, double stop, int num);

JsonValue j_null();
JsonValue j_bool(bool value);
JsonValue j_int(std::int64_t value);
JsonValue j_double(double value);
JsonValue j_str(const std::string& value);
const JsonValue* j_find(const JsonValue& obj, const std::string& key);
double j_number(const JsonValue& value);
bool has_merged_ext(const std::string& path);
std::string lower_ascii(std::string text);
std::string strip_ascii(const std::string& text);
std::string base_name(const std::string& path);
std::string resolve_path(const std::string& path);
// json.dumps-compatible output (Infinity/NaN, ensure_ascii escapes).
std::string dump_json_python(const JsonValue& value, int indent);
// Tiff ImageDescription (tag 270), nullopt when absent or unreadable.
std::optional<std::string> read_tiff_description(const std::string& path);
// Fixed Gaussian kernel and spread histogram.
const std::vector<double>& gauss_kernel();
std::vector<double> spread_histogram(const std::vector<double>& values,
                                     const std::vector<double>& edges);

}  // namespace measure_detail
}  // namespace scancore
