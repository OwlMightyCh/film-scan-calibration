#include "scancore/frame_cache.hpp"

#include "PythonJson.hpp"

#include <zlib.h>

#include <cerrno>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

namespace scancore {
namespace {

constexpr std::size_t kFixedHeader = 72;
constexpr std::size_t kMaxHeaderBytes = 64u * 1024u * 1024u;

void put_u32(std::vector<std::uint8_t>& out, std::size_t offset, std::uint32_t value) {
    for (int i = 0; i < 4; ++i) {
        out[offset + static_cast<std::size_t>(i)] =
            static_cast<std::uint8_t>((value >> (8 * i)) & 0xffu);
    }
}

void put_u64(std::vector<std::uint8_t>& out, std::size_t offset, std::uint64_t value) {
    for (int i = 0; i < 8; ++i) {
        out[offset + static_cast<std::size_t>(i)] =
            static_cast<std::uint8_t>((value >> (8 * i)) & 0xffu);
    }
}

std::uint32_t get_u32(const std::uint8_t* data, std::size_t offset) {
    std::uint32_t value = 0;
    for (int i = 0; i < 4; ++i) {
        value |= static_cast<std::uint32_t>(data[offset + static_cast<std::size_t>(i)])
                 << (8 * i);
    }
    return value;
}

std::uint64_t get_u64(const std::uint8_t* data, std::size_t offset) {
    std::uint64_t value = 0;
    for (int i = 0; i < 8; ++i) {
        value |= static_cast<std::uint64_t>(data[offset + static_cast<std::size_t>(i)])
                 << (8 * i);
    }
    return value;
}

std::uint64_t align_up(std::uint64_t value, std::uint64_t alignment) {
    return ((value + alignment - 1) / alignment) * alignment;
}

std::string encode_attributes(const std::map<std::string, std::string>& attributes) {
    JsonValue object;
    object.kind = JsonValue::Kind::Object;
    for (const auto& item : attributes) {
        JsonValue value;
        value.kind = JsonValue::Kind::String;
        value.string = item.second;
        object.object[item.first] = std::move(value);
    }
    return anchor_internal::python_json_dumps(object);
}

std::map<std::string, std::string> decode_attributes(const std::string& text) {
    JsonValue parsed;
    try {
        parsed = anchor_internal::parse_json_python(text);
    } catch (const std::exception& exc) {
        throw FrameCacheError(std::string("bad frame cache attributes: ") + exc.what());
    }
    if (parsed.kind != JsonValue::Kind::Object) {
        throw FrameCacheError("bad frame cache attributes: not an object");
    }
    std::map<std::string, std::string> out;
    for (const auto& item : parsed.object) {
        if (item.second.kind != JsonValue::Kind::String) {
            throw FrameCacheError("bad frame cache attributes: value not a string");
        }
        out[item.first] = item.second.string;
    }
    return out;
}

struct EncodedHeader {
    std::vector<std::uint8_t> bytes;
    std::uint64_t pixel_offset = 0;
    std::uint64_t pixel_bytes = 0;
    std::uint64_t file_size = 0;
};

EncodedHeader encode_header(const FrameCacheSpec& spec) {
    if (spec.height <= 0 || spec.width <= 0) {
        throw FrameCacheError("frame cache: invalid dimensions");
    }
    if (spec.channels <= 0) throw FrameCacheError("frame cache: invalid channels");
    const std::uint32_t element = frame_pixel_size(spec.pixel_type);
    const std::uint64_t pixel_bytes =
        static_cast<std::uint64_t>(spec.height) * static_cast<std::uint64_t>(spec.width) *
        static_cast<std::uint64_t>(spec.channels) * element;
    const std::string attributes = encode_attributes(spec.exr_attributes);
    const std::size_t variable = spec.identity.size() + spec.capture_metadata.size() +
                                 attributes.size() + spec.implementation_revision.size();
    if (variable > kMaxHeaderBytes || kFixedHeader + variable > 0xFFFFFFFFu) {
        throw FrameCacheError("frame cache: header too large");
    }
    const std::uint64_t header_size = kFixedHeader + variable;
    const std::uint64_t page = frame_cache_page_size();
    const std::uint64_t pixel_offset = align_up(header_size, page);
    EncodedHeader out;
    out.bytes.assign(static_cast<std::size_t>(header_size), 0);
    out.pixel_offset = pixel_offset;
    out.pixel_bytes = pixel_bytes;
    out.file_size = pixel_offset + align_up(pixel_bytes, page);
    std::vector<std::uint8_t>& bytes = out.bytes;
    put_u32(bytes, 0, kFrameCacheMagic);
    put_u32(bytes, 4, kFrameCacheVersion);
    put_u32(bytes, 8, static_cast<std::uint32_t>(header_size));
    put_u32(bytes, 12, static_cast<std::uint32_t>(spec.pixel_type));
    put_u32(bytes, 16, static_cast<std::uint32_t>(spec.height));
    put_u32(bytes, 20, static_cast<std::uint32_t>(spec.width));
    put_u32(bytes, 24, static_cast<std::uint32_t>(spec.channels));
    put_u32(bytes, 28, 0);
    put_u64(bytes, 32, pixel_offset);
    put_u64(bytes, 40, pixel_bytes);
    put_u32(bytes, 48, static_cast<std::uint32_t>(spec.identity.size()));
    put_u32(bytes, 52, static_cast<std::uint32_t>(spec.capture_metadata.size()));
    put_u32(bytes, 56, static_cast<std::uint32_t>(attributes.size()));
    put_u32(bytes, 60, static_cast<std::uint32_t>(spec.implementation_revision.size()));
    put_u32(bytes, 64, 0);
    put_u32(bytes, 68, 0);
    std::size_t cursor = kFixedHeader;
    std::memcpy(bytes.data() + cursor, spec.identity.data(), spec.identity.size());
    cursor += spec.identity.size();
    std::memcpy(bytes.data() + cursor, spec.capture_metadata.data(),
                spec.capture_metadata.size());
    cursor += spec.capture_metadata.size();
    std::memcpy(bytes.data() + cursor, attributes.data(), attributes.size());
    cursor += attributes.size();
    std::memcpy(bytes.data() + cursor, spec.implementation_revision.data(),
                spec.implementation_revision.size());
    const uLong crc = crc32(0L, bytes.data(), static_cast<uInt>(bytes.size()));
    put_u32(bytes, 64, static_cast<std::uint32_t>(crc));
    return out;
}

void write_all(int fd, const void* data, std::size_t length) {
    const std::uint8_t* pointer = static_cast<const std::uint8_t*>(data);
    while (length > 0) {
        const ssize_t written = ::write(fd, pointer, length);
        if (written < 0) {
            if (errno == EINTR) continue;
            throw FrameCacheError(std::string("frame cache write: ") + std::strerror(errno));
        }
        pointer += written;
        length -= static_cast<std::size_t>(written);
    }
}

void write_zeros(int fd, std::uint64_t length) {
    static const std::uint8_t zeros[4096] = {0};
    while (length > 0) {
        const std::size_t chunk =
            length > sizeof zeros ? sizeof zeros : static_cast<std::size_t>(length);
        write_all(fd, zeros, chunk);
        length -= chunk;
    }
}

FrameCacheHeader read_header_fd(int fd, std::uint64_t file_size) {
    if (file_size < kFixedHeader) throw FrameCacheError("frame cache: truncated header");
    std::uint8_t fixed[kFixedHeader];
    std::size_t got = 0;
    while (got < kFixedHeader) {
        const ssize_t n = pread(fd, fixed + got, kFixedHeader - got,
                                static_cast<off_t>(got));
        if (n < 0) {
            if (errno == EINTR) continue;
            throw FrameCacheError(std::string("frame cache read: ") + std::strerror(errno));
        }
        if (n == 0) throw FrameCacheError("frame cache: truncated header");
        got += static_cast<std::size_t>(n);
    }
    if (get_u32(fixed, 0) != kFrameCacheMagic) {
        throw FrameCacheError("frame cache: bad magic");
    }
    const std::uint64_t header_size = get_u32(fixed, 8);
    if (header_size < kFixedHeader || header_size > kMaxHeaderBytes ||
        header_size > file_size) {
        throw FrameCacheError("frame cache: bad header size");
    }
    if (get_u32(fixed, 4) != kFrameCacheVersion) {
        throw FrameCacheError("frame cache: unsupported version");
    }
    std::vector<std::uint8_t> bytes(static_cast<std::size_t>(header_size));
    std::memcpy(bytes.data(), fixed, kFixedHeader);
    std::size_t cursor = kFixedHeader;
    while (cursor < header_size) {
        const ssize_t n = pread(fd, bytes.data() + cursor,
                                static_cast<size_t>(header_size - cursor),
                                static_cast<off_t>(cursor));
        if (n < 0) {
            if (errno == EINTR) continue;
            throw FrameCacheError(std::string("frame cache read: ") + std::strerror(errno));
        }
        if (n == 0) throw FrameCacheError("frame cache: truncated header");
        cursor += static_cast<std::size_t>(n);
    }
    const std::uint32_t stored_crc = get_u32(bytes.data(), 64);
    put_u32(bytes, 64, 0);
    const uLong computed = crc32(0L, bytes.data(), static_cast<uInt>(bytes.size()));
    put_u32(bytes, 64, stored_crc);
    if (static_cast<std::uint32_t>(computed) != stored_crc) {
        throw FrameCacheError("frame cache: header checksum mismatch");
    }
    FrameCacheHeader header;
    header.version = get_u32(bytes.data(), 4);
    const std::uint32_t pixel_type = get_u32(bytes.data(), 12);
    if (pixel_type > static_cast<std::uint32_t>(FramePixelType::Float64)) {
        throw FrameCacheError("frame cache: unknown pixel type");
    }
    header.pixel_type = static_cast<FramePixelType>(pixel_type);
    const std::uint32_t height = get_u32(bytes.data(), 16);
    const std::uint32_t width = get_u32(bytes.data(), 20);
    const std::uint32_t channels = get_u32(bytes.data(), 24);
    if (height == 0 || width == 0 || channels == 0 || height > 0x7fffffffu ||
        width > 0x7fffffffu || channels > 0x7fffffffu) {
        throw FrameCacheError("frame cache: invalid dimensions");
    }
    header.height = static_cast<int>(height);
    header.width = static_cast<int>(width);
    header.channels = static_cast<int>(channels);
    header.pixel_offset = get_u64(bytes.data(), 32);
    header.pixel_bytes = get_u64(bytes.data(), 40);
    const std::uint64_t expected_bytes =
        static_cast<std::uint64_t>(height) * static_cast<std::uint64_t>(width) *
        static_cast<std::uint64_t>(channels) * frame_pixel_size(header.pixel_type);
    if (header.pixel_bytes != expected_bytes) {
        throw FrameCacheError("frame cache: pixel byte count mismatch");
    }
    const std::uint64_t page = frame_cache_page_size();
    if (header.pixel_offset < header_size || header.pixel_offset % page != 0) {
        throw FrameCacheError("frame cache: pixel block is not page-aligned");
    }
    const std::uint64_t expected_size =
        header.pixel_offset + align_up(header.pixel_bytes, page);
    if (file_size != expected_size) {
        throw FrameCacheError("frame cache: truncated or oversized pixel block");
    }
    const std::uint32_t identity_len = get_u32(bytes.data(), 48);
    const std::uint32_t metadata_len = get_u32(bytes.data(), 52);
    const std::uint32_t attributes_len = get_u32(bytes.data(), 56);
    const std::uint32_t revision_len = get_u32(bytes.data(), 60);
    const std::uint64_t variable =
        static_cast<std::uint64_t>(identity_len) + metadata_len + attributes_len + revision_len;
    if (kFixedHeader + variable != header_size) {
        throw FrameCacheError("frame cache: header field lengths mismatch");
    }
    std::size_t offset = kFixedHeader;
    header.identity.assign(reinterpret_cast<const char*>(bytes.data() + offset), identity_len);
    offset += identity_len;
    header.capture_metadata.assign(reinterpret_cast<const char*>(bytes.data() + offset),
                                   metadata_len);
    offset += metadata_len;
    const std::string attributes(reinterpret_cast<const char*>(bytes.data() + offset),
                                 attributes_len);
    offset += attributes_len;
    header.implementation_revision.assign(reinterpret_cast<const char*>(bytes.data() + offset),
                                          revision_len);
    header.exr_attributes = decode_attributes(attributes);
    return header;
}

std::string directory_of(const std::string& path) {
    const std::size_t slash = path.find_last_of('/');
    if (slash == std::string::npos) return ".";
    if (slash == 0) return "/";
    return path.substr(0, slash);
}

std::string base_of(const std::string& path) {
    const std::size_t slash = path.find_last_of('/');
    return slash == std::string::npos ? path : path.substr(slash + 1);
}

std::string random_hex() {
    char buf[17];
    const std::uint64_t value = (static_cast<std::uint64_t>(arc4random()) << 32) ^
                                static_cast<std::uint64_t>(arc4random());
    std::snprintf(buf, sizeof buf, "%016llx", static_cast<unsigned long long>(value));
    return std::string(buf);
}

int create_temp_file(const std::string& path, mode_t mode) {
    for (int attempt = 0; attempt < 100; ++attempt) {
        const int fd = ::open(path.c_str(), O_RDWR | O_CREAT | O_EXCL, mode);
        if (fd >= 0) return fd;
        if (errno != EEXIST) return -1;
    }
    errno = EEXIST;
    return -1;
}

}  // namespace

std::uint32_t frame_pixel_size(FramePixelType type) {
    switch (type) {
        case FramePixelType::Half: return 2;
        case FramePixelType::Float32: return 4;
        case FramePixelType::Float64: return 8;
    }
    throw FrameCacheError("frame cache: unknown pixel type");
}

std::size_t frame_cache_page_size() {
    static const std::size_t page = [] {
        const long value = ::sysconf(_SC_PAGESIZE);
        return value > 0 ? static_cast<std::size_t>(value) : 4096u;
    }();
    return page;
}

std::uint64_t frame_cache_pixel_bytes(const FrameCacheSpec& spec) {
    return encode_header(spec).pixel_bytes;
}

std::uint64_t frame_cache_pixel_offset(const FrameCacheSpec& spec) {
    return encode_header(spec).pixel_offset;
}

std::uint64_t frame_cache_file_size(const FrameCacheSpec& spec) {
    return encode_header(spec).file_size;
}

void write_frame_cache_fd(int fd, const FrameCacheSpec& spec, const void* pixels) {
    const EncodedHeader header = encode_header(spec);
    if (header.pixel_bytes > 0 && pixels == nullptr) {
        throw FrameCacheError("frame cache: null pixel pointer");
    }
    if (::ftruncate(fd, 0) != 0) {
        throw FrameCacheError(std::string("frame cache truncate: ") + std::strerror(errno));
    }
    if (::lseek(fd, 0, SEEK_SET) != 0) {
        throw FrameCacheError(std::string("frame cache seek: ") + std::strerror(errno));
    }
    write_all(fd, header.bytes.data(), header.bytes.size());
    write_zeros(fd, header.pixel_offset - header.bytes.size());
    write_all(fd, pixels, static_cast<std::size_t>(header.pixel_bytes));
    write_zeros(fd, align_up(header.pixel_bytes, frame_cache_page_size()) - header.pixel_bytes);
}

void write_frame_cache(const std::string& path, const FrameCacheSpec& spec, const void* pixels) {
    const EncodedHeader header = encode_header(spec);
    if (header.pixel_bytes > 0 && pixels == nullptr) {
        throw FrameCacheError("frame cache: null pixel pointer");
    }
    const std::string dir = directory_of(path);
    const std::string base = base_of(path);
    std::string temp;
    int fd = -1;
    for (int attempt = 0; attempt < 100; ++attempt) {
        temp = dir + "/" + base + "." + random_hex() + ".partial";
        fd = create_temp_file(temp, 0600);
        if (fd >= 0) break;
        if (errno != EEXIST) {
            throw FrameCacheError(std::string("frame cache temp: ") + std::strerror(errno));
        }
    }
    if (fd < 0) throw FrameCacheError("frame cache temp: cannot create file");
    try {
        write_frame_cache_fd(fd, spec, pixels);
        if (::fsync(fd) != 0 && errno != EINVAL) {
            throw FrameCacheError(std::string("frame cache fsync: ") + std::strerror(errno));
        }
        if (::close(fd) != 0) {
            fd = -1;
            throw FrameCacheError(std::string("frame cache close: ") + std::strerror(errno));
        }
        fd = -1;
        if (::rename(temp.c_str(), path.c_str()) != 0) {
            throw FrameCacheError(std::string("frame cache rename: ") + std::strerror(errno));
        }
    } catch (...) {
        if (fd >= 0) ::close(fd);
        ::unlink(temp.c_str());
        throw;
    }
}

FrameCacheHeader read_frame_cache_header(const std::string& path) {
    const int fd = ::open(path.c_str(), O_RDONLY);
    if (fd < 0) throw FrameCacheError(std::string("frame cache open: ") + std::strerror(errno));
    struct stat info;
    if (::fstat(fd, &info) != 0) {
        const int err = errno;
        ::close(fd);
        throw FrameCacheError(std::string("frame cache stat: ") + std::strerror(err));
    }
    try {
        if (!S_ISREG(info.st_mode)) throw FrameCacheError("frame cache: not a regular file");
        FrameCacheHeader header = read_header_fd(fd, static_cast<std::uint64_t>(info.st_size));
        ::close(fd);
        return header;
    } catch (...) {
        ::close(fd);
        throw;
    }
}

FrameCacheData read_frame_cache(const std::string& path) {
    const int fd = ::open(path.c_str(), O_RDONLY);
    if (fd < 0) throw FrameCacheError(std::string("frame cache open: ") + std::strerror(errno));
    try {
        struct stat info;
        if (::fstat(fd, &info) != 0) {
            throw FrameCacheError(std::string("frame cache stat: ") + std::strerror(errno));
        }
        if (!S_ISREG(info.st_mode)) throw FrameCacheError("frame cache: not a regular file");
        FrameCacheData out;
        out.header = read_header_fd(fd, static_cast<std::uint64_t>(info.st_size));
        out.pixels.resize(static_cast<std::size_t>(out.header.pixel_bytes));
        std::size_t got = 0;
        while (got < out.pixels.size()) {
            const ssize_t n = pread(fd, out.pixels.data() + got, out.pixels.size() - got,
                                    static_cast<off_t>(out.header.pixel_offset + got));
            if (n < 0) {
                if (errno == EINTR) continue;
                throw FrameCacheError(std::string("frame cache read: ") +
                                      std::strerror(errno));
            }
            if (n == 0) throw FrameCacheError("frame cache: truncated pixel block");
            got += static_cast<std::size_t>(n);
        }
        ::close(fd);
        return out;
    } catch (...) {
        ::close(fd);
        throw;
    }
}

FrameCacheView::~FrameCacheView() {
    if (map_ != nullptr) {
        ::munmap(map_, map_size_);
    }
}

FrameCacheView::FrameCacheView(FrameCacheView&& other) noexcept
    : header_(std::move(other.header_)),
      map_(other.map_),
      map_size_(other.map_size_),
      data_(other.data_),
      mapped_length_(other.mapped_length_) {
    other.map_ = nullptr;
    other.map_size_ = 0;
    other.data_ = nullptr;
    other.mapped_length_ = 0;
}

FrameCacheView& FrameCacheView::operator=(FrameCacheView&& other) noexcept {
    if (this != &other) {
        if (map_ != nullptr) ::munmap(map_, map_size_);
        header_ = std::move(other.header_);
        map_ = other.map_;
        map_size_ = other.map_size_;
        data_ = other.data_;
        mapped_length_ = other.mapped_length_;
        other.map_ = nullptr;
        other.map_size_ = 0;
        other.data_ = nullptr;
        other.mapped_length_ = 0;
    }
    return *this;
}

FrameCacheView FrameCacheView::open(const std::string& path) {
    const int fd = ::open(path.c_str(), O_RDONLY);
    if (fd < 0) throw FrameCacheError(std::string("frame cache open: ") + std::strerror(errno));
    try {
        struct stat info;
        if (::fstat(fd, &info) != 0) {
            throw FrameCacheError(std::string("frame cache stat: ") + std::strerror(errno));
        }
        if (!S_ISREG(info.st_mode)) throw FrameCacheError("frame cache: not a regular file");
        const std::uint64_t file_size = static_cast<std::uint64_t>(info.st_size);
        FrameCacheView view;
        view.header_ = read_header_fd(fd, file_size);
        void* mapped = ::mmap(nullptr, static_cast<std::size_t>(file_size), PROT_READ,
                              MAP_PRIVATE, fd, 0);
        if (mapped == MAP_FAILED) {
            throw FrameCacheError(std::string("frame cache mmap: ") + std::strerror(errno));
        }
        ::close(fd);
        view.map_ = mapped;
        view.map_size_ = static_cast<std::size_t>(file_size);
        view.data_ = static_cast<const std::uint8_t*>(mapped) + view.header_.pixel_offset;
        view.mapped_length_ =
            align_up(view.header_.pixel_bytes, frame_cache_page_size());
        if (reinterpret_cast<std::uintptr_t>(view.data_) % frame_cache_page_size() != 0) {
            ::munmap(mapped, view.map_size_);
            throw FrameCacheError("frame cache: mapped pixel pointer is not page-aligned");
        }
        return view;
    } catch (...) {
        ::close(fd);
        throw;
    }
}

const std::uint16_t* FrameCacheView::half() const {
    if (header_.pixel_type != FramePixelType::Half) {
        throw FrameCacheError("frame cache: pixel type is not half");
    }
    return reinterpret_cast<const std::uint16_t*>(data_);
}

const float* FrameCacheView::floats() const {
    if (header_.pixel_type != FramePixelType::Float32) {
        throw FrameCacheError("frame cache: pixel type is not float32");
    }
    return reinterpret_cast<const float*>(data_);
}

const double* FrameCacheView::doubles() const {
    if (header_.pixel_type != FramePixelType::Float64) {
        throw FrameCacheError("frame cache: pixel type is not float64");
    }
    return reinterpret_cast<const double*>(data_);
}

}  // namespace scancore
