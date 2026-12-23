#include "scancore/roll.hpp"

#include "Util.hpp"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <limits>
#include <stdexcept>

// The C ABI switch mirrored by preflight::tiff_captures (scancore_convert.h).
extern "C" int sc_tiff_captures_enabled = 1;

namespace scancore {
namespace preflight {

bool tiff_captures() { return sc_tiff_captures_enabled != 0; }

void set_tiff_captures(bool enabled) {
    sc_tiff_captures_enabled = enabled ? 1 : 0;
}

namespace {

using rollutil::PathError;

std::string join(const std::vector<std::string>& items, const std::string& sep) {
    std::string out;
    for (std::size_t i = 0; i < items.size(); ++i) {
        if (i > 0) out += sep;
        out += items[i];
    }
    return out;
}

std::vector<std::string> digit_runs(const std::string& text) {
    std::vector<std::string> runs;
    std::size_t i = 0;
    while (i < text.size()) {
        if (text[i] >= '0' && text[i] <= '9') {
            const std::size_t start = i;
            while (i < text.size() && text[i] >= '0' && text[i] <= '9') ++i;
            runs.push_back(text.substr(start, i - start));
        } else {
            ++i;
        }
    }
    return runs;
}

std::string normalise_digits(const std::string& digits) {
    std::size_t i = 0;
    while (i + 1 < digits.size() && digits[i] == '0') ++i;
    return digits.substr(i);
}

bool sort_key_less(const SortKey& a, const SortKey& b) {
    if (a.number.size() != b.number.size()) return a.number.size() < b.number.size();
    if (a.number != b.number) return a.number < b.number;
    return a.name < b.name;
}

std::int64_t parse_counter(const std::string& digits) {
    std::int64_t value = 0;
    for (char c : digits) {
        if (value > (std::numeric_limits<std::int64_t>::max() - (c - '0')) / 10) {
            throw std::runtime_error("frame counter out of range: " + digits);
        }
        value = value * 10 + (c - '0');
    }
    return value;
}

std::string pct_g(double value) {
    char buf[64];
    std::snprintf(buf, sizeof buf, "%g", value);
    return std::string(buf);
}

std::string integer_text(double value) {
    if (std::fabs(value) < 9.0e18) {
        return std::to_string(static_cast<long long>(value));
    }
    char buf[64];
    std::snprintf(buf, sizeof buf, "%.0f", value);
    return std::string(buf);
}

bool has_extension(const std::string& path, const std::vector<std::string>& exts) {
    const std::string suffix = rollutil::lower_ascii(rollutil::suffix_of_path(path));
    for (const std::string& ext : exts) {
        if (suffix == ext) return true;
    }
    return false;
}

std::string os_error(const PathError& error) {
    return rollutil::oserror_text(error);
}

}  // namespace

std::vector<std::string> raw_exts() {
    return std::vector<std::string>(std::begin(kRawExts), std::end(kRawExts));
}

std::vector<std::string> tiff_exts() {
    if (!tiff_captures()) return {};
    return std::vector<std::string>(std::begin(kTiffExts), std::end(kTiffExts));
}

std::vector<std::string> long_positions() {
    return std::vector<std::string>(std::begin(kLongPositions), std::end(kLongPositions));
}

bool SortKey::operator<(const SortKey& other) const {
    return sort_key_less(*this, other);
}

bool SortKey::operator==(const SortKey& other) const {
    return number == other.number && name == other.name;
}

SortKey sort_key(const std::string& path) {
    const std::string stem = rollutil::stem_of_path(path);
    const std::vector<std::string> runs = digit_runs(stem);
    SortKey key;
    key.number = runs.empty() ? std::string("1000000000000000000")
                              : normalise_digits(runs.back());
    key.name = rollutil::base_name(path);
    return key;
}

bool is_flat_frame(const std::string& path, const std::vector<std::string>& flats) {
    const std::string p = rollutil::resolved_path(path);
    for (const std::string& fp_raw : flats) {
        const std::string fp = rollutil::resolved_path(rollutil::expanded_path(fp_raw));
        if (fp == p) return true;
        const auto fp_stat = rollutil::stat_path(fp);
        const auto p_stat = rollutil::stat_path(p);
        if (fp_stat.size == p_stat.size) {
            const std::string fp_digest = rollutil::sha256_file(fp);
            const std::string p_digest = rollutil::sha256_file(p);
            if (fp_digest == p_digest) return true;
        }
    }
    return false;
}

std::vector<std::string> list_scan_frames(const std::string& in_dir,
                                          const std::vector<std::string>& exts,
                                          const std::vector<std::string>& flats) {
    const std::vector<std::string> names = rollutil::list_dir(in_dir);
    struct Entry {
        std::string path;
        SortKey key;
        std::size_t order;
    };
    std::vector<Entry> entries;
    for (std::size_t index = 0; index < names.size(); ++index) {
        const std::string& name = names[index];
        if (name.empty() || name[0] == '.') continue;
        const std::string path = rollutil::join_path(in_dir, name);
        if (!rollutil::is_file_path(path)) continue;
        if (!has_extension(path, exts)) continue;
        entries.push_back({path, sort_key(path), index});
    }
    std::sort(entries.begin(), entries.end(), [](const Entry& a, const Entry& b) {
        if (a.key == b.key) return a.order < b.order;
        return a.key < b.key;
    });
    std::vector<std::string> files;
    for (const Entry& entry : entries) files.push_back(entry.path);
    if (flats.empty()) return files;
    std::vector<bool> dropped(files.size(), false);
    for (std::size_t i = 0; i < files.size(); ++i) {
        dropped[i] = is_flat_frame(files[i], flats);
    }
    std::vector<std::string> kept;
    for (std::size_t i = 0; i < files.size(); ++i) {
        if (!dropped[i]) kept.push_back(files[i]);
    }
    return kept;
}

std::int64_t counter_stride(const std::vector<std::int64_t>& counters) {
    std::map<std::int64_t, int> counts;
    bool any = false;
    for (std::size_t i = 1; i < counters.size(); ++i) {
        const std::int64_t step = counters[i] - counters[i - 1];
        if (step > 0) {
            counts[step] += 1;
            any = true;
        }
    }
    if (!any) return 1;
    std::int64_t best = 0;
    int best_count = -1;
    for (const auto& item : counts) {
        if (item.second > best_count) {
            best = item.first;
            best_count = item.second;
        }
    }
    return best;
}

CounterGaps counter_gaps(const std::vector<std::string>& files,
                         const std::vector<std::int64_t>& counters) {
    CounterGaps out;
    out.stride = counter_stride(counters);
    const std::int64_t stride = out.stride;
    for (std::size_t i = 1; i < files.size(); ++i) {
        const std::string& prev = files[i - 1];
        const std::string& cur = files[i];
        const std::int64_t jump = counters[i] - counters[i - 1];
        if (jump == stride) continue;
        if (jump == 0) {
            out.problems.push_back(rollutil::base_name(prev) + " and " +
                                   rollutil::base_name(cur) + " share frame counter " +
                                   std::to_string(counters[i]) +
                                   ": two files for one capture");
            continue;
        }
        const int im = static_cast<int>(i % 3);
        std::string where;
        if (im == 0) {
            where = "at a triplet boundary, before triplet " +
                    std::to_string(i / 3 + 1);
        } else {
            const char rgb[] = "RGB";
            char from = rgb[im - 1];
            char to = rgb[im];
            where = "inside triplet " + std::to_string(i / 3 + 1) + ", between its " +
                    std::string(1, from) + " and " + std::string(1, to) + " files";
        }
        std::string what;
        if (jump > 0 && jump % stride == 0) {
            const std::int64_t missing = jump / stride - 1;
            what = std::to_string(missing) + " capture(s) skipped";
        } else {
            what = "jump of " + std::to_string(jump) +
                   " is not a multiple of the stride " + std::to_string(stride);
        }
        out.gaps.push_back(what + " between " + rollutil::base_name(prev) + " and " +
                           rollutil::base_name(cur) + " (" +
                           std::to_string(counters[i - 1]) + " -> " +
                           std::to_string(counters[i]) + "), " + where);
    }
    return out;
}

std::pair<std::vector<std::string>, std::vector<std::string>> last_three_as_flats(
    const std::vector<std::string>& files) {
    if (files.size() < 6) {
        throw std::runtime_error(
            "Only " + std::to_string(files.size()) +
            " frames: using the last three as flat frames leaves fewer than one "
            "R, G, B triplet. Nothing written.");
    }
    const std::size_t cut = files.size() - 3;
    return {{files.begin(), files.begin() + static_cast<std::ptrdiff_t>(cut)},
            {files.begin() + static_cast<std::ptrdiff_t>(cut), files.end()}};
}

std::vector<std::vector<std::string>> group_frames(
    const std::vector<std::string>& files, int per) {
    std::vector<std::vector<std::string>> groups;
    if (per <= 0) return groups;
    const std::size_t complete = files.size() / static_cast<std::size_t>(per);
    for (std::size_t i = 0; i < complete; ++i) {
        const std::size_t start = i * static_cast<std::size_t>(per);
        groups.emplace_back(files.begin() + static_cast<std::ptrdiff_t>(start),
                            files.begin() +
                                static_cast<std::ptrdiff_t>(start + per));
    }
    return groups;
}

std::optional<std::vector<int>> flat_positions(
    const std::vector<std::string>& all_files,
    const std::vector<std::string>& flat_paths) {
    std::vector<int> positions;
    for (const std::string& fp : flat_paths) {
        std::optional<int> found;
        std::string resolved;
        try {
            resolved = rollutil::resolved_path(fp);
        } catch (const PathError&) {
            resolved = rollutil::path_str(fp);
        }
        for (std::size_t i = 0; i < all_files.size(); ++i) {
            try {
                if (rollutil::resolved_path(all_files[i]) == resolved) {
                    found = static_cast<int>(i);
                    break;
                }
            } catch (const PathError&) {
                continue;
            }
        }
        if (!found) {
            bool aborted = false;
            try {
                for (std::size_t i = 0; i < all_files.size(); ++i) {
                    const auto p_stat = rollutil::stat_path(all_files[i]);
                    const auto fp_stat = rollutil::stat_path(fp);
                    if (p_stat.size == fp_stat.size) {
                        const std::string p_digest = rollutil::sha256_file(all_files[i]);
                        const std::string fp_digest = rollutil::sha256_file(fp);
                        if (p_digest == fp_digest) {
                            found = static_cast<int>(i);
                            break;
                        }
                    }
                }
            } catch (const PathError&) {
                aborted = true;
                found = std::nullopt;
            }
            (void)aborted;
        }
        if (!found) return std::nullopt;
        positions.push_back(*found);
    }
    return positions;
}

bool flat_is_one_set(const std::optional<std::vector<int>>& positions, int total,
                     bool long_set) {
    if (!positions || positions->size() != 3) return false;
    const std::vector<int>& pos = *positions;
    if (!(pos[0] <= pos[1] && pos[1] <= pos[2])) return false;
    const int start = pos[0];
    if (long_set) {
        return total % 6 == 3 && pos[0] == total - 3 && pos[1] == total - 2 &&
               pos[2] == total - 1;
    }
    return start % 3 == 0 && pos[0] == start && pos[1] == start + 1 &&
           pos[2] == start + 2;
}

std::vector<FrameSet> build_sets(
    const std::vector<std::string>& all_files,
    const std::vector<std::vector<std::string>>& frames,
    const std::optional<std::vector<std::string>>& flat_paths,
    const std::optional<std::vector<int>>& flat_positions) {
    std::map<std::string, int> index_by_path;
    for (std::size_t i = 0; i < all_files.size(); ++i) {
        try {
            index_by_path.emplace(rollutil::resolved_path(all_files[i]),
                                  static_cast<int>(i));
        } catch (const PathError&) {
        }
    }
    struct Entry {
        std::optional<int> key;
        SortKey sort_key;
        FrameSet set;
        std::size_t order;
    };
    std::vector<Entry> entries;
    for (std::size_t number = 0; number < frames.size(); ++number) {
        const auto& group = frames[number];
        std::optional<int> key;
        if (!group.empty()) {
            try {
                const auto it = index_by_path.find(rollutil::resolved_path(group[0]));
                if (it != index_by_path.end()) key = it->second;
            } catch (const PathError&) {
            }
        }
        SortKey sk;
        if (!group.empty()) {
            sk = sort_key(group[0]);
        } else {
            sk.number = "1000000000000000000";
            sk.name = "";
        }
        FrameSet set;
        set.files = group;
        set.flat = false;
        set.frame = static_cast<int>(number + 1);
        entries.push_back({key, sk, set, entries.size()});
    }
    if (flat_paths && flat_paths->size() == 3) {
        std::optional<int> key;
        if (flat_positions && !flat_positions->empty()) {
            key = flat_positions->front();
        } else {
            try {
                const auto it = index_by_path.find(rollutil::resolved_path((*flat_paths)[0]));
                if (it != index_by_path.end()) key = it->second;
            } catch (const PathError&) {
            }
        }
        FrameSet set;
        set.files = *flat_paths;
        set.flat = true;
        set.frame = std::nullopt;
        entries.push_back({key, sort_key((*flat_paths)[0]), set, entries.size()});
    }
    const int big = static_cast<int>(all_files.size()) + 1;
    std::sort(entries.begin(), entries.end(), [big](const Entry& a, const Entry& b) {
        const int ka = a.key ? *a.key : big;
        const int kb = b.key ? *b.key : big;
        if (ka != kb) return ka < kb;
        if (a.sort_key == b.sort_key) return a.order < b.order;
        return a.sort_key < b.sort_key;
    });
    std::vector<FrameSet> out;
    out.reserve(entries.size());
    for (auto& entry : entries) out.push_back(std::move(entry.set));
    return out;
}

std::vector<Check> flat_anchor_checks(const std::vector<FrameSet>& sets,
                                      std::optional<int> dmin_frame,
                                      std::optional<int> dmax_frame) {
    std::vector<Check> checks;
    std::vector<int> frame_numbers;
    std::optional<int> flat_position;
    for (std::size_t pos = 0; pos < sets.size(); ++pos) {
        const FrameSet& set = sets[pos];
        if (!set.flat && set.frame) frame_numbers.push_back(*set.frame);
        if (set.flat && !flat_position) flat_position = static_cast<int>(pos + 1);
    }
    const std::pair<const char*, std::optional<int>> anchors[] = {
        {"D-min", dmin_frame}, {"D-max", dmax_frame}};
    for (const auto& anchor : anchors) {
        if (!anchor.second) continue;
        const int number = *anchor.second;
        if (number <= 0) continue;
        if (std::find(frame_numbers.begin(), frame_numbers.end(), number) !=
            frame_numbers.end()) {
            continue;
        }
        if (flat_position && number == *flat_position) {
            checks.emplace_back("blocker", "flat_is_anchor",
                                "Frame " + std::to_string(number) +
                                    " is the flat: the flat cannot be " + anchor.first +
                                    ".",
                                number);
        }
    }
    return checks;
}

std::vector<Check> counter_checks(const std::vector<std::string>& files) {
    std::vector<Check> checks;
    std::vector<std::vector<std::string>> nums;
    bool all_have = true;
    for (const std::string& path : files) {
        nums.push_back(digit_runs(rollutil::stem_of_path(path)));
        if (nums.back().empty()) all_have = false;
    }
    if (files.size() < 2 || !all_have) return checks;
    std::vector<std::int64_t> counters;
    for (const auto& runs : nums) counters.push_back(parse_counter(runs.back()));
    bool all_same = true;
    for (std::size_t i = 1; i < counters.size(); ++i) {
        if (counters[i] != counters[0]) all_same = false;
    }
    if (all_same) return checks;
    const CounterGaps info = counter_gaps(files, counters);
    if (!info.problems.empty()) {
        checks.emplace_back("blocker", "repeated_counters", join(info.problems, "; "));
    }
    if (!info.gaps.empty()) {
        checks.emplace_back("warning", "counter_gaps",
                            "Frame counters break the roll's stride of " +
                                std::to_string(info.stride) + ": " +
                                join(info.gaps, "; "));
    }
    return checks;
}

Preflight check_folder(const std::string& in_dir_raw, const std::string& mode,
                       const FlatsArg& flats, bool long_set,
                       std::optional<int> dmin_frame,
                       std::optional<int> dmax_frame) {
    const std::string in_dir =
        rollutil::resolved_path(rollutil::expanded_path(in_dir_raw));
    std::vector<Check> checks;
    if (mode != "pixelshift" && mode != "superpixel") {
        checks.emplace_back("blocker", "unknown_mode",
                            "Unknown scan mode: " + mode);
        return Preflight{{}, {}, std::nullopt, checks, {}};
    }
    if (long_set && mode != "pixelshift") {
        checks.emplace_back("blocker", "long_set_superpixel",
                            "The long set is pixel-shift only (raw clip semantics).");
        return Preflight{{}, {}, std::nullopt, checks, {}};
    }
    std::vector<std::string> exts = raw_exts();
    if (mode == "pixelshift") {
        const auto tiffs = tiff_exts();
        exts.insert(exts.end(), tiffs.begin(), tiffs.end());
    }
    std::vector<std::string> all_files;
    try {
        all_files = list_scan_frames(in_dir, exts);
    } catch (const PathError& error) {
        checks.emplace_back("blocker", "folder_unreadable",
                            "Cannot read the scan folder: " + os_error(error));
        return Preflight{{}, {}, std::nullopt, checks, {}};
    }
    if (all_files.size() < 3) {
        checks.emplace_back("blocker", "too_few_files",
                            "Need at least 3 scan frames; found " +
                                std::to_string(all_files.size()) + ".");
        return Preflight{all_files, {}, std::nullopt, checks, {}};
    }

    std::optional<std::vector<std::string>> flat_paths;
    std::optional<std::vector<int>> flat_pos = {};
    std::vector<std::string> scan_files = all_files;
    if (flats.kind == FlatsArg::Kind::Last) {
        try {
            const auto split = last_three_as_flats(all_files);
            scan_files = split.first;
            flat_paths = split.second;
        } catch (const std::runtime_error& error) {
            checks.emplace_back("blocker", "flats_too_few", error.what());
            return Preflight{all_files, {}, std::nullopt, checks, {}};
        }
    } else if (flats.kind == FlatsArg::Kind::Invalid ||
               (flats.kind == FlatsArg::Kind::Paths && !flats.paths.empty())) {
        if (flats.kind != FlatsArg::Kind::Paths) {
            checks.emplace_back("blocker", "bad_flats",
                                "Flats must be 'last', a list of three, or null.");
            return Preflight{all_files, {}, std::nullopt, checks, {}};
        }
        std::vector<std::string> expanded;
        for (const std::string& p : flats.paths) {
            expanded.push_back(rollutil::expanded_path(p));
        }
        flat_paths = expanded;
        if (expanded.size() != 3) {
            checks.emplace_back("blocker", "bad_flats",
                                "Need exactly 3 flat frames (R, G, B).");
            return Preflight{all_files, {}, flat_paths, checks, {}};
        }
        bool missing = false;
        const char* channels = "RGB";
        for (std::size_t i = 0; i < 3; ++i) {
            if (!rollutil::is_file_path((*flat_paths)[i])) {
                checks.emplace_back("blocker", "flat_missing",
                                    std::string(1, channels[i]) +
                                        " flat frame is not a file: " + (*flat_paths)[i]);
                missing = true;
            }
        }
        if (missing) {
            return Preflight{all_files, {}, flat_paths, checks, {}};
        }
        flat_pos = flat_positions(all_files, *flat_paths);
        if (!flat_is_one_set(flat_pos, static_cast<int>(all_files.size()), long_set)) {
            checks.emplace_back(
                "blocker", "flat_not_a_set",
                "The flat frames are not one complete set of three captures in "
                "shooting order.");
            return Preflight{all_files, {}, flat_paths, checks, {}};
        }
        try {
            scan_files.clear();
            for (const std::string& p : all_files) {
                if (!is_flat_frame(p, *flat_paths)) scan_files.push_back(p);
            }
        } catch (const PathError& error) {
            checks.emplace_back("blocker", "flat_unreadable",
                                "Cannot compare a flat with the scan files: " +
                                    os_error(error));
            return Preflight{all_files, {}, flat_paths, checks, {}};
        }
    }

    if (flat_paths && scan_files.size() < 3) {
        const std::size_t count = scan_files.size();
        checks.emplace_back(
            "blocker", "too_few_after_flats",
            "Only " + std::to_string(count) + " scan " +
                (count == 1 ? "frame" : "frames") +
                " left after removing the flats; need at least 3.");
        return Preflight{scan_files, {}, flat_paths, checks, {}};
    }

    int blocked_before = 0;
    for (const Check& check : checks) {
        if (check.level == "blocker") ++blocked_before;
    }
    const int per = long_set ? 6 : 3;
    if (long_set) {
        const std::vector<std::string> tiff = tiff_exts();
        for (std::size_t i = 0; i < scan_files.size(); ++i) {
            if (has_extension(scan_files[i], tiff)) {
                checks.emplace_back(
                    "blocker", "long_set_tiff",
                    rollutil::base_name(scan_files[i]) +
                        ": TIFF input cannot take the long set.",
                    static_cast<int>(i / 6) + 1);
            }
        }
        const std::size_t remainder = scan_files.size() % 6;
        if (remainder) {
            checks.emplace_back(
                "blocker", "long_set_count",
                std::to_string(scan_files.size()) +
                    " scan frames is not a whole number of long-set frames (" +
                    std::to_string(remainder) + " left over).");
        }
    } else {
        const std::size_t remainder = scan_files.size() % 3;
        if (remainder) {
            checks.emplace_back(
                "blocker", "triplet_count",
                std::to_string(scan_files.size()) +
                    " scan frames is not a whole number of R, G, B triplets (" +
                    std::to_string(remainder) + " left over).");
        }
    }
    const auto counter_found = counter_checks(scan_files);
    checks.insert(checks.end(), counter_found.begin(), counter_found.end());
    const auto frames = group_frames(scan_files, per);
    const auto sets = build_sets(all_files, frames, flat_paths, flat_pos);
    const auto anchor_found = flat_anchor_checks(sets, dmin_frame, dmax_frame);
    checks.insert(checks.end(), anchor_found.begin(), anchor_found.end());
    int blockers_now = 0;
    for (const Check& check : checks) {
        if (check.level == "blocker") ++blockers_now;
    }
    if (blockers_now == blocked_before) {
        checks.emplace_back(
            "ok", "sequence_ok",
            std::to_string(frames.size()) +
                (frames.size() == 1 ? " frame, " : " frames, ") +
                std::to_string(scan_files.size()) +
                (scan_files.size() == 1 ? " capture" : " captures"));
    }
    return Preflight{scan_files, frames, flat_paths, checks, sets};
}

std::optional<double> exif_value(const ExifMap& exif, const std::string& path,
                                 const std::string& key) {
    const auto it = exif.find(path);
    if (it == exif.end()) return std::nullopt;
    std::optional<double> value;
    if (key == "exposure_s") {
        value = it->second.exposure_s;
    } else if (key == "iso") {
        value = it->second.iso;
    } else if (key == "f_number") {
        value = it->second.f_number;
    } else {
        return std::nullopt;
    }
    if (!value) return std::nullopt;
    if (!std::isfinite(*value)) return std::nullopt;
    return value;
}

std::string fmt_number(const std::optional<double>& value) {
    if (!value) return "-";
    const double v = *value;
    if (std::isfinite(v) && std::floor(v) == v) {
        return integer_text(v);
    }
    return pct_g(v);
}

std::string fmt_shutter(const std::optional<double>& seconds) {
    if (!seconds) return "-";
    const double value = *seconds;
    if (!std::isfinite(value) || value <= 0) return "-";
    if (value >= 1.0) return pct_g(value) + " s";
    const double denominator = 1.0 / value;
    const double rounded = std::nearbyint(denominator);
    if (rounded > 0 && std::fabs(denominator - rounded) < 1e-3) {
        if (rounded < 9.0e18) {
            return "1/" + std::to_string(static_cast<long long>(rounded)) + " s";
        }
        return "1/" + integer_text(rounded) + " s";
    }
    return pct_g(value) + " s";
}

std::string fmt_exposure(const std::string& key,
                         const std::optional<double>& value) {
    if (!value) return "-";
    if (key == "exposure_s") return fmt_shutter(value);
    if (key == "iso") return "ISO " + fmt_number(value);
    if (key == "f_number") return "f/" + fmt_number(value);
    return fmt_number(value);
}

std::string deviation_text(const std::string& key, const std::optional<double>& value,
                           const std::optional<double>& mode) {
    const std::string current = fmt_exposure(key, value);
    const std::string most = fmt_exposure(key, mode);
    if (key == "exposure_s") {
        return "shutter " + current + " differs from the roll's most common " + most +
               ".";
    }
    return current + " differs from the roll's most common " + most + ".";
}

std::vector<Check> check_exposures(const Preflight& pf, const ExifMap& exif,
                                   bool exiftool_missing) {
    const std::vector<std::string>& files = pf.files;
    if (files.empty()) return {};
    const bool long_set =
        !pf.frames.empty() && !pf.frames[0].empty() && pf.frames[0].size() == 6;
    std::vector<Check> checks;
    if (exiftool_missing) {
        checks.emplace_back("warning", "exiftool_missing",
                            "exiftool was not found: exposures cannot be read.");
        return checks;
    }
    bool all_empty = true;
    for (const std::string& path : files) {
        if (exif_value(exif, path, "exposure_s") || exif_value(exif, path, "iso") ||
            exif_value(exif, path, "f_number")) {
            all_empty = false;
            break;
        }
    }
    if (all_empty) {
        checks.emplace_back("warning", "exif_empty",
                            "exiftool returned no exposure data.");
        return checks;
    }
    const int per = long_set ? 6 : 3;
    const std::vector<std::string> long_names = long_positions();
    const char* short_names[3] = {"R", "G", "B"};
    const std::pair<std::string, std::string> attributes[] = {
        {"exposure_s", "shutter"}, {"iso", "ISO"}, {"f_number", "aperture"}};
    for (const auto& attribute : attributes) {
        const std::string& key = attribute.first;
        const std::string& label = attribute.second;
        for (int pos = 0; pos < per; ++pos) {
            std::vector<std::pair<int, double>> samples;
            for (std::size_t index = static_cast<std::size_t>(pos); index < files.size();
                 index += static_cast<std::size_t>(per)) {
                const auto value = exif_value(exif, files[index], key);
                if (value) {
                    samples.emplace_back(static_cast<int>(index), *value);
                }
            }
            if (samples.size() < 2) continue;
            std::vector<std::pair<double, int>> counts;
            for (const auto& sample : samples) {
                bool seen = false;
                for (auto& entry : counts) {
                    if (entry.first == sample.second) {
                        entry.second += 1;
                        seen = true;
                        break;
                    }
                }
                if (!seen) counts.emplace_back(sample.second, 1);
            }
            double mode = counts.front().first;
            int best = -1;
            for (const auto& entry : counts) {
                if (entry.second > best) {
                    best = entry.second;
                    mode = entry.first;
                }
            }
            if (counts.size() <= 1) continue;
            for (const auto& sample : samples) {
                if (sample.second == mode) continue;
                const int frame = sample.first / per + 1;
                const char* name = long_set ? long_names[static_cast<std::size_t>(pos)].c_str()
                                            : short_names[pos];
                checks.emplace_back(
                    "warning", rollutil::lower_ascii(label) + "_deviation",
                    "Frame " + std::to_string(frame) + " (" + name + "): " +
                        deviation_text(key, sample.second, mode),
                    frame);
            }
        }
    }
    if (long_set) {
        bool unknown = false;
        const int n = static_cast<int>(files.size());
        for (int start = 0; start < n - 5; start += 6) {
            for (int offset = 0; offset < 3; ++offset) {
                const std::string& normal = files[static_cast<std::size_t>(start + offset)];
                const std::string& longer =
                    files[static_cast<std::size_t>(start + 3 + offset)];
                const auto n_exp = exif_value(exif, normal, "exposure_s");
                const auto l_exp = exif_value(exif, longer, "exposure_s");
                if (!n_exp || !l_exp) {
                    unknown = true;
                } else if (*l_exp <= 1.5 * *n_exp) {
                    checks.emplace_back(
                        "blocker", "long_set_not_longer",
                        rollutil::base_name(longer) + " (" + fmt_shutter(l_exp) +
                            ") is not clearly longer than " + rollutil::base_name(normal) +
                            " (" + fmt_shutter(n_exp) +
                            "): long set shifted or missing.",
                        start / 6 + 1);
                }
            }
        }
        if (unknown) {
            checks.emplace_back(
                "warning", "long_set_exposure_unknown",
                "An EXIF exposure is missing; long/normal order could not be verified.");
        }
    }
    bool any_problem = false;
    for (const Check& check : checks) {
        if (check.level == "warning" || check.level == "blocker") {
            any_problem = true;
            break;
        }
    }
    if (!any_problem) {
        checks.emplace_back("ok", "exposures_ok", "Exposures match across the roll.");
    }
    return checks;
}

}  // namespace preflight
}  // namespace scancore
