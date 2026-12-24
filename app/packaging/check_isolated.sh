#!/bin/sh
# Run the built native Film Scan.app, its service and its flows under
# sandbox-exec with reads denied for the project checkout, Homebrew, /usr/local,
# ~/.venvs and the build cache's dl/ and runtime/ folders, and with the build
# tools unavailable.
#
# Usage: FILMSCAN_PROJECT=<project checkout> sh packaging/check_isolated.sh [--window] [path/to/Film Scan.app]
#
# --window runs only the window check: it shows a window on the screen, stays
# 10 s and ends on SIGTERM. Without it the bundle's files, Mach-O links and
# rpaths are checked, the service answers, one conversion of each scan kind
# and one C-41 and one ECN-2 calibration on synthetic charts complete, and the
# window and service never start Python or a compiler. Exit 0 with
# ISOLATED_OK as the last line, or print FAIL and exit 1.
set -u

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
APP_REPO=$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd -P)
REAL_HOME=$(CDPATH= cd -- "$HOME" 2>/dev/null && pwd -P) || REAL_HOME=$HOME
CACHE_BASE="$REAL_HOME/Library/Caches/film-scan-app-build"
DEFAULT_PROJECT=$(CDPATH= cd -- "$APP_REPO/.." 2>/dev/null && pwd -P) || DEFAULT_PROJECT=$(dirname -- "$APP_REPO")
PROJECT_ROOT=$(CDPATH= cd -- "${FILMSCAN_PROJECT:-$DEFAULT_PROJECT}" 2>/dev/null && pwd -P) || {
    echo "FAIL: project checkout not found: ${FILMSCAN_PROJECT:-$DEFAULT_PROJECT}"
    exit 1
}

WANT_WINDOW=0
APP_ARG=""
for arg in "$@"; do
    case "$arg" in
        --window) WANT_WINDOW=1 ;;
        --*) echo "FAIL: unknown option: $arg" >&2; exit 1 ;;
        *)
            if [ -n "$APP_ARG" ]; then
                echo "FAIL: unexpected argument: $arg" >&2
                exit 1
            fi
            APP_ARG=$arg
            ;;
    esac
done
if [ -z "$APP_ARG" ]; then
    APP_ARG="$CACHE_BASE/out/Film Scan.app"
fi
APP=$(CDPATH= cd -- "$APP_ARG" 2>/dev/null && pwd -P) || {
    echo "FAIL: app not found: $APP_ARG"
    exit 1
}
if [ ! -x "$APP/Contents/MacOS/Film Scan" ] || [ ! -x "$APP/Contents/MacOS/filmscan-service" ]; then
    echo "FAIL: not a native Film Scan.app bundle: $APP"
    exit 1
fi

fail() {
    echo "FAIL: $*"
    exit 1
}

