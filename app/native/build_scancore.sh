#!/bin/sh
# Build libscancore.dylib from every C++ source under macos/Sources/ScanCore.
# Usage: build_scancore.sh [OUTPUT_DIR]
set -eu

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
ROOT=$(CDPATH= cd -- "$HERE/.." && pwd)
SC="$ROOT/macos/Sources/ScanCore"
OUT="${1:-$ROOT/macos/.build/scancore}"
CXX="${FILMSCAN_CXX:-xcrun clang++}"

if [ ! -d "$SC" ]; then
    echo "build_scancore.sh: missing $SC" >&2
    exit 2
fi

mkdir -p "$OUT"

# Vendored LibRaw (0.22.3, CDDL 1.0) compiled to a cached static archive keyed
# by the tree contents and compiler flags. Its Makefile leaves the three *_ph
# files out.
LIBRAW="$ROOT/native/third_party/LibRaw-0.22.3"
LIBRAW_CXXFLAGS="-std=c++17 -O3 -w -DUSE_ZLIB -ffp-contract=off -fno-fast-math -fPIC \
    -arch arm64 -mmacosx-version-min=15.0"
LIBRAW_JOBS="${SCANCORE_BUILD_JOBS:-$(sysctl -n hw.perfcore 2>/dev/null || echo 4)}"
case "$LIBRAW_JOBS" in ''|*[!0-9]*|0) LIBRAW_JOBS=4 ;; esac

if [ ! -d "$LIBRAW/src" ]; then
    echo "build_scancore.sh: missing vendored LibRaw at $LIBRAW" >&2
    exit 2
fi

libraw_hash=$(
    {
        printf '%s\n' "$LIBRAW_CXXFLAGS"
        cd "$LIBRAW"
        find . -type f | LC_ALL=C sort | xargs shasum -a 256
    } | shasum -a 256 | cut -d' ' -f1
)
# The LibRaw archive lives in one shared folder, so a build into a fresh
# output folder (a new cache) recompiles only ScanCore.
LIBRAW_CACHE="${SCANCORE_LIBRAW_CACHE:-$ROOT/macos/.build/libraw}"
if ! mkdir -p "$LIBRAW_CACHE" 2>/dev/null || [ ! -w "$LIBRAW_CACHE" ]; then
    LIBRAW_CACHE="$OUT"
fi
LIBRAW_ARCHIVE="$LIBRAW_CACHE/libraw-$libraw_hash.a"

WORK=$(mktemp -d "$OUT/.build.XXXXXX")
LWORK=""
cleanup() {
    rm -rf "$WORK"
    if [ -n "$LWORK" ]; then rm -rf "$LWORK"; fi
}
trap cleanup EXIT INT TERM

if [ ! -f "$LIBRAW_ARCHIVE" ]; then
    LWORK=$(mktemp -d "$LIBRAW_CACHE/.libraw.XXXXXX")
    mkdir -p "$LWORK/obj"
    find "$LIBRAW/src" -type f -name '*.cpp' \
        ! -name postprocessing_ph.cpp \
        ! -name preprocessing_ph.cpp \
        ! -name write_ph.cpp | LC_ALL=C sort | \
        xargs -P "$LIBRAW_JOBS" -I{} sh -c '
            src="$1"
            rel="${src#*/src/}"
            obj="$2/$(printf "%s" "$rel" | tr "/." "__").o"
            $3 $4 -I "$5" -c "$src" -o "$obj"' _ {} "$LWORK/obj" "$CXX" "$LIBRAW_CXXFLAGS" "$LIBRAW"
    ar rcs "$LWORK/libraw.a" "$LWORK/obj/"*.o
    mv -f "$LWORK/libraw.a" "$LIBRAW_ARCHIVE"
    rm -rf "$LWORK"
    LWORK=""
fi

CXXFLAGS="-std=c++20 -O3 -ffp-contract=off -fno-fast-math -fPIC \
    -arch arm64 -mmacosx-version-min=15.0 -Wall -Wextra"
LINKFLAGS="-arch arm64 -mmacosx-version-min=15.0"

# Compile every ScanCore source in parallel; link in sorted source order.
JOBS="$WORK/jobs"
: > "$JOBS"
count=0
while IFS= read -r src; do
    [ -n "$src" ] || continue
    case "$src" in
        *.cpp) ;;
        *) continue ;;
    esac
    count=$((count + 1))
    printf '%s %s\n' "$count" "$src" >> "$JOBS"
done <<EOF_SOURCES
$(find "$SC" -type f -name '*.cpp' | sort)
EOF_SOURCES

xargs -P "$LIBRAW_JOBS" -I{} sh -c '
    line=$1; index=${line%% *}; src=${line#* }
    $2 $3 -I "$4/include" -I "$4/Film" -I "$6" -DSCANCORE_WITH_GPU=0 \
        -c "$src" -o "$5/$index.o"' _ {} "$CXX" "$CXXFLAGS" "$SC" "$WORK" "$LIBRAW" < "$JOBS"

set --
i=1
while [ "$i" -le "$count" ]; do
    set -- "$@" "$WORK/$i.o"
    i=$((i + 1))
done

if [ "$#" -eq 0 ]; then
    echo "build_scancore.sh: no sources under $SC" >&2
    exit 2
fi

$CXX $LINKFLAGS -dynamiclib -install_name @rpath/libscancore.dylib \
    -o "$WORK/libscancore.dylib" "$@" "$LIBRAW_ARCHIVE" \
    -lz -lcompression -framework Accelerate

mv -f "$WORK/libscancore.dylib" "$OUT/libscancore.dylib"
