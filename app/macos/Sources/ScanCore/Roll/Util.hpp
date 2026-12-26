#pragma once

#include <cstdint>
#include <stdexcept>
#include <string>
#include <vector>

namespace scancore {
namespace rollutil {

// File-system failure carrying the Python OSError fields used in check texts.
struct PathError : std::runtime_error {
    int errnum = 0;
    std::string filename;
    PathError(int err, std::string name, const std::string& message = std::string());
};

// OSError.__str__ of a single-file operation: "[Errno N] text: 'name'".
std::string oserror_text(int errnum, const std::string& filename);
std::string oserror_text(const PathError& error);

std::string expand_user(const std::string& path);
// str(Path(path)): lexicographic normalisation only (no symlink resolution).
std::string path_str(const std::string& path);
// Path(str).expanduser() as a path string.
std::string expanded_path(const std::string& path);
// os.path.normpath.
std::string normpath(const std::string& path);
// os.path.abspath(str(Path(str(path)).expanduser())).
std::string normalised_absolute(const std::string& path);
// Path(str(path)).expanduser().resolve(): resolves symlinks, keeps missing
// tails. Throws PathError on failure.
std::string resolved_path(const std::string& path);

std::string base_name(const std::string& path);
std::string dir_name(const std::string& path);
std::string join_path(const std::string& dir, const std::string& name);
// Path.suffix / Path.stem of a file name.
std::string suffix_of(const std::string& name);
std::string stem_of(const std::string& name);
std::string suffix_of_path(const std::string& path);
std::string stem_of_path(const std::string& path);
std::string lower_ascii(const std::string& text);
std::string upper_ascii(const std::string& text);

struct StatInfo {
    std::int64_t dev = 0;
    std::int64_t ino = 0;
    std::int64_t size = 0;
    std::int64_t mtime_ns = 0;
    bool regular = false;
    bool directory = false;
};
// stat(path); throws PathError on failure.
StatInfo stat_path(const std::string& path);
bool stat_if_exists(const std::string& path, StatInfo& out);
bool is_file_path(const std::string& path);
bool is_dir_path(const std::string& path);

// readdir names excluding "." and ".."; throws PathError on failure.
std::vector<std::string> list_dir(const std::string& dir);

std::string read_text_file(const std::string& path);
std::string sha256_file(const std::string& path);
void mkdir_parents(const std::string& dir);
bool unlink_if_exists(const std::string& path);

std::string home_dir();

}  // namespace rollutil
}  // namespace scancore
