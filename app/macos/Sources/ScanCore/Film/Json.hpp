#pragma once

#include <map>
#include <string>
#include <vector>

namespace scancore {
namespace json {

struct Value {
    enum class Kind { Null, Bool, Number, String, Array, Object };
    Kind kind = Kind::Null;
    bool boolean = false;
    double number = 0.0;
    std::string string;
    std::vector<Value> array;
    std::map<std::string, Value> object;

    bool is_null() const { return kind == Kind::Null; }
    bool is_object() const { return kind == Kind::Object; }
    bool is_number() const { return kind == Kind::Number; }
    bool is_string() const { return kind == Kind::String; }
    bool is_array() const { return kind == Kind::Array; }
    bool contains(const std::string& key) const;
    const Value& at(const std::string& key) const;
};

// Parses one JSON document; throws std::runtime_error on malformed input.
Value parse(const std::string& text);

}  // namespace json
}  // namespace scancore
