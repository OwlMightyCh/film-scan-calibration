#include "Common.hpp"

#include <functional>
#include <stdexcept>
#include <string>

#include "scancore/calibrate.hpp"
#include "scancore/minilab.hpp"
#include "scancore_calibrate.h"

namespace {

using namespace scancore;
using namespace scancore::api_detail;

}  // namespace

extern "C" int scancore_minilab_calibrate(const char* request_json,
                                          sc_calibrate_progress_fn on_progress,
                                          void* progress_context,
                                          sc_calibrate_cancel_fn cancel,
                                          void* cancel_context,
                                          char** out_json) {
    if (out_json != nullptr) *out_json = nullptr;
    return guard(SC_ERR_INTERNAL, [&]() {
        if (request_json == nullptr || out_json == nullptr) {
            throw std::invalid_argument("null argument");
        }
        (void)on_progress;
        (void)progress_context;
        std::function<void()> cancel_fn;
        if (cancel != nullptr) {
            cancel_fn = [cancel, cancel_context]() {
                if (cancel(cancel_context) != 0) throw CalibrationCancelled();
            };
        }
        try {
            const std::string json = run_minilab_request(request_json, cancel_fn);
            set_out_string(out_json, json);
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
