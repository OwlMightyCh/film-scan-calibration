#pragma once

#include <dispatch/dispatch.h>
#include <sys/sysctl.h>

#include <algorithm>
#include <atomic>
#include <cstdlib>
#include <exception>
#include <mutex>

namespace scancore {

inline std::size_t scan_workers() {
    if (const char* text = std::getenv("SCANCORE_THREADS")) {
        char* end = nullptr;
        long n = std::strtol(text, &end, 10);
        if (n > 0 && !*end) return n;
    }
    static const int count = [] {
        int cores = 0;
        std::size_t size = sizeof(cores);
        sysctlbyname("hw.perflevel0.physicalcpu", &cores, &size, nullptr, 0);
        return std::max(1, cores - 2);
    }();
    return count;
}

template<class Fn>
void parallel_for(std::size_t count, const Fn& fn) {
    const auto workers = std::min(count, scan_workers());
    if (workers < 2) {
        for (std::size_t i = 0; i < count; ++i) fn(i);
        return;
    }
    struct Work {
        const Fn& fn;
        std::size_t count;
        std::atomic<std::size_t> next{0};
        std::mutex mutex;
        std::exception_ptr error;
    } work{fn, count, {}, {}, {}};
    dispatch_apply_f(workers, dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), &work,
                     [](void* context, std::size_t) {
        auto& w = *static_cast<Work*>(context);
        try {
            for (;;) {
                const auto i = w.next.fetch_add(1, std::memory_order_relaxed);
                if (i >= w.count) break;
                w.fn(i);
            }
        } catch (...) {
            w.next.store(w.count);
            std::lock_guard lock(w.mutex);
            if (!w.error) w.error = std::current_exception();
        }
    });
    if (work.error) std::rethrow_exception(work.error);
}

}  // namespace scancore
