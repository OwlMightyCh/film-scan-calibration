#include "scancore/roll.hpp"

#include <stdexcept>

namespace scancore {

Orientation::Orientation(bool mirror, int turns)
    : mirror_(mirror), turns_(((turns % 4) + 4) % 4) {}

Orientation Orientation::rotate_right() const {
    return Orientation(mirror_, turns_ + 1);
}

Orientation Orientation::rotate_left() const {
    return Orientation(mirror_, turns_ - 1);
}

Orientation Orientation::flip_h() const {
    return Orientation(!mirror_, -turns_);
}

Orientation Orientation::flip_v() const {
    return Orientation(!mirror_, 2 - turns_);
}

const std::string& Orientation::label() const {
    static const std::string kDefault = "Default";
    static const std::string kRight = "90\xC2\xB0 right";
    static const std::string k180 = "180\xC2\xB0";
    static const std::string kLeft = "90\xC2\xB0 left";
    static const std::string kFlippedH = "Flipped horizontally";
    static const std::string kLeftFlipped = "90\xC2\xB0 left \xC2\xB7 Flipped";
    static const std::string kFlippedV = "Flipped vertically";
    static const std::string kRightFlipped = "90\xC2\xB0 right \xC2\xB7 Flipped";
    if (mirror_) {
        switch (turns_) {
            case 0: return kDefault;
            case 1: return kRight;
            case 2: return k180;
            default: return kLeft;
        }
    }
    switch (turns_) {
        case 0: return kFlippedH;
        case 1: return kLeftFlipped;
        case 2: return kFlippedV;
        default: return kRightFlipped;
    }
}

JsonValue Orientation::to_request() const {
    JsonValue out;
    out.kind = JsonValue::Kind::Object;
    JsonValue mirror;
    mirror.kind = JsonValue::Kind::Bool;
    mirror.boolean = mirror_;
    JsonValue turns;
    turns.kind = JsonValue::Kind::Int;
    turns.integer = turns_;
    out.object["mirror"] = mirror;
    out.object["turns"] = turns;
    return out;
}

std::string Orientation::to_request_json() const {
    return dump_json(to_request());
}

namespace {

bool truthy(const JsonValue& v) {
    switch (v.kind) {
        case JsonValue::Kind::Null: return false;
        case JsonValue::Kind::Bool: return v.boolean;
        case JsonValue::Kind::Int: return v.integer != 0;
        case JsonValue::Kind::Double: return v.number != 0.0;
        case JsonValue::Kind::String: return !v.string.empty();
        case JsonValue::Kind::Array: return !v.array.empty();
        case JsonValue::Kind::Object: return !v.object.empty();
    }
    return false;
}

}  // namespace

Orientation Orientation::from_request(const JsonValue& request) {
    if (request.kind != JsonValue::Kind::Object) {
        throw std::invalid_argument("request must be an object");
    }
    const JsonValue* orientation = request.find("orientation");
    if (orientation != nullptr) {
        if (orientation->kind != JsonValue::Kind::Object) {
            throw std::invalid_argument("orientation must be an object");
        }
        const JsonValue* mirror = orientation->find("mirror");
        const JsonValue* turns = orientation->find("turns");
        if (mirror == nullptr || turns == nullptr) {
            throw std::invalid_argument("orientation needs 'mirror' and 'turns'");
        }
        if (mirror->kind != JsonValue::Kind::Bool) {
            throw std::invalid_argument("orientation 'mirror' must be a boolean");
        }
        if (turns->kind != JsonValue::Kind::Int) {
            throw std::invalid_argument("orientation 'turns' must be an integer");
        }
        const std::int64_t mod = turns->integer % 4;
        return Orientation(mirror->boolean, static_cast<int>((mod + 4) % 4));
    }
    const JsonValue* rotate = request.find("rotate");
    if (rotate != nullptr && truthy(*rotate)) {
        return Orientation(true, 2);
    }
    return Orientation(true, 0);
}

Orientation Orientation::from_request_json(const std::string& text) {
    return from_request(parse_json(text));
}

}  // namespace scancore
