#pragma once

#include <string>

#include "scancore/roll.hpp"

namespace scancore {
namespace anchor_internal {

// JSON parser accepting Python's json.loads extensions (NaN, Infinity,
// -Infinity) on top of the Roll/Json.cpp grammar. Integer tokens stay Int
// when they fit int64; duplicate keys keep the last value, as Python dicts do.
JsonValue parse_json_python(const std::string& text);

// Python repr() of a float, including the fixed/scientific thresholds.
std::string python_float_repr(double value);
// Python repr() of a JSON value as its Python object (str, int, float, bool,
// None, list, dict).
std::string python_repr(const JsonValue& value);
// Python str() of a string with repr-style quoting.
std::string python_str_repr(const std::string& text);
// format(value, ".4g").
std::string python_format_g4(double value);

// json.dumps(value, sort_keys=True): default separators ", " and ": ",
// ensure_ascii=True, allow_nan=True, floats through python_float_repr.
std::string python_json_dumps(const JsonValue& value);

// True for Python truthiness of a JSON value (used for request["anchor"]).
bool json_truthy(const JsonValue& value);

}  // namespace anchor_internal
}  // namespace scancore
