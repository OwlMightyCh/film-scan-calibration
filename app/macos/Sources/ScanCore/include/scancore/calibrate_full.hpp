#pragma once

#include <functional>
#include <string>

#include "scancore/fit_stages.hpp"

namespace scancore {

struct CalibrateRunResult {
    std::string json;
};

// Runs one calibration request (see scancore_calibrate.h) and returns the
// ordered result JSON. Throws CalibrationCancelled, RouteAbort/ChartError::Fail
// and std::invalid_argument for request problems.
CalibrateRunResult run_calibrate_request(const std::string& request_json,
                                         const ProgressCallback& progress,
                                         const std::function<bool()>& cancel);

// Preview render to 8-bit RGB (see scancore_calibrate.h).
int render_calibrate_request(const std::string& request_json, const float* pixels,
                             int height, int width, unsigned char* out_rgb8);

}  // namespace scancore
