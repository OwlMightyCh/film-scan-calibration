#pragma once

#include <cstdint>
#include <string>

namespace scancore {

// Writes a ZIP-compressed scanline OpenEXR (16 scanlines per block, zlib
// reorder/predictor as the reader undo_zip expects) with half-float RGB
// channels and the header OpenEXR.File writes for merge_triplet
// (raw_to_exr_personal.py:1156):
//   capture_metadata   string       the description JSON
//   channels           chlist       B, G, R (HALF, sampling 1, 1)
//   compression        compression  3 (ZIP)
//   dataWindow         box2i        0 0 width-1 height-1
//   displayWindow      box2i        0 0 width-1 height-1
//   lineOrder          lineOrder    0 (INCREASING_Y)
//   pixelAspectRatio   float        1.0
//   screenWindowCenter v2f          0 0
//   screenWindowWidth  float        1.0
//   type               string       "scanlineimage"
// half_rgb holds height x width x 3 binary16 bits, RGB interleaved.
// threads is the worker count for block compression (caller's budget);
// values below 1 mean one worker.
void write_exr_half_rgb(const std::string& path, const std::uint16_t* half_rgb,
                        int height, int width, const std::string& capture_metadata,
                        int threads);

}  // namespace scancore
