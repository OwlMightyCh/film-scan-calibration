#include "Util.hpp"

#include <CommonCrypto/CommonDigest.h>

#include <cerrno>
#include <climits>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <dirent.h>
#include <fcntl.h>
#include <pwd.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>

namespace scancore {
namespace rollutil {

namespace {

std::string python_repr(const std::string& name) {
    bool has_single = name.find('\'') != std::string::npos;
    bool has_double = name.find('"') != std::string::npos;
    char quote = (has_single && !has_double) ? '"' : '\'';
    std::string out;
    out.push_back(quote);
    for (unsigned char c : name) {
        switch (c) {
            case '\\': out += "\\\\"; break;
            case '\n': out += "\\n"; break;
            case '\r': out += "\\r"; break;
            case '\t': out += "\\t"; break;
            case '\b': out += "\\x08"; break;
            case '\f': out += "\\x0c"; break;
            default:
                if (c == static_cast<unsigned char>(quote)) {
                    out.push_back('\\');
                    out.push_back(static_cast<char>(c));
                } else if (c < 0x20 || c == 0x7f) {
                    char buf[8];
                    std::snprintf(buf, sizeof buf, "\\x%02x", c);
                    out += buf;
                } else {
                    out.push_back(static_cast<char>(c));
                }
        }
    }
    out.push_back(quote);
    return out;
}

}  // namespace

PathError::PathError(int err, std::string name, const std::string& message)
    : std::runtime_error(message.empty() ? std::string(std::strerror(err)) : message),
      errnum(err),
      filename(std::move(name)) {}

std::string oserror_text(int errnum, const std::string& filename) {
    const char* text = std::strerror(errnum);
    return "[Errno " + std::to_string(errnum) + "] " +
           (text ? std::string(text) : std::string("Unknown error")) + ": " +
           python_repr(filename);
}

std::string oserror_text(const PathError& error) {
    return oserror_text(error.errnum, error.filename);
}

std::string home_dir() {
    const char* home = std::getenv("HOME");
    return home ? std::string(home) : std::string();
}

std::string expand_user(const std::string& path) {
    if (path.empty() || path[0] != '~') {
        return path;
    }
    if (path.size() == 1 || path[1] == '/') {
        const std::string home = home_dir();
        if (!home.empty()) {
            return home + path.substr(1);
        }
        return path;
    }
    const std::size_t slash = path.find('/');
    const std::string user = path.substr(1, slash == std::string::npos ? slash : slash - 1);
    if (passwd* pw = getpwnam(user.c_str())) {
        std::string home = pw->pw_dir ? pw->pw_dir : "";
        if (!home.empty()) {
            return slash == std::string::npos ? home : home + path.substr(slash);
        }
    }
    return path;
}

std::string path_str(const std::string& path) {
    if (path.empty()) {
        return ".";
    }
    const bool double_lead = path.size() >= 2 && path[0] == '/' && path[1] == '/' &&
                             !(path.size() >= 3 && path[2] == '/');
    std::vector<std::string> parts;
    std::size_t i = 0;
    while (i < path.size()) {
        while (i < path.size() && path[i] == '/') {
            ++i;
        }
        std::size_t start = i;
        while (i < path.size() && path[i] != '/') {
            ++i;
        }
        if (i > start) {
            const std::string part = path.substr(start, i - start);
            if (part != ".") {
                parts.push_back(part);
            }
        }
    }
    std::string out;
    if (path[0] == '/') {
        out = double_lead ? "//" : "/";
    }
    for (std::size_t k = 0; k < parts.size(); ++k) {
        if (k > 0) {
            out.push_back('/');
        }
        out += parts[k];
    }
    if (out.empty()) {
        return path[0] == '/' ? std::string("/") : std::string(".");
    }
    return out;
}

std::string expanded_path(const std::string& path) {
    return path_str(expand_user(path));
}

std::string normpath(const std::string& path) {
    if (path.empty()) {
        return ".";
    }
    const bool double_lead = path.size() >= 2 && path[0] == '/' && path[1] == '/' &&
                             !(path.size() >= 3 && path[2] == '/');
    const bool absolute = path[0] == '/';
    std::vector<std::string> parts;
    std::size_t i = 0;
    while (i < path.size()) {
        while (i < path.size() && path[i] == '/') {
            ++i;
        }
        std::size_t start = i;
        while (i < path.size() && path[i] != '/') {
            ++i;
        }
        if (i > start) {
            const std::string part = path.substr(start, i - start);
            if (part == ".") {
                continue;
            }
            if (part == "..") {
                if (!parts.empty() && parts.back() != "..") {
                    parts.pop_back();
                } else if (!absolute) {
                    parts.push_back(part);
                }
                continue;
            }
            parts.push_back(part);
        }
    }
    std::string out;
    if (absolute) {
        out = double_lead ? "//" : "/";
    }
    for (std::size_t k = 0; k < parts.size(); ++k) {
        if (k > 0) {
            out.push_back('/');
        }
        out += parts[k];
    }
    if (out.empty()) {
        return absolute ? (double_lead ? "//" : "/") : ".";
    }
    return out;
}

std::string normalised_absolute(const std::string& path) {
    std::string expanded = expanded_path(path);
    if (expanded.empty() || expanded[0] != '/') {
        char buf[4096];
        if (!::getcwd(buf, sizeof buf)) {
            throw PathError(errno, path);
        }
        expanded = join_path(buf, expanded);
    }
    return normpath(expanded);
}

std::string resolved_path(const std::string& path) {
    std::string expanded = path_str(path);
    if (expanded.empty() || expanded[0] != '/') {
        char buf[4096];
        if (!::getcwd(buf, sizeof buf)) {
            throw PathError(errno, path);
        }
        expanded = join_path(buf, expanded);
    }
    expanded = path_str(expanded);
    char resolved[PATH_MAX];
    if (::realpath(expanded.c_str(), resolved) != nullptr) {
        return std::string(resolved);
    }
    const int err = errno;
    if (err == ELOOP) {
        throw PathError(err, expanded);
    }
    // Missing tail: resolve the longest existing prefix, then apply the rest.
    std::vector<std::string> parts;
    {
        std::size_t i = 0;
        while (i < expanded.size()) {
            while (i < expanded.size() && expanded[i] == '/') ++i;
            std::size_t start = i;
            while (i < expanded.size() && expanded[i] != '/') ++i;
            if (i > start) parts.push_back(expanded.substr(start, i - start));
        }
    }
    std::string prefix;
    std::size_t k = 0;
    for (; k < parts.size(); ++k) {
        const std::string candidate = prefix + "/" + parts[k];
        if (::realpath(candidate.c_str(), resolved) != nullptr) {
            prefix = resolved;
        } else {
            break;
        }
    }
    if (k == 0) {
        prefix = "";
    }
    std::string out = prefix;
    for (; k < parts.size(); ++k) {
        const std::string& part = parts[k];
        if (part == ".") continue;
        if (part == "..") {
            const std::size_t slash = out.rfind('/');
            out = (slash == std::string::npos) ? std::string() : out.substr(0, slash);
            continue;
        }
        out += "/" + part;
    }
    return out.empty() ? std::string("/") : out;
}

std::string base_name(const std::string& path) {
    std::string p = path;
    while (p.size() > 1 && p.back() == '/') {
        p.pop_back();
    }
    const std::size_t slash = p.rfind('/');
    return slash == std::string::npos ? p : p.substr(slash + 1);
}

std::string dir_name(const std::string& path) {
    std::string p = path;
    while (p.size() > 1 && p.back() == '/') {
        p.pop_back();
    }
    const std::size_t slash = p.rfind('/');
    if (slash == std::string::npos) {
        return ".";
    }
    if (slash == 0) {
        return "/";
    }
    return p.substr(0, slash);
}

std::string join_path(const std::string& dir, const std::string& name) {
    if (dir.empty()) {
        return name;
    }
    if (dir.back() == '/') {
        return dir + name;
    }
    return dir + "/" + name;
}

std::string suffix_of(const std::string& name) {
    // Path(name) on a concrete name: trailing dot and leading dot have no
    // suffix. A dot at index > 0 with characters after it is the suffix.
    const std::size_t dot = name.rfind('.');
    if (dot == std::string::npos || dot == 0 || dot + 1 >= name.size()) {
        return "";
    }
    return name.substr(dot);
}

std::string stem_of(const std::string& name) {
    const std::string suffix = suffix_of(name);
    return suffix.empty() ? name : name.substr(0, name.size() - suffix.size());
}

std::string suffix_of_path(const std::string& path) {
    return suffix_of(base_name(path));
}

std::string stem_of_path(const std::string& path) {
    return stem_of(base_name(path));
}

std::string lower_ascii(const std::string& text) {
    std::string out = text;
    for (char& c : out) {
        if (c >= 'A' && c <= 'Z') c = static_cast<char>(c - 'A' + 'a');
    }
    return out;
}

std::string upper_ascii(const std::string& text) {
    std::string out = text;
    for (char& c : out) {
        if (c >= 'a' && c <= 'z') c = static_cast<char>(c - 'a' + 'A');
    }
    return out;
}

StatInfo stat_path(const std::string& path) {
    struct stat st;
    if (::stat(path.c_str(), &st) != 0) {
        throw PathError(errno, path);
    }
    StatInfo info;
    info.dev = static_cast<std::int64_t>(st.st_dev);
    info.ino = static_cast<std::int64_t>(st.st_ino);
    info.size = static_cast<std::int64_t>(st.st_size);
    info.mtime_ns = static_cast<std::int64_t>(st.st_mtimespec.tv_sec) * 1000000000LL +
                    static_cast<std::int64_t>(st.st_mtimespec.tv_nsec);
    info.regular = S_ISREG(st.st_mode);
    info.directory = S_ISDIR(st.st_mode);
    return info;
}

bool stat_if_exists(const std::string& path, StatInfo& out) {
    struct stat st;
    if (::stat(path.c_str(), &st) != 0) {
        return false;
    }
    out.dev = static_cast<std::int64_t>(st.st_dev);
    out.ino = static_cast<std::int64_t>(st.st_ino);
    out.size = static_cast<std::int64_t>(st.st_size);
    out.mtime_ns = static_cast<std::int64_t>(st.st_mtimespec.tv_sec) * 1000000000LL +
                   static_cast<std::int64_t>(st.st_mtimespec.tv_nsec);
    out.regular = S_ISREG(st.st_mode);
    out.directory = S_ISDIR(st.st_mode);
    return true;
}

bool is_file_path(const std::string& path) {
    StatInfo info;
    return stat_if_exists(path, info) && info.regular;
}

bool is_dir_path(const std::string& path) {
    StatInfo info;
    return stat_if_exists(path, info) && info.directory;
}

std::vector<std::string> list_dir(const std::string& dir) {
    DIR* handle = ::opendir(dir.c_str());
    if (!handle) {
        throw PathError(errno, dir);
    }
    std::vector<std::string> names;
    errno = 0;
    while (dirent* entry = ::readdir(handle)) {
        const char* name = entry->d_name;
        if (std::strcmp(name, ".") == 0 || std::strcmp(name, "..") == 0) {
            continue;
        }
        names.emplace_back(name);
        errno = 0;
    }
    const int err = errno;
    ::closedir(handle);
    if (err != 0) {
        throw PathError(err, dir);
    }
    return names;
}

std::string read_text_file(const std::string& path) {
    std::FILE* file = std::fopen(path.c_str(), "rb");
    if (!file) {
        throw PathError(errno, path);
    }
    std::string out;
    char buffer[1 << 16];
    for (;;) {
        const std::size_t got = std::fread(buffer, 1, sizeof buffer, file);
        if (got > 0) {
            out.append(buffer, got);
        }
        if (got < sizeof buffer) {
            if (std::ferror(file)) {
                const int err = errno ? errno : EIO;
                std::fclose(file);
                throw PathError(err, path);
            }
            break;
        }
    }
    std::fclose(file);
    return out;
}

std::string sha256_file(const std::string& path) {
    std::FILE* file = std::fopen(path.c_str(), "rb");
    if (!file) {
        throw PathError(errno, path);
    }
    CC_SHA256_CTX ctx;
    CC_SHA256_Init(&ctx);
    std::vector<unsigned char> buffer(1 << 20);
    for (;;) {
        const std::size_t got = std::fread(buffer.data(), 1, buffer.size(), file);
        if (got > 0) {
            CC_SHA256_Update(&ctx, buffer.data(), static_cast<CC_LONG>(got));
        }
        if (got < buffer.size()) {
            if (std::ferror(file)) {
                const int err = errno ? errno : EIO;
                std::fclose(file);
                throw PathError(err, path);
            }
            break;
        }
    }
    std::fclose(file);
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &ctx);
    char hex[CC_SHA256_DIGEST_LENGTH * 2 + 1];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; ++i) {
        std::snprintf(hex + i * 2, 3, "%02x", digest[i]);
    }
    return std::string(hex, CC_SHA256_DIGEST_LENGTH * 2);
}

void mkdir_parents(const std::string& dir) {
    if (dir.empty() || dir == "/" || dir == ".") {
        return;
    }
    StatInfo info;
    if (stat_if_exists(dir, info)) {
        if (info.directory) {
            return;
        }
        throw PathError(EEXIST, dir);
    }
    const std::string parent = dir_name(dir);
    if (parent != dir) {
        mkdir_parents(parent);
    }
    if (::mkdir(dir.c_str(), 0777) != 0) {
        const int err = errno;
        if (err == EEXIST && is_dir_path(dir)) {
            return;
        }
        throw PathError(err, dir);
    }
}

bool unlink_if_exists(const std::string& path) {
    return ::unlink(path.c_str()) == 0;
}

}  // namespace rollutil
}  // namespace scancore
