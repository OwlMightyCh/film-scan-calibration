#include "scancore.h"

#include <cstdlib>
#include <string>

namespace {

thread_local std::string g_last_error;

constexpr const char* kVersion = "1.0.0";

}  // namespace

namespace scancore {
namespace api_detail {
void set_last_error(const std::string& message) { g_last_error = message; }
void clear_last_error() { g_last_error.clear(); }
const char* last_error_c_str() { return g_last_error.c_str(); }
}  // namespace api_detail
}  // namespace scancore

extern "C" {

const char* sc_version(void) { return kVersion; }

int sc_abi_version(void) { return SC_ABI_VERSION; }

const char* sc_last_error(void) { return scancore::api_detail::last_error_c_str(); }

void sc_free(void* pointer) { std::free(pointer); }

}  // extern "C"