inside_path() {
    case "$1" in
        "$2"|"$2"/*) return 0 ;;
    esac
    return 1
}

real_dir() {
    CDPATH= cd -- "$1" 2>/dev/null && pwd -P || printf '%s' "$1"
}

is_denied_path() {
    for denied in "$PROJECT_ROOT" "/opt/homebrew" "/usr/local" \
            "$REAL_HOME/.venvs" "$CACHE_BASE/dl" "$CACHE_BASE/runtime"; do
        if inside_path "$1" "$(real_dir "$denied")"; then
            return 0
        fi
    done
    return 1
}

WORK=$(mktemp -d "${TMPDIR:-/tmp}/filmscan-isolated.XXXXXX") || exit 1
if is_denied_path "$WORK"; then
    rm -rf "$WORK"
    WORK=$(mktemp -d "/tmp/filmscan-isolated.XXXXXX") || exit 1
fi
cleanup() {
    rm -rf "$WORK"
}
trap cleanup EXIT HUP INT TERM
mkdir -p "$WORK/home" "$WORK/tmp" "$WORK/fakebin" "$WORK/inputs" "$WORK/work"

# The bundle sits inside the project when built there; copy it out before the
# sandbox denies the project checkout.
CHECK_APP=$APP
if is_denied_path "$APP"; then
    CHECK_APP="$WORK/Film Scan.app"
    ditto "$APP" "$CHECK_APP" || fail "cannot copy the bundle into $WORK"
fi
RESOURCES="$CHECK_APP/Contents/Resources"
SERVICE="$CHECK_APP/Contents/MacOS/filmscan-service"
WINDOW="$CHECK_APP/Contents/MacOS/Film Scan"

sb_quote() {
    printf '"%s"' "$(printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g')"
}

PROFILE="$WORK/isolated.sb"
{
    printf '(version 1)\n'
    printf '(allow default)\n'
    printf '(deny network*)\n'
    printf '(deny process-exec\n'
    for tool in /usr/bin/python3 /usr/bin/python /usr/bin/cc /usr/bin/clang \
            /usr/bin/clang++ /usr/bin/git /usr/bin/swift /usr/bin/xcrun \
            /Library/Developer/CommandLineTools/usr/bin/python3 \
            /Library/Developer/CommandLineTools/usr/bin/cc \
            /Library/Developer/CommandLineTools/usr/bin/clang \
            /Library/Developer/CommandLineTools/usr/bin/git \
            /Library/Developer/CommandLineTools/usr/bin/swift \
            /Library/Developer/CommandLineTools/usr/bin/xcrun; do
        printf '    (literal %s)\n' "$(sb_quote "$tool")"
    done
    printf ')\n'
    printf '(deny file-read*\n'
    for denied in "$PROJECT_ROOT" "/opt/homebrew" "/usr/local" \
            "$REAL_HOME/.venvs" "$CACHE_BASE/dl" "$CACHE_BASE/runtime"; do
        [ -n "$denied" ] || continue
        printf '    (subpath %s)\n' "$(sb_quote "$denied")"
    done
    printf ')\n'
} > "$PROFILE"

# Fake build tools first on PATH: any call is recorded and refused.
for tool in python python3 python3.12 cc clang clang++ git swift xcrun; do
    cat > "$WORK/fakebin/$tool" <<EOF
#!/bin/sh
printf '%s %s\\\\n' "$tool" "\$*" >> "$WORK/tool_calls.log"
exit 97
EOF
    chmod +x "$WORK/fakebin/$tool"
done

# The sandbox must apply and refuse the denied paths.
if ! env -i HOME="$WORK/home" TMPDIR="$WORK/tmp" PATH=/usr/bin:/bin \
        /usr/bin/sandbox-exec -f "$PROFILE" /usr/bin/true >/dev/null 2>&1; then
    fail "sandbox-exec cannot apply a profile here (nested sandbox refused?)"
fi
for denied in "$PROJECT_ROOT" "/opt/homebrew" "$REAL_HOME/.venvs"; do
    if [ -e "$denied" ]; then
        if env -i HOME="$WORK/home" TMPDIR="$WORK/tmp" PATH=/usr/bin:/bin \
                /usr/bin/sandbox-exec -f "$PROFILE" /bin/ls "$denied" >/dev/null 2>&1; then
            fail "sandbox allowed reading $denied"
        fi
    fi
done
echo "PROBE_OK: project, Homebrew, /usr/local, ~/.venvs and build cache reads denied"

if [ "$WANT_WINDOW" -eq 1 ]; then
    WINDOW_OUT="$WORK/window.out"
    WINDOW_ERR="$WORK/window.err"
    env -i HOME="$WORK/home" TMPDIR="$WORK/tmp" \
        PATH="$WORK/fakebin:/usr/bin:/bin" \
        FILMSCAN_SETTINGS="$WORK/settings.json" \
        FILMSCAN_LOG="$WORK/filmscan.log" \
        /usr/bin/sandbox-exec -f "$PROFILE" "$WINDOW" \
        >"$WINDOW_OUT" 2>"$WINDOW_ERR" &
    pid=$!
    sleep 10
    if ! kill -0 "$pid" 2>/dev/null; then
        tail -20 "$WINDOW_ERR" >&2
        fail "window app exited before 10 s"
    fi
    kill -TERM "$pid" 2>/dev/null
    wait "$pid"
    code=$?
    [ "$code" -eq 0 ] || fail "window app exit code after SIGTERM: $code"
    if [ -s "$WORK/tool_calls.log" ]; then
        fail "build tools were started: $(cat "$WORK/tool_calls.log")"
    fi
    if grep -q "Traceback" "$WINDOW_OUT" "$WINDOW_ERR" 2>/dev/null; then
        fail "traceback in the window output"
    fi
    echo "APP_OK: the window stayed up 10 s and ended on SIGTERM with exit 0"
    echo "ISOLATED_OK"
    exit 0
fi

PYTHON_BIN=${FILMSCAN_BUILD_PYTHON:-python3}
if ! command -v "$PYTHON_BIN" >/dev/null 2>&1; then
    echo "FAIL: build-time Python not found: $PYTHON_BIN (set FILMSCAN_BUILD_PYTHON)" >&2
    exit 1
fi
if ! "$PYTHON_BIN" -B -c "import numpy, OpenEXR, tifffile, PIL" >/dev/null 2>&1; then
    echo "FAIL: the build-time Python ($PYTHON_BIN) needs NumPy, OpenEXR, tifffile and Pillow to make the synthetic inputs; install packaging/build-requirements.in with that interpreter ($PYTHON_BIN -m pip install -r $SCRIPT_DIR/build-requirements.in)" >&2
    exit 1
fi

# No Python, byte code, PDF, literature or datasheet content in the bundle.
for pattern in '*.py' '*.pyc' '*.pyo' '*.pdf'; do
    found=$(find "$CHECK_APP" -name "$pattern" 2>/dev/null | head -5)
    [ -z "$found" ] || fail "unexpected $pattern in the bundle: $found"
done
found=$(find "$CHECK_APP" \( -name __pycache__ -o -iname 'literature' -o -iname '*_datasheet*' \) 2>/dev/null | head -5)
[ -z "$found" ] || fail "unexpected folder in the bundle: $found"

# File set, Mach-O links and rpaths, recursive loads, project lists.
"$PYTHON_BIN" -B "$SCRIPT_DIR/isolated_bundle.py" "$CHECK_APP" "$PROJECT_ROOT" \
    > "$WORK/bundle.out" 2> "$WORK/bundle.err"
status=$?
if [ "$status" -ne 0 ]; then
    cat "$WORK/bundle.out" "$WORK/bundle.err" >&2
    fail "the bundle check failed"
fi
grep -q "^BUNDLE_OK" "$WORK/bundle.out" || fail "the bundle check did not pass"
cat "$WORK/bundle.out"

# Synthetic scan folders and chart rolls, made before the sandbox starts.
"$PYTHON_BIN" -B "$SCRIPT_DIR/isolated_inputs.py" "$WORK/inputs" \
    > "$WORK/inputs.out" 2> "$WORK/inputs.err" || {
    cat "$WORK/inputs.err" >&2
    fail "cannot make the synthetic inputs"
}
grep -q "^INPUTS_OK" "$WORK/inputs.out" || fail "synthetic inputs were not written"

# The bundled service: ready, ping, four conversions, two calibrations.
"$PYTHON_BIN" -B "$SCRIPT_DIR/isolated_probe.py" "$SERVICE" "$RESOURCES" \
    "$WORK" "$PROFILE" > "$WORK/probe.out" 2> "$WORK/probe.err"
status=$?
if [ "$status" -ne 0 ]; then
    cat "$WORK/probe.out" "$WORK/probe.err" >&2
    fail "the service probe failed"
fi
grep -q "^PROBE_OK" "$WORK/probe.out" || fail "the service probe did not finish"
cat "$WORK/probe.out"
if [ -s "$WORK/tool_calls.log" ]; then
    fail "build tools were started: $(cat "$WORK/tool_calls.log")"
fi
echo "SERVICE_OK: ready, ping, pixel shift, superpixel, long set and TIFF conversions, C-41 and ECN-2 calibrations"
echo "ISOLATED_OK"
exit 0
