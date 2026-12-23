#pragma once

#include <cstddef>
#include <string>
#include <vector>

namespace scancore {

// A parsed .cube in input-channel order: table[(x + size * (y + size * z)) * 3 + c]
// equals the Python array after reshape(size, size, size, 3).transpose(2, 1, 0, 3)
// (engine/common/lut.py:55).
struct Cube {
    int size = 0;
    std::vector<double> table;
    // Leading comment header: first "scanner density / <number>" match.
    bool has_corridor = false;
    double corridor = 0.0;
};

// LUT_3D_SIZE of a .cube.
int cube_size(const std::string& path);

// Parses a .cube: size, payload and corridor header.
Cube read_cube(const std::string& path);

// Six-tetrahedron interpolation on the unit cube (engine/common/lut.py:37).
// pts is n RGB triples; inputs are clipped to [0, 1] before the cell lookup.
// Ties in the fractional coordinates keep ascending channel order, as
// np.argsort(-fraction) does.
void tetralerp_unit(const Cube& cube, const double* pts, size_t n, double* out);

}  // namespace scancore
