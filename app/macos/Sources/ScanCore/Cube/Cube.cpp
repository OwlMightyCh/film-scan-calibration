#include "scancore/cube.hpp"

#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <fstream>
#include <sstream>
#include <stdexcept>

namespace scancore {
namespace {

bool is_space(char c) {
    return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f' || c == '\v';
}

std::vector<std::string> split_ws(const std::string& line) {
    std::vector<std::string> out;
    size_t i = 0;
    while (i < line.size()) {
        while (i < line.size() && is_space(line[i])) ++i;
        size_t start = i;
        while (i < line.size() && !is_space(line[i])) ++i;
        if (i > start) out.push_back(line.substr(start, i - start));
    }
    return out;
}

// Python float(): accepts a numeric token span with optional sign, exponent,
// inf and nan. Returns false when the token does not parse completely.
bool parse_python_float(const std::string& token, double* out) {
    if (token.empty()) return false;
    if (is_space(token.back())) return false;
    char* end = nullptr;
    errno = 0;
    double v = std::strtod(token.c_str(), &end);
    if (end != token.c_str() + token.size()) return false;
    *out = v;
    return true;
}

std::vector<std::string> read_lines(const std::string& path) {
    std::ifstream in(path);
    if (!in) throw std::runtime_error("cannot open cube file: " + path);
    std::string text((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
    std::vector<std::string> lines;
    size_t start = 0;
    while (start <= text.size()) {
        size_t nl = text.find('\n', start);
        if (nl == std::string::npos) {
            if (start < text.size()) lines.push_back(text.substr(start));
            break;
        }
        lines.push_back(text.substr(start, nl - start));
        start = nl + 1;
    }
    return lines;
}

// Comment-header corridor pattern: r"scanner density\s*/\s*([0-9]+(?:\.[0-9]+)?)".
bool find_corridor(const std::string& line, double* out) {
    static const char kNeedle[] = "scanner density";
    size_t pos = line.find(kNeedle);
    if (pos == std::string::npos) return false;
    size_t i = pos + sizeof(kNeedle) - 1;
    while (i < line.size() && is_space(line[i])) ++i;
    if (i >= line.size() || line[i] != '/') return false;
    ++i;
    while (i < line.size() && is_space(line[i])) ++i;
    size_t start = i;
    while (i < line.size() && line[i] >= '0' && line[i] <= '9') ++i;
    if (i == start) return false;
    if (i < line.size() && line[i] == '.') {
        size_t dot = i;
        ++i;
        size_t frac = i;
        while (i < line.size() && line[i] >= '0' && line[i] <= '9') ++i;
        if (i == frac) i = dot;
    }
    *out = std::strtod(line.substr(start, i - start).c_str(), nullptr);
    return true;
}

}  // namespace

int cube_size(const std::string& path) {
    std::ifstream in(path);
    if (!in) throw std::runtime_error("cannot open cube file: " + path);
    std::string line;
    while (std::getline(in, line)) {
        if (!line.empty() && line.back() == '\r') line.pop_back();
        if (line.rfind("LUT_3D_SIZE", 0) == 0) {
            std::vector<std::string> parts = split_ws(line);
            if (parts.size() < 2) throw std::runtime_error("bad LUT_3D_SIZE in " + path);
            return std::atoi(parts[1].c_str());
        }
    }
    throw std::runtime_error("no LUT_3D_SIZE in " + path);
}

Cube read_cube(const std::string& path) {
    std::vector<std::string> lines = read_lines(path);
    Cube cube;
    bool have_size = false;
    bool scanning_header = true;
    std::vector<double> payload;
    for (const std::string& raw : lines) {
        std::string line = raw;
        if (!line.empty() && line.back() == '\r') line.pop_back();
        if (scanning_header) {
            if (!line.empty() && line[0] == '#') {
                double value = 0.0;
                if (!cube.has_corridor && find_corridor(line, &value)) {
                    cube.has_corridor = true;
                    cube.corridor = value;
                }
            } else {
                scanning_header = false;
            }
        }
        if (!have_size && line.rfind("LUT_3D_SIZE", 0) == 0) {
            std::vector<std::string> parts = split_ws(line);
            if (parts.size() < 2) throw std::runtime_error("bad LUT_3D_SIZE in " + path);
            cube.size = std::atoi(parts[1].c_str());
            have_size = true;
        }
        std::vector<std::string> parts = split_ws(line);
        if (parts.size() == 3) {
            double rgb[3];
            if (parse_python_float(parts[0], &rgb[0]) &&
                parse_python_float(parts[1], &rgb[1]) &&
                parse_python_float(parts[2], &rgb[2])) {
                payload.push_back(rgb[0]);
                payload.push_back(rgb[1]);
                payload.push_back(rgb[2]);
            }
        }
    }
    if (!have_size || cube.size < 2) throw std::runtime_error("no LUT_3D_SIZE in " + path);
    size_t expected = static_cast<size_t>(cube.size) * cube.size * cube.size * 3;
    if (payload.size() != expected) {
        std::ostringstream msg;
        msg << "Unexpected cube payload in " << path << ": " << payload.size() / 3 << " rows";
        throw std::runtime_error(msg.str());
    }
    cube.table = std::move(payload);
    return cube;
}

void tetralerp_unit(const Cube& cube, const double* pts, size_t n, double* out) {
    const int size = cube.size;
    if (size < 2) throw std::runtime_error("cube size below 2");
    const double scale = static_cast<double>(size - 1);
    for (size_t p = 0; p < n; ++p) {
        const double* rgb = pts + 3 * p;
        int index[3];
        double fraction[3];
        for (int c = 0; c < 3; ++c) {
            double clipped = std::min(std::max(rgb[c], 0.0), 1.0);
            double x = clipped * scale;
            int cell = static_cast<int>(std::floor(x));
            if (cell > size - 2) cell = size - 2;
            if (cell < 0) cell = 0;
            index[c] = cell;
            fraction[c] = x - cell;
        }
        // Stable descending order of the three fractions (np.argsort(-fraction)).
        int order[3] = {0, 1, 2};
        for (int i = 1; i < 3; ++i) {
            int key = order[i];
            int j = i - 1;
            while (j >= 0 && fraction[order[j]] < fraction[key]) {
                order[j + 1] = order[j];
                --j;
            }
            order[j + 1] = key;
        }
        const double sf[3] = {fraction[order[0]], fraction[order[1]], fraction[order[2]]};
        auto at = [&](int sx, int sy, int sz, int channel) -> double {
            size_t idx = (static_cast<size_t>(index[0] + sx) +
                          static_cast<size_t>(size) * (static_cast<size_t>(index[1] + sy) +
                                                       static_cast<size_t>(size) * static_cast<size_t>(index[2] + sz))) *
                             3 +
                         static_cast<size_t>(channel);
            return cube.table[idx];
        };
        double acc[3];
        for (int c = 0; c < 3; ++c) acc[c] = (1.0 - sf[0]) * at(0, 0, 0, c);
        int step[3] = {0, 0, 0};
        for (int k = 0; k < 3; ++k) {
            step[order[k]] = 1;
            double weight = sf[k] - (k < 2 ? sf[k + 1] : 0.0);
            for (int c = 0; c < 3; ++c) {
                acc[c] += weight * at(step[0], step[1], step[2], c);
            }
        }
        out[3 * p + 0] = acc[0];
        out[3 * p + 1] = acc[1];
        out[3 * p + 2] = acc[2];
    }
}

}  // namespace scancore
