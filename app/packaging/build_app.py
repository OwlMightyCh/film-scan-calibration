#!/usr/bin/env python3
"""Build Film Scan.app: a self-contained macOS application for Apple silicon.

Usage:
    python3 -B packaging/build_app.py [--project PATH] [--out DIR] [--camera FOLDER ...] [--zip]

The build runs on a Mac with the command line developer tools (cc, swift,
otool, install_name_tool, strip, codesign, iconutil, ditto), Homebrew's
exiftool, and a Python 3 with NumPy, SciPy and colour-science (the interpreter
running this script) for the calibration packs and catalogue. Git supplies the
revision when a source folder is a checkout; a folder without .git builds
without one. The app it produces needs none of them: no checkout, Homebrew,
Xcode, Python or Terminal.

Standard library only; runs on the system python3 or any Python 3.9 or newer.
"""
from __future__ import annotations

import argparse
import ast
import datetime
import fnmatch
import hashlib
import json
import os
import plistlib
import queue
import re
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import threading
from pathlib import Path

APP_NAME = "Film Scan"
BUNDLE_ID = "io.github.owlmightych.filmscan"
# The bundle's version (CFBundleShortVersionString and app_build.json).
APP_VERSION = "0.4.10"
# The camera builds on the GitHub release.
DEFAULT_CAMERAS = (
    "Canon_EOS_R5", "Canon_EOS_R5m2", "Fujifilm_GFX_100", "Nikon_D850",
    "Sony_ILCE-7RM2", "Sony_ILCE-7RM3", "Sony_ILCE-7RM4",
    "QHYCCD_QHY600M-PH", "monochrome",
)
# The oldest macOS the native app supports (Package.swift: .macOS(.v15)).
MIN_MACOS = "15.0"
USAGE_DESCRIPTION = "Film Scan reads your raw scans and writes converted frames."

# engine/c41/portra_stocks.py STOCKS order: registry key, file prefix
# (spectral sensitivity table and Status M cube) and cube prefix.
C41_STOCKS = (
    ("portra400", "Portra400", "Portra400"),
    ("portra160", "Portra160", "Portra160"),
    ("ektar100", "Ektar100", "Ektar100"),
    ("gold200", "Gold200", "Gold200"),
    ("ultramax400", "Ultramax400", "Ultramax400"),
    ("proimage100", "ProImage100", "ProImage100"),
    ("portra800", "Portra800", "Portra800"),
    ("fujifilm400", "Fujifilm400", "Fujifilm400"),
    ("fujifilm200", "Fujifilm200", "Fujifilm200"),
    ("fujicolor100", "Fujicolor100", "Fujicolor100"),
    ("superiapremium400", "SuperiaPremium400", "Premium400"),
    ("pro400h", "Pro400H", "Pro400H"),
)
# Pro400H has no spectral sensitivity table in the engine.
NO_SPECTRAL_SENSITIVITY = frozenset({"Pro400H"})
# C-41 stocks carrying a plain Minilab print cube in builds/print/DisplayP3
# (stock id, cube prefix); the setup packs of the accepted stocks carry the
# matrix object with these Minilab tables (calib_setup_pack.py).
MINILAB_CUBES = (
    ("fujifilm400", "Fujifilm400"),
    ("fujifilm200", "Fujifilm200"),
    ("fujicolor100", "Fujicolor100"),
    ("superiapremium400", "Premium400"),
    ("pro400h", "Pro400H"),
)
# C-41 stocks carrying an SP-3000 Minilab print cube in builds/print/DisplayP3
# (stock id, cube prefix); the setup packs of the accepted stocks carry the
# matrix object's MinilabSP3000 table (calib_setup_pack.py).
MINILAB_SP3000_CUBES = (
    ("fujifilm400", "Fujifilm400"),
    ("fujifilm200", "Fujifilm200"),
    ("fujicolor100", "Fujicolor100"),
    ("superiapremium400", "Premium400"),
    ("pro400h", "Pro400H"),
)
# The engine module the colour matrix setup packs (calib_setup_pack.py) are built from.
COLOUR_MATRIX_ENGINE_FILE = "engine/colorchecker/colour_matrix.py"
# ScanCore/Ecn2/Route.cpp and engine/ecn2/v3_scene_engine.py STOCKS keys.
ECN2_STOCKS = ("50D", "250D", "200T", "500T")
# colorchecker_calibration_gui.LIGHTS: folder token is the light with ':' removed.
MODEL_LIGHTS = ("daylight", "A", "P3200")
# Packaging/calibration_packs/calib_setup_pack.py and calib_ecn2_pack.py formats.
SETUP_PACK_FORMAT = "filmscan.calib.setup"
ECN2_PACK_FORMAT = "filmscan.calib.ecn2"
MODEL_PACK_FORMAT = 2
CATALOGUE_FORMAT = "filmscan.calibration.catalogue"

CACHE_DIR = Path.home() / "Library" / "Caches" / "film-scan-app-build"
APP_ROOT = Path(__file__).resolve().parents[1]
PACKAGING_DIR = Path(__file__).resolve().parent
REQUIREMENTS_FILE = PACKAGING_DIR / "build-requirements.in"
SWIFT_PACKAGE_DIR = APP_ROOT / "macos"
SWIFT_PRODUCT = "FilmScan"
SWIFT_SERVICE_PRODUCT = "filmscan-service"
SWIFT_BUILD_FLAGS = ("-c", "release", "--disable-sandbox")
SCANCORE_LIBRARY = "libscancore.dylib"
# Film-scan-calibration checkout: set in main from --project or FILMSCAN_PROJECT.
PROJECT_ROOT = (Path(os.environ["FILMSCAN_PROJECT"]).expanduser().resolve()
                if os.environ.get("FILMSCAN_PROJECT") else None)

# Project paths the native service reads at run time. Each value names the
# code that opens it.
NATIVE_DCTLS = {
    # route_c41.py / ScanCore Colour/resolve.cpp: C-41 chain controls.
    "dctl/output/Density Crosstalk.dctl":
        "read by route_c41 and ScanCore Colour/resolve.cpp; c41 calibration and rendering",
    # route_c41.py / ScanCore Colour/resolve.cpp: C-41 print controls.
    "dctl/output/Print Adjustment.dctl":
        "read by route_c41, chart_model and ScanCore Colour/resolve.cpp",
    # route_ecn2.py / ScanCore Ecn2/Route.cpp: ECN-2 Printer Lights control.
    "dctl/output/Printer Lights ADX16.dctl":
        "read by route_ecn2 and ScanCore Ecn2/Route.cpp; ecn2 calibration and rendering",
}
# Project paths copied when the checkout carries them; a missing one does not
# stop the build.
NATIVE_OPTIONAL = {
    "dctl/experimental/Density Crosstalk ADX16.dctl":
        "read by route_ecn2 and ScanCore Ecn2/Route.cpp when the experimental "
        "crosstalk node is enabled",
}
TEMPLATE_SVGS = ("convert.svg", "calibrate.svg", "chart_grid.svg", "roi.svg")
MACHO_MAGICS = {
    b"\xfe\xed\xfa\xce", b"\xce\xfa\xed\xfe",
    b"\xfe\xed\xfa\xcf", b"\xcf\xfa\xed\xfe",
    b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca",
}
LOAD_COMMANDS = (
    "LC_LOAD_DYLIB", "LC_LOAD_WEAK_DYLIB", "LC_REEXPORT_DYLIB",
    "LC_LAZY_LOAD_DYLIB", "LC_LOAD_UPWARD_DYLIB",
)
# SwiftPM's development rpaths for macos/.build/scancore; the bundle keeps only
# the ones that stay inside it.
DEV_SCANCORE_RPATHS = (
    "@loader_path/../scancore",
    "@loader_path/../../scancore",
    "@loader_path/../../../../scancore",
    "@loader_path/../../../../../scancore",
)

ICON_SCRIPT = r"""
import AppKit
import Foundation

let arguments = CommandLine.arguments
guard arguments.count == 3 else {
    FileHandle.standardError.write(Data("usage: render_icon.swift SVG OUT_DIR\n".utf8))
    exit(2)
}
let svgPath = arguments[1]
let outDir = arguments[2]
guard let image = NSImage(contentsOfFile: svgPath) else {
    FileHandle.standardError.write(Data("invalid SVG: \(svgPath)\n".utf8))
    exit(1)
}
let sizes: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]
for (name, px) in sizes {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0),
        let context = NSGraphicsContext(bitmapImageRep: rep) else {
        FileHandle.standardError.write(Data("cannot allocate \(px) px bitmap for \(name)\n".utf8))
        exit(1)
    }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    NSColor.clear.set()
    NSRect(x: 0, y: 0, width: px, height: px).fill()
    image.draw(in: NSRect(x: 0, y: 0, width: px, height: px))
    NSGraphicsContext.restoreGraphicsState()
    guard let data = rep.representation(using: .png, properties: [:]) else {
        FileHandle.standardError.write(Data("cannot encode \(name)\n".utf8))
        exit(1)
    }
    do {
        try data.write(to: URL(fileURLWithPath: outDir).appendingPathComponent(name))
    } catch {
        FileHandle.standardError.write(Data("cannot write \(name): \(error)\n".utf8))
        exit(1)
    }
}
print("ICON_OK")
"""


class BuildError(Exception):
    pass


def interrupt_build(signum, _frame):
    """Turn SIGINT/SIGTERM into a BuildError so the finally blocks can clean up."""
    try:
        name = signal.Signals(signum).name
    except ValueError:
        name = "signal %d" % signum
    raise BuildError("build interrupted by %s" % name)


def remove_quietly(path):
    """Remove a file or folder with SIGINT/SIGTERM ignored so cleanup finishes."""
    previous = {}
    for sig in (signal.SIGINT, signal.SIGTERM):
        try:
            previous[sig] = signal.getsignal(sig)
            signal.signal(sig, signal.SIG_IGN)
        except (ValueError, OSError):
            pass
    try:
        drop_path(path)
    finally:
        for sig, handler in previous.items():
            try:
                signal.signal(sig, handler)
            except (ValueError, OSError):
                pass


def log(message):
    print("==> %s" % message, flush=True)


def run(cmd, cwd=None, env=None, what=None):
    """Run a command; raise BuildError with its output on failure."""
    args = [str(c) for c in cmd]
    try:
        result = subprocess.run(args, cwd=None if cwd is None else str(cwd),
                                env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    except OSError as exc:
        raise BuildError("%s: cannot run %s: %s" % (what or Path(args[0]).name, args[0], exc))
    if result.returncode != 0:
        detail = result.stderr.decode("utf-8", "replace").strip()
        if not detail:
            detail = result.stdout.decode("utf-8", "replace").strip()
        if len(detail) > 3000:
            detail = detail[-3000:]
        raise BuildError("%s failed (exit %d): %s\n%s"
                         % (what or Path(args[0]).name, result.returncode,
                            " ".join(args), detail))
    return result


def run_text(cmd, cwd=None, env=None, what=None):
    return run(cmd, cwd=cwd, env=env, what=what).stdout.decode("utf-8", "replace")


def sha256_file(path):
    digest = hashlib.sha256()
    with open(str(path), "rb") as fh:
        while True:
            chunk = fh.read(4 * 1024 * 1024)
            if not chunk:
                break
            digest.update(chunk)
    return digest.hexdigest()


def remove_tree(path):
    """Remove a folder tree, making read-only entries writable first."""
    path = Path(path)
    if not path.exists():
        return
    for dirpath, dirnames, filenames in os.walk(str(path), followlinks=False):
        for name in dirnames + filenames:
            entry = os.path.join(dirpath, name)
            if os.path.islink(entry):
                continue
            try:
                os.chmod(entry, os.stat(entry).st_mode | stat.S_IWUSR)
            except OSError:
                pass
    try:
        os.chmod(str(path), os.stat(str(path)).st_mode | stat.S_IWUSR)
    except OSError:
        pass
    shutil.rmtree(str(path))


def drop_path(path):
    path = Path(path)
    if path.is_symlink() or path.is_file():
        path.unlink()
    elif path.is_dir():
        shutil.rmtree(str(path))


def is_macho(path):
    try:
        with open(str(path), "rb") as fh:
            return fh.read(4) in MACHO_MAGICS
    except OSError:
        return False


def iter_macho_files(root):
    for dirpath, dirnames, filenames in os.walk(str(root), followlinks=False):
        for name in sorted(filenames):
            path = Path(dirpath) / name
            if path.is_symlink():
                continue
            if is_macho(path):
                yield path


def macho_info(path):
    """(dependencies, rpaths, minimum OS versions) from otool -l."""
    output = run_text(["otool", "-l", str(path)], what="otool -l")
    deps = []
    rpaths = []
    mins = []
    cmd = None
    for raw in output.splitlines():
        line = raw.strip()
        if line.startswith("cmd "):
            cmd = line.split(None, 1)[1]
        elif cmd == "LC_BUILD_VERSION" and line.startswith("minos "):
            mins.append(line.split()[1])
        elif cmd == "LC_VERSION_MIN_MACOSX" and line.startswith("version "):
            mins.append(line.split()[1])
        elif cmd in LOAD_COMMANDS and line.startswith("name "):
            deps.append(line[5:].rsplit(" (offset", 1)[0].strip())
        elif cmd == "LC_RPATH" and line.startswith("path "):
            rpaths.append(line[5:].rsplit(" (offset", 1)[0].strip())
    return deps, rpaths, mins


def parse_version(text):
    parts = []
    for piece in text.split("."):
        try:
            parts.append(int(piece))
        except ValueError:
            parts.append(0)
    while len(parts) < 3:
        parts.append(0)
    return tuple(parts[:3])


def parse_macho_archs(text):
    """cputype names (ARM64, X86_64, ...) of the Mach headers in otool -hv output."""
    archs = []
    for raw in text.splitlines():
        parts = raw.split()
        if parts and parts[0].startswith("MH_"):
            archs.append(parts[1] if len(parts) > 1 else "")
    return archs


def parse_otool_l(text):
    """(deps, build_versions) from otool -l output.

    deps: paths of the libraries loaded by LOAD_COMMANDS commands.
    build_versions: (platform, minos) from each LC_BUILD_VERSION command.
    """
    deps = []
    build_versions = []
    cmd = None
    platform = None
    for raw in text.splitlines():
        line = raw.strip()
        if line.startswith("cmd "):
            cmd = line.split(None, 1)[1]
            platform = None
        elif cmd == "LC_BUILD_VERSION" and line.startswith("platform "):
            platform = line.split()[1]
        elif cmd == "LC_BUILD_VERSION" and line.startswith("minos "):
            build_versions.append((platform, line.split()[1]))
        elif cmd in LOAD_COMMANDS and line.startswith("name "):
            deps.append(line[5:].rsplit(" (offset", 1)[0].strip())
    return deps, build_versions


def native_library_problems(archs, deps, build_versions, min_macos=MIN_MACOS):
    """Reasons a compiled native library is refused; empty when it passes.

    archs: cputype names from otool -hv.
    deps: dependency paths from otool -l.
    build_versions: (platform, minos) pairs from LC_BUILD_VERSION.
    """
    problems = deployment_problems(archs, build_versions, min_macos)
    for dep in deps:
        if not (dep.startswith("/usr/lib/") or dep.startswith("/System/")):
            problems.append("links outside /usr/lib and /System: " + dep)
    return problems


def deployment_problems(archs, build_versions, min_macos=MIN_MACOS):
    """Architectures and minimum macOS label of one Mach-O file."""
    problems = []
    if not archs:
        problems.append("no Mach header found")
    elif any(arch != "ARM64" for arch in archs):
        problems.append("not arm64: " + ", ".join(archs))
    wanted = parse_version(min_macos)
    macos_mins = [minos for platform, minos in build_versions
                  if platform is not None
                  and (platform == "1" or platform.lower() == "macos")]
    if not macos_mins:
        problems.append("no LC_BUILD_VERSION for macOS")
    for minos in macos_mins:
        if parse_version(minos) != wanted:
            problems.append("LC_BUILD_VERSION minos is %s, not %s" % (minos, min_macos))
    return problems


def native_problems_from_otool(header_text, load_text, min_macos=MIN_MACOS):
    """Refusal reasons from the otool -hv and otool -l output of one library."""
    deps, build_versions = parse_otool_l(load_text)
    return native_library_problems(parse_macho_archs(header_text), deps,
                                   build_versions, min_macos)


def require_tools(names):
    missing = [name for name in names if shutil.which(name) is None]
    if missing:
        raise BuildError("required build tool(s) not found on PATH: " + ", ".join(missing))


def git_ls_files(root, pathspecs):
    result = run(["git", "-C", str(root), "ls-files", "-z", "--"] + list(pathspecs),
                 what="git ls-files")
    return [os.fsdecode(part) for part in result.stdout.split(b"\0") if part]


def read_app_version():
    return APP_VERSION


def has_git_metadata(root):
    """True when the folder is a git checkout (a .git directory or file)."""
    return (Path(root) / ".git").exists()


def git_revision(root=None):
    root = APP_ROOT if root is None else Path(root)
    if not has_git_metadata(root):
        return None
    revision = run_text(["git", "-C", str(root), "rev-parse", "--short", "HEAD"],
                        what="git rev-parse").strip()
    if not revision:
        raise BuildError("git rev-parse --short HEAD printed nothing")
    status = run(["git", "-C", str(root), "status", "--porcelain",
                  "--untracked-files=no"], what="git status")
    if status.stdout.strip():
        revision += "-dirty"
    return revision


def commit_count(root=None):
    root = APP_ROOT if root is None else Path(root)
    if not has_git_metadata(root):
        return None
    text = run_text(["git", "-C", str(root), "rev-list", "--count", "HEAD"],
                    what="git rev-list").strip()
    if not text.isdigit():
        raise BuildError("unexpected git commit count: %r" % text)
    return text


def resolve_project_root(value=None, environment=None):
    """Absolute film-scan-calibration checkout path: --project, FILMSCAN_PROJECT,
    or the parent folder when this app checkout sits inside the project."""
    env = os.environ if environment is None else environment
    if value:
        return Path(value).expanduser().resolve()
    project = env.get("FILMSCAN_PROJECT")
    if project:
        return Path(project).expanduser().resolve()
    parent = APP_ROOT.parent
    if (parent / "engine").is_dir() and (parent / "data").is_dir():
        return parent.resolve()
    raise BuildError(
        "no film-scan-calibration checkout: pass --project PATH, set FILMSCAN_PROJECT, "
        "or run from the project's app folder")


# ------------------------------------------------------------------ plan ---

def design_assets():
    """The app's design files: tokens, the icon source and the template icons."""
    assets = ["app/design/tokens.json", "app/design/icon/app_icon.svg"]
    assets.extend("app/design/icons/" + name for name in TEMPLATE_SVGS)
    return tuple(assets)


def design_sources():
    """APP_ROOT-relative sources of design_assets()."""
    return tuple(asset[len("app/"):] for asset in design_assets())


def app_copy_plan():
    """APP_ROOT paths the bundle copies under Contents/Resources/design."""
    return design_sources()


def bundle_layout(bundle):
    """Paths inside Film Scan.app that Bootstrap.resolve() reads at run time."""
    bundle = Path(bundle)
    contents = bundle / "Contents"
    resources = contents / "Resources"
    project = resources / "project"
    design = resources / "design"
    calibration = resources / "calibration"
    licenses = resources / "licenses"
    frameworks = contents / "Frameworks"
    return {
        "bundle": bundle,
        "contents": contents,
        "macos": contents / "MacOS",
        "executable": contents / "MacOS" / APP_NAME,
        "service": contents / "MacOS" / SWIFT_SERVICE_PRODUCT,
        "info_plist": contents / "Info.plist",
        "frameworks": frameworks,
        "dylib": frameworks / SCANCORE_LIBRARY,
        "resources": resources,
        "project": project,
        "design": design,
        "tokens": design / "tokens.json",
        "design_icons": design / "icons",
        "calibration": calibration,
        "catalogue": calibration / "catalogue.json",
        "licenses": licenses,
        "bin": resources / "bin",
        "exiftool_wrapper": resources / "bin" / "exiftool",
        "exiftool": resources / "exiftool",
        "icns": resources / "app.icns",
        "build_info": project / "app_build.json",
    }


def swift_build_command(package_dir=None):
    package_dir = Path(package_dir if package_dir is not None else SWIFT_PACKAGE_DIR)
    # Swift 5 embeds #file / precondition paths; the bundle must not carry the
    # build machine's home folder.
    return ["swift", "build", *SWIFT_BUILD_FLAGS,
            "-Xswiftc", "-file-prefix-map",
            "-Xswiftc", "%s=." % package_dir,
            "--package-path", str(package_dir)]


def swift_product_path(package_dir=None, product=SWIFT_PRODUCT):
    package_dir = Path(package_dir if package_dir is not None else SWIFT_PACKAGE_DIR)
    return package_dir / ".build" / "release" / product


# ------------------------------------------------------------- native plan ---

def spectral_sensitivity_files():
    """C-41 stocks' spectral sensitivity tables in data/films."""
    return tuple("data/films/%s_spectral_sensitivity.json" % prefix
                 for _id, prefix, _cube in C41_STOCKS
                 if prefix not in NO_SPECTRAL_SENSITIVITY)


def expected_c41_stock_ids():
    """C-41 stock keys with model data: every stock except those without sensitivity."""
    return tuple(stock_id for stock_id, prefix, _cube in C41_STOCKS
                 if prefix not in NO_SPECTRAL_SENSITIVITY)


def validate_camera_name(camera):
    if (not camera or "/" in camera or "\\" in camera
            or camera in (".", "..")):
        raise BuildError("invalid camera folder name: %r" % camera)


def native_project_files(project, cameras):
    """Project files the native service reads at run time, relative to project.

    Raises BuildError naming any needed input the checkout does not carry.
    """
    project = Path(project)
    missing = []
    files = []

    def need(rel):
        if (project / rel).is_file():
            files.append(rel)
        else:
            missing.append(rel)

    for rel in NATIVE_DCTLS:
        need(rel)
    for rel in NATIVE_OPTIONAL:
        if (project / rel).is_file():
            files.append(rel)

    for rel in spectral_sensitivity_files():
        need(rel)

    for camera in cameras:
        validate_camera_name(camera)
        for folder in ("data/cameras", "data/sensors"):
            rel = "%s/%s_ssf.json" % (folder, camera)
            if (project / rel).is_file():
                files.append(rel)

    display_p3 = project / "builds" / "print" / "DisplayP3"
    print_cubes = sorted(p.name for p in display_p3.glob("*.cube")
                         if display_p3.is_dir() and p.is_file()) \
        if display_p3.is_dir() else []
    if not print_cubes:
        missing.append("builds/print/DisplayP3/*.cube")
    else:
        for name in print_cubes:
            files.append("builds/print/DisplayP3/" + name)
        for _id, _prefix, cube_prefix in C41_STOCKS:
            if not any(name.startswith(cube_prefix + "_") and name.endswith("_DisplayP3.cube")
                       for name in print_cubes):
                missing.append("builds/print/DisplayP3/%s_*_DisplayP3.cube" % cube_prefix)
        for _id, cube_prefix in MINILAB_CUBES:
            need("builds/print/DisplayP3/%s_Minilab_DisplayP3.cube" % cube_prefix)
        for _id, cube_prefix in MINILAB_SP3000_CUBES:
            need("builds/print/DisplayP3/%s_MinilabSP3000_DisplayP3.cube" % cube_prefix)

    for camera in cameras:
        validate_camera_name(camera)
        has_ssf = (project / "data" / "cameras" / ("%s_ssf.json" % camera)).is_file()
        found_family = False
        if has_ssf:
            for _id, _prefix, cube_prefix in C41_STOCKS:
                rel = "builds/%s/c41/%s_StatusM.cube" % (camera, cube_prefix)
                need(rel)
                if rel not in missing:
                    found_family = True
        ecn2 = "builds/%s/ecn2/Vision3 to ADX16.cube" % camera
        if (project / ecn2).is_file():
            files.append(ecn2)
            found_family = True
        if not found_family and ecn2 not in missing:
            missing.append("builds/%s/c41/*_StatusM.cube or builds/%s/ecn2/Vision3 to ADX16.cube"
                           % (camera, camera))

    if missing:
        raise BuildError("Missing project inputs: " + ", ".join(sorted(set(missing))))
    return sorted(set(files))


def expected_pack_dirs(project_files, cameras):
    """(relative folder under Resources/calibration, manifest format) pairs."""
    project_files = set(project_files)
    expected = []
    ssf_cameras = [c for c in cameras
                   if "data/cameras/%s_ssf.json" % c in project_files]
    ecn2_cameras = [c for c in cameras
                    if "builds/%s/ecn2/Vision3 to ADX16.cube" % c in project_files]
    for camera in ssf_cameras:
        for stock in expected_c41_stock_ids():
            expected.append(("%s/%s/setup" % (camera, stock), SETUP_PACK_FORMAT))
            for light in MODEL_LIGHTS:
                expected.append(("%s/%s/%s" % (camera, stock, light), MODEL_PACK_FORMAT))
    for camera in ecn2_cameras:
        for stock in ECN2_STOCKS:
            expected.append(("%s/ecn2/%s" % (camera, stock), ECN2_PACK_FORMAT))
    return expected


def _cube_sensor(path):
    """Sensor name from an ADX16 cube's `# sensor:` header line."""
    with open(str(path), "r", encoding="utf-8", errors="replace") as handle:
        for _ in range(40):
            line = handle.readline()
            if not line:
                break
            match = re.match(r"#\s*sensor:\s*(.+?)\s*$", line)
            if match:
                return match.group(1)
    return ""


def project_camera_folders(project):
    """Camera folders under builds/ with a family the bundle can carry.

    A folder counts when its C-41 family has Status M cubes and a
    data/cameras sensitivity file, or its ECN-2 cube names a sensor in
    data/cameras or data/sensors (or "none"). The experimental monochrome
    builds name a sensor kept outside data/.
    """
    project = Path(project)
    builds = project / "builds"
    if not builds.is_dir():
        return []
    cameras_dir = project / "data" / "cameras"
    sensors_dir = project / "data" / "sensors"
    out = []
    for entry in sorted(builds.iterdir()):
        if not entry.is_dir() or entry.name.startswith("_") or entry.name == "print":
            continue
        c41_dir = entry / "c41"
        has_c41 = ((cameras_dir / ("%s_ssf.json" % entry.name)).is_file()
                   and c41_dir.is_dir()
                   and any(c41_dir.glob("*_StatusM.cube")))
        has_ecn2 = False
        cube = entry / "ecn2" / "Vision3 to ADX16.cube"
        if cube.is_file():
            sensor = _cube_sensor(cube)
            if sensor.startswith("none"):
                has_ecn2 = True
            else:
                name = sensor if sensor.endswith(".json") else sensor + "_ssf.json"
                has_ecn2 = ((cameras_dir / name).is_file()
                            or (sensors_dir / name).is_file())
        if has_c41 or has_ecn2:
            out.append(entry.name)
    return out


def engine_catalogues(project):
    """C-41 stocks, ECN-2 stocks and lights from the project's engine registries."""
    project = Path(project)
    for path in (project, project / "engine" / "scan",
                 project / "engine" / "c41", project / "engine" / "colorchecker"):
        text = str(path)
        if text not in sys.path:
            sys.path.append(text)
    import portra_stocks
    import colorchecker_calibration_gui as ccg
    from engine.ecn2 import v3_scene_engine as v3
    c41 = [(key, record["file_prefix"], portra_stocks.cube_prefix(record))
           for key, record in portra_stocks.STOCKS.items()]
    ecn2 = list(v3.STOCKS)
    lights = [token for _label, token in ccg.LIGHTS]
    return c41, ecn2, lights


def pack_formats(packaging_dir=None):
    """(module file name, value) for every pack format constant in packaging.

    A manifest's "format" is the module's FORMAT, or its FORMAT_VERSION when the
    module names no FORMAT (the model pack).
    """
    folder = Path(packaging_dir or PACKAGING_DIR) / "calibration_packs"
    found = []
    if not folder.is_dir():
        return found
    for path in sorted(folder.glob("*.py")):
        try:
            tree = ast.parse(path.read_text(encoding="utf-8"), filename=str(path))
        except (OSError, SyntaxError):
            continue
        constants = {}
        for node in tree.body:
            if not isinstance(node, ast.Assign):
                continue
            for target in node.targets:
                if (isinstance(target, ast.Name)
                        and target.id in ("FORMAT", "FORMAT_VERSION")):
                    try:
                        constants[target.id] = ast.literal_eval(node.value)
                    except (ValueError, SyntaxError):
                        continue
        value = constants.get("FORMAT", constants.get("FORMAT_VERSION"))
        if value is not None:
            found.append((path.name, value))
    return found


def check_project_lists(project, packaging_dir=None):
    """Fail naming every project camera folder, stock, light or pack format
    that the project data carries and build_app.py's lists lack."""
    project = Path(project)
    problems = []
    missing_cams = [camera for camera in project_camera_folders(project)
                    if camera not in DEFAULT_CAMERAS]
    if missing_cams:
        problems.append("camera folder(s) missing from DEFAULT_CAMERAS: "
                        + ", ".join(missing_cams))
    c41_engine, ecn2_engine, lights_engine = engine_catalogues(project)
    known_c41 = {item[0] for item in C41_STOCKS}
    missing_c41 = [key for key, _prefix, _cube in c41_engine if key not in known_c41]
    if missing_c41:
        problems.append("C-41 stock(s) missing from C41_STOCKS: "
                        + ", ".join(missing_c41))
    missing_ecn2 = [key for key in ecn2_engine if key not in ECN2_STOCKS]
    if missing_ecn2:
        problems.append("ECN-2 stock(s) missing from ECN2_STOCKS: "
                        + ", ".join(missing_ecn2))
    missing_lights = [token for token in lights_engine
                      if token.replace(":", "") not in MODEL_LIGHTS]
    if missing_lights:
        problems.append("light(s) missing from MODEL_LIGHTS: "
                        + ", ".join(missing_lights))
    known_c41_prefixes = {item[2]: item[0] for item in C41_STOCKS}
    minilab_prefixes = {prefix: stock_id for stock_id, prefix in MINILAB_CUBES}
    for stock_id, prefix in MINILAB_CUBES:
        if known_c41_prefixes.get(prefix) != stock_id:
            problems.append("MINILAB_CUBES entry %s does not match C41_STOCKS"
                            % stock_id)
        cube = project / "builds" / "print" / "DisplayP3" / (
            "%s_Minilab_DisplayP3.cube" % prefix)
        if not cube.is_file():
            problems.append("minilab cube missing: " + cube.relative_to(project).as_posix())
    minilab_sp3000_prefixes = {prefix: stock_id
                               for stock_id, prefix in MINILAB_SP3000_CUBES}
    for stock_id, prefix in MINILAB_SP3000_CUBES:
        if known_c41_prefixes.get(prefix) != stock_id:
            problems.append("MINILAB_SP3000_CUBES entry %s does not match C41_STOCKS"
                            % stock_id)
        cube = project / "builds" / "print" / "DisplayP3" / (
            "%s_MinilabSP3000_DisplayP3.cube" % prefix)
        if not cube.is_file():
            problems.append("minilab SP-3000 cube missing: "
                            + cube.relative_to(project).as_posix())
    minilab_dir = project / "builds" / "print" / "DisplayP3"
    if minilab_dir.is_dir():
        for cube in sorted(minilab_dir.glob("*_Minilab_DisplayP3.cube")):
            prefix = cube.name[:-len("_Minilab_DisplayP3.cube")]
            if prefix not in minilab_prefixes:
                problems.append("minilab cube missing from MINILAB_CUBES: " + cube.name)
        for cube in sorted(minilab_dir.glob("*_MinilabSP3000_DisplayP3.cube")):
            prefix = cube.name[:-len("_MinilabSP3000_DisplayP3.cube")]
            if prefix not in minilab_sp3000_prefixes:
                problems.append("minilab SP-3000 cube missing from "
                                "MINILAB_SP3000_CUBES: " + cube.name)
    engine_file = project / COLOUR_MATRIX_ENGINE_FILE
    if not engine_file.is_file():
        problems.append("Colour matrix engine file missing: " + COLOUR_MATRIX_ENGINE_FILE)
    known_formats = {SETUP_PACK_FORMAT, ECN2_PACK_FORMAT, MODEL_PACK_FORMAT,
                     CATALOGUE_FORMAT}
    missing_formats = ["%s=%r" % (name, value)
                       for name, value in pack_formats(packaging_dir)
                       if value not in known_formats]
    if missing_formats:
        problems.append("pack format(s) missing from build_app.py's constants: "
                        + ", ".join(missing_formats))
    if problems:
        raise BuildError("build lists out of date with the project data: "
                         + "; ".join(problems))


# ---------------------------------------------------------------- runtime ---

def require_build_python():
    """The interpreter running this script, checked for the pack builder's packages."""
    python = sys.executable
    if not python:
        raise BuildError(
            "cannot find the Python interpreter running build_app.py; run it with "
            "a Python 3 that has packaging/build-requirements.in installed")
    probe = "import numpy, scipy, colour"
    try:
        run([python, "-B", "-c", probe], what="build Python check")
    except BuildError as exc:
        raise BuildError(
            "the build Python (%s) needs NumPy, SciPy and colour-science to build the "
            "calibration packs and catalogue; install packaging/build-requirements.in with "
            "that interpreter (%s -m pip install -r %s): %s"
            % (python, python, REQUIREMENTS_FILE, exc))
    return python


def build_python_env(project):
    env = os.environ.copy()
    for key in ("PYTHONPATH", "PYTHONHOME", "PYTHONSTARTUP", "PYTHONNOUSERSITE"):
        env.pop(key, None)
    env["PYTHONDONTWRITEBYTECODE"] = "1"
    env["FILMSCAN_PROJECT"] = str(project)
    return env


def build_calibration_packs(project, resources, cameras, python):
    """Pre-build the chart calibration packs with the build Python."""
    out = resources / "calibration"
    script = PACKAGING_DIR / "calibration_packs" / "build.py"
    if not script.is_file():
        raise BuildError("Missing pack builder: %s" % script)
    command = [python, "-B", str(script), str(out), "--project", str(project)]
    for camera in cameras:
        command += ["--camera", camera]
    result = run(command, cwd=str(APP_ROOT), env=build_python_env(project),
                 what="calibration packs")
    for line in result.stdout.decode("utf-8", "replace").strip().splitlines():
        if line:
            log("  " + line)
    for camera in cameras:
        camera_dir = out / camera
        if not camera_dir.is_dir() or not any(camera_dir.rglob("manifest.json")):
            raise BuildError("calibration packs missing for camera %s under %s"
                             % (camera, out))
    return out


def build_catalogue(project, resources, python):
    """Write Resources/calibration/catalogue.json from the engine registries."""
    script = PACKAGING_DIR / "calibration_packs" / "catalogue.py"
    if not script.is_file():
        raise BuildError("Missing catalogue builder: %s" % script)
    result = run([python, "-B", str(script), str(resources), "--project", str(project)],
                 cwd=str(APP_ROOT), env=build_python_env(project), what="catalogue")
    for line in result.stdout.decode("utf-8", "replace").strip().splitlines():
        if line:
            log("  " + line)
    path = resources / "calibration" / "catalogue.json"
    if not path.is_file():
        raise BuildError("catalogue builder did not write %s" % path)
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        raise BuildError("cannot read %s: %s" % (path, exc))
    if not isinstance(data, dict) or data.get("format") != CATALOGUE_FORMAT:
        raise BuildError("%s is not a %s file" % (path, CATALOGUE_FORMAT))
    return path


# -------------------------------------------------------------- resources ---

def copy_source_file(source_root, rel, dest_root, dest_rel=None):
    source = Path(source_root) / rel
    if not source.is_file():
        raise BuildError("needed file missing from the checkout: %s" % rel)
    dest = Path(dest_root) / (rel if dest_rel is None else dest_rel)
    dest.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(str(source), str(dest))


def check_forbidden(bundle):
    """Refuse a bundle carrying a PDF, literature/ or a *_datasheet* folder."""
    bad = []
    for dirpath, dirnames, filenames in os.walk(str(bundle), followlinks=False):
        for name in dirnames:
            low = name.lower()
            if low == "literature" or fnmatch.fnmatch(low, "*_datasheet*"):
                bad.append(str(Path(dirpath) / name))
        for name in filenames:
            low = name.lower()
            if low.endswith(".pdf") or low == "literature":
                bad.append(str(Path(dirpath) / name))
    if bad:
        rels = [str(Path(p).relative_to(bundle)) for p in bad[:20]]
        raise BuildError("forbidden content in the bundle (PDF, literature/ or "
                         "*_datasheet* folder): " + "; ".join(rels))


def stage_native_project(project, resources, cameras):
    """Copy the project files the native service reads into Resources/project."""
    project = Path(project)
    root = resources / "project"
    root.mkdir(parents=True, exist_ok=True)
    files = native_project_files(project, cameras)
    for rel in files:
        copy_source_file(project, rel, root)
    return files


def install_design(resources):
    for rel in design_sources():
        dest_rel = rel[len("design/"):]
        copy_source_file(APP_ROOT, rel, resources / "design", dest_rel)


# --------------------------------------------------------------- exiftool ---

def locate_exiftool():
    prefix_text = run_text(["brew", "--prefix", "exiftool"],
                           what="brew --prefix exiftool").strip()
    if not prefix_text:
        raise BuildError("brew --prefix exiftool printed nothing")
    prefix = Path(os.path.realpath(prefix_text))
    script = None
    for candidate in (prefix / "libexec" / "bin" / "exiftool",
                      prefix / "bin" / "exiftool", prefix / "exiftool"):
        if candidate.is_file():
            try:
                with open(str(candidate), "rb") as fh:
                    head = fh.read(4096)
            except OSError:
                continue
            if b"Image::ExifTool" in head:
                script = candidate
                break
    if script is None:
        raise BuildError("cannot find ExifTool's Perl script under %s" % prefix)
    library = None
    for candidate in (prefix / "libexec" / "lib" / "perl5",
                      prefix / "libexec" / "lib",
                      prefix / "lib" / "perl5", prefix / "lib"):
        if (candidate / "Image" / "ExifTool.pm").is_file():
            library = candidate
            break
    if library is None:
        for found in sorted(prefix.glob("**/Image/ExifTool.pm")):
            library = found.parent.parent
            break
    if library is None:
        raise BuildError("cannot find ExifTool's Perl library under %s" % prefix)
    licence = None
    for name in ("README", "LICENSE", "LICENCE", "COPYING", "README.md"):
        candidate = prefix / name
        if candidate.is_file():
            licence = candidate
            break
    if licence is None:
        raise BuildError("cannot find ExifTool's licence file under %s" % prefix)
    return script, library, licence


def install_exiftool(resources):
    script, library, licence = locate_exiftool()
    dest = resources / "exiftool"
    dest.mkdir(parents=True, exist_ok=True)
    shutil.copy2(str(script), str(dest / "exiftool"))
    os.chmod(str(dest / "exiftool"), 0o755)

    # Drop the compiled XS modules: they are optional, are built for the
    # builder's Perl and link Homebrew libraries (brotli, xz), and ExifTool
    # runs pure Perl without them.
    def ignore(dirpath, names):
        if Path(dirpath) == library:
            return [name for name in names if name == "darwin-thread-multi-2level"]
        return []

    shutil.copytree(str(library), str(dest / "lib" / "perl5"),
                    symlinks=True, ignore=ignore)
    shutil.copy2(str(licence), str(dest / "README"))
    wrapper = resources / "bin" / "exiftool"
    wrapper.parent.mkdir(parents=True, exist_ok=True)
    wrapper.write_bytes(
        b"#!/bin/sh\n"
        b"# Bundled ExifTool: run the packaged Perl script with the bundled Perl library.\n"
        b"self=$0\n"
        b"case $self in\n"
        b"  */*) ;;\n"
        b"  *) self=$(command -v \"$self\") ;;\n"
        b"esac\n"
        b"here=$(CDPATH= cd -- \"$(dirname -- \"$self\")\" && pwd)\n"
        b"exec /usr/bin/perl -I\"$here/../exiftool/lib/perl5\" "
        b"\"$here/../exiftool/exiftool\" \"$@\"\n")
    os.chmod(str(wrapper), 0o755)


def install_native_licences(resources, project):
    """Licence texts for everything the native bundle carries."""
    dest = resources / "licenses"
    dest.mkdir(parents=True, exist_ok=True)
    sources = {
        "README": PACKAGING_DIR / "licenses" / "README",
        "NOTICE": Path(project) / "NOTICE",
        "app-LICENSE": APP_ROOT / "LICENSE",
        "engine-LICENSE": Path(project) / "LICENSE",
        "LICENSE-DATA": Path(project) / "LICENSE-DATA",
        "colour-science-LICENSE": PACKAGING_DIR / "licenses" / "colour-science-LICENSE",
        "rawtoaces-data-NOTICE": PACKAGING_DIR / "licenses" / "rawtoaces-data-NOTICE",
        "Apache-2.0": PACKAGING_DIR / "licenses" / "Apache-2.0",
    }
    for name, source in sources.items():
        if not Path(source).is_file():
            raise BuildError("Missing licence file: %s" % source)
        shutil.copyfile(str(source), str(dest / name))
    libraw = APP_ROOT / "native" / "third_party"
    for rel in ("LibRaw-0.22.3.NOTICE", "LibRaw-0.22.3/LICENSE.LGPL",
                "LibRaw-0.22.3/COPYRIGHT"):
        path = libraw / rel
        if not path.is_file():
            raise BuildError("Missing LibRaw notice: %s" % path)
        target = dest / "libraw" / path.name
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(str(path), str(target))


# ----------------------------------------------------------------- native ---

def build_scancore(bundle):
    log("building ScanCore")
    script = APP_ROOT / "native" / "build_scancore.sh"
    if not script.is_file():
        raise BuildError("Missing native build script: %s" % script)
    run(["/bin/sh", str(script)], what="ScanCore build")
    library = SWIFT_PACKAGE_DIR / ".build" / "scancore" / SCANCORE_LIBRARY
    if not library.is_file():
        raise BuildError("ScanCore build did not produce %s" % library)
    dest = bundle_layout(bundle)["dylib"]
    dest.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(str(library), str(dest))


def build_swift_app(bundle):
    package_dir = SWIFT_PACKAGE_DIR
    log("building the Swift package (release)")
    run(swift_build_command(package_dir), cwd=str(APP_ROOT), what="swift build")
    layout = bundle_layout(bundle)
    for product, dest in ((SWIFT_PRODUCT, layout["executable"]),
                          (SWIFT_SERVICE_PRODUCT, layout["service"])):
        binary = swift_product_path(package_dir, product)
        if not binary.is_file():
            raise BuildError("swift build did not produce %s" % binary)
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(str(binary), str(dest))
        # Remove the debug symbols and link-time object paths so the binary
        # carries no build path.
        run(["strip", "-S", str(dest)], what="strip")
        os.chmod(str(dest), 0o755)
    trim_bundle_rpaths(bundle)


def trim_bundle_rpaths(bundle):
    """Drop SwiftPM's development rpaths that resolve outside the bundle."""
    bundle_real = os.path.realpath(str(bundle))
    exec_dir = os.path.join(bundle_real, "Contents", "MacOS")
    for path in sorted(iter_macho_files(bundle)):
        loader_dir = os.path.dirname(os.path.realpath(str(path)))
        _deps, rpaths, _mins = macho_info(path)
        for rpath in rpaths:
            if rpath not in DEV_SCANCORE_RPATHS:
                continue
            if rpath.startswith("@loader_path"):
                base = loader_dir
                tail = rpath[len("@loader_path"):]
            else:
                base = exec_dir
                tail = rpath[len("@executable_path"):]
            target = os.path.normpath(os.path.join(base, tail.lstrip("/")))
            inside = target == bundle_real or target.startswith(bundle_real + os.sep)
            if not inside:
                run(["install_name_tool", "-delete_rpath", rpath, str(path)],
                    what="install_name_tool")


def write_build_info(root, revision, cameras, project_revision):
    info = {}
    if revision:
        info["revision"] = revision
    if project_revision:
        info["project_revision"] = project_revision
    info["version"] = APP_VERSION
    info["built"] = datetime.date.today().isoformat()
    info["cameras"] = list(cameras)
    (root / "app_build.json").write_text(json.dumps(info, indent=1) + "\n",
                                         encoding="utf-8")


# ------------------------------------------------------- plist and executable ---

def bundle_min_os(bundle):
    best = None
    best_text = None
    for path in iter_macho_files(bundle):
        _deps, _rpaths, mins = macho_info(path)
        for text in mins:
            value = parse_version(text)
            if best is None or value > best:
                best = value
                best_text = text
    if best_text is None:
        raise BuildError("no Mach-O minimum OS version found in the bundle")
    return best_text


def info_plist_dict(version, build_number, min_os=MIN_MACOS):
    return {
        "CFBundleDevelopmentRegion": "en",
        "CFBundleDisplayName": APP_NAME,
        "CFBundleExecutable": APP_NAME,
        "CFBundleIconFile": "app.icns",
        "CFBundleIdentifier": BUNDLE_ID,
        "CFBundleInfoDictionaryVersion": "6.0",
        "CFBundleName": APP_NAME,
        "CFBundlePackageType": "APPL",
        "CFBundleShortVersionString": version,
        "CFBundleVersion": build_number,
        "CFBundleSupportedPlatforms": ["MacOSX"],
        "LSApplicationCategoryType": "public.app-category.photography",
        "LSArchitecturePriority": ["arm64"],
        "LSMinimumSystemVersion": min_os,
        "NSDesktopFolderUsageDescription": USAGE_DESCRIPTION,
        "NSDocumentsFolderUsageDescription": USAGE_DESCRIPTION,
        "NSDownloadsFolderUsageDescription": USAGE_DESCRIPTION,
        "NSHighResolutionCapable": True,
        "NSPrincipalClass": "NSApplication",
        "NSRemovableVolumesUsageDescription": USAGE_DESCRIPTION,
        "NSRequiresAquaSystemAppearance": False,
        "NSUserNotificationAlertStyle": "alert",
    }


def write_info_plist(bundle, version, build_number, min_os):
    data = info_plist_dict(version, build_number, min_os)
    payload = plistlib.dumps(data, fmt=plistlib.FMT_XML, sort_keys=True)
    (bundle / "Contents" / "Info.plist").write_bytes(payload)


# -------------------------------------------------------------------- icon ---

def build_icon(bundle, tmp_dir):
    svg = APP_ROOT / "design" / "icon" / "app_icon.svg"
    if not svg.is_file():
        raise BuildError("icon source missing: %s" % svg)
    iconset = tmp_dir / (APP_NAME + ".iconset")
    iconset.mkdir(parents=True, exist_ok=True)
    script = tmp_dir / "render_icon.swift"
    script.write_text(ICON_SCRIPT, encoding="utf-8")
    env = os.environ.copy()
    for key in ("PYTHONPATH", "PYTHONSTARTUP", "PYTHONHOME"):
        env.pop(key, None)
    result = run(["swift", str(script), str(svg), str(iconset)],
                 cwd=str(tmp_dir), env=env, what="icon render")
    if "ICON_OK" not in result.stdout.decode("utf-8", "replace"):
        raise BuildError("icon render did not finish")
    icns = bundle_layout(bundle)["icns"]
    icns.parent.mkdir(parents=True, exist_ok=True)
    run(["iconutil", "-c", "icns", str(iconset), "-o", str(icns)], what="iconutil")


# ----------------------------------------------------------------- signing ---

def compress_cubes(root):
    """Store the cube tables with the file system's own compression: half the
    space on disk, the same bytes for every reader. ditto keeps it when the app
    is copied."""
    builds = root / "builds"
    packed = root / "builds.packed"
    if not builds.is_dir():
        return
    before = {p.relative_to(builds): sha256_file(p)
              for p in sorted(builds.rglob("*.cube"))}
    run(["ditto", "--hfsCompression", str(builds), str(packed)], what="ditto cubes")
    after = {p.relative_to(packed): sha256_file(p)
             for p in sorted(packed.rglob("*.cube"))}
    if before != after:
        raise BuildError("the compressed cubes differ from their sources")
    drop_path(builds)
    os.replace(str(packed), str(builds))


def sign_bundle(bundle):
    log("signing ad hoc, inside out")
    files = sorted(iter_macho_files(bundle), key=lambda p: len(p.parts), reverse=True)
    for path in files:
        run(["codesign", "--force", "--sign", "-", "--timestamp=none", str(path)],
            what="codesign")
    frameworks = sorted(
        (p for p in bundle.rglob("*.framework") if p.is_dir() and not p.is_symlink()),
        key=lambda p: len(p.parts), reverse=True)
    for framework in frameworks:
        run(["codesign", "--force", "--sign", "-", "--timestamp=none", str(framework)],
            what="codesign framework")
    run(["codesign", "--force", "--sign", "-", "--timestamp=none", str(bundle)],
        what="codesign bundle")
    run(["codesign", "--verify", "--deep", "--strict", "--verbose=2", str(bundle)],
        what="codesign verify")


# --------------------------------------------------------------- self-check ---

def file_contains_any(path, needles):
    maxlen = max(len(n) for n in needles)
    carry = b""
    with open(str(path), "rb") as fh:
        while True:
            chunk = fh.read(4 * 1024 * 1024)
            if not chunk:
                break
            buffer = carry + chunk
            for needle in needles:
                if needle in buffer:
                    return True
            carry = buffer[-(maxlen - 1):] if maxlen > 1 else b""
    return False


def scan_for_build_home(bundle):
    home = str(Path.home())
    real_home = os.path.realpath(home)
    needles = sorted({home.encode("utf-8"), real_home.encode("utf-8")},
                     key=len, reverse=True)
    failures = []
    for dirpath, _dirnames, filenames in os.walk(str(bundle), followlinks=False):
        for name in filenames:
            path = Path(dirpath) / name
            if path.is_symlink() or not path.is_file():
                continue
            try:
                hit = file_contains_any(path, needles)
            except OSError:
                continue
            if hit:
                failures.append(str(path.relative_to(bundle)))
    if failures:
        raise BuildError("the bundle contains the build home folder (%s) in files "
                         "written or copied by this build: %s"
                         % (home, ", ".join(failures[:10])))


def check_symlinks(bundle):
    root_real = os.path.realpath(str(bundle))
    bad = []
    for dirpath, dirnames, filenames in os.walk(str(bundle), followlinks=False):
        for name in list(dirnames) + list(filenames):
            path = Path(dirpath) / name
            if not os.path.islink(str(path)):
                continue
            target_real = os.path.realpath(str(path))
            inside = (target_real == root_real
                      or target_real.startswith(root_real + os.sep))
            if not inside:
                bad.append("%s -> %s" % (path.relative_to(bundle), os.readlink(str(path))))
    if bad:
        raise BuildError("symlink(s) leave the bundle: " + "; ".join(bad[:10]))


def check_macho_links(bundle):
    bundle_real = os.path.realpath(str(bundle))
    exec_dir = os.path.join(bundle_real, "Contents", "MacOS")
    problems = []
    for path in sorted(iter_macho_files(bundle)):
        rel = str(path.relative_to(bundle))
        deps, rpaths, _mins = macho_info(path)
        loader_dir = os.path.dirname(os.path.realpath(str(path)))
        resolved = []
        for rpath in rpaths:
            if rpath.startswith("@loader_path"):
                base = loader_dir
                tail = rpath[len("@loader_path"):]
            elif rpath.startswith("@executable_path"):
                base = exec_dir
                tail = rpath[len("@executable_path"):]
            else:
                if not (rpath.startswith("/usr/lib/") or rpath.startswith("/System/")
                        or rpath.startswith("/Library/Developer/CommandLineTools/")):
                    problems.append("%s: LC_RPATH outside the bundle and the system: %s"
                                    % (rel, rpath))
                continue
            target = os.path.normpath(os.path.join(base, tail.lstrip("/")))
            if target == bundle_real or target.startswith(bundle_real + os.sep):
                resolved.append(target)
            else:
                problems.append("%s: LC_RPATH leaves the bundle: %s" % (rel, rpath))
        for dep in deps:
            if dep.startswith("/usr/lib/") or dep.startswith("/System/"):
                continue
            if dep.startswith("@loader_path/"):
                target = os.path.normpath(
                    os.path.join(loader_dir, dep[len("@loader_path/"):]))
                if not (target == bundle_real or target.startswith(bundle_real + os.sep)):
                    problems.append("%s: dependency leaves the bundle: %s" % (rel, dep))
                elif not os.path.exists(target):
                    problems.append("%s: missing dependency: %s" % (rel, dep))
            elif dep.startswith("@executable_path/"):
                target = os.path.normpath(
                    os.path.join(exec_dir, dep[len("@executable_path/"):]))
                if not (target == bundle_real or target.startswith(bundle_real + os.sep)):
                    problems.append("%s: dependency leaves the bundle: %s" % (rel, dep))
                elif not os.path.exists(target):
                    problems.append("%s: missing dependency: %s" % (rel, dep))
            elif dep.startswith("@rpath/"):
                suffix = dep[len("@rpath/"):]
                if not any(os.path.exists(os.path.join(base, suffix))
                           for base in resolved):
                    problems.append("%s: @rpath dependency not found in the bundle: %s"
                                    % (rel, dep))
            else:
                problems.append("%s: links outside the bundle, /usr/lib and /System: %s"
                                % (rel, dep))
    if problems:
        raise BuildError("Mach-O link self-check failed (%d problem(s)):\n  %s"
                         % (len(problems), "\n  ".join(problems[:20])))


def check_macho_deployment(bundle):
    """Every Mach-O is arm64 with the app's minimum macOS."""
    problems = []
    for path in sorted(iter_macho_files(bundle)):
        rel = str(path.relative_to(bundle))
        header_text = run_text(["otool", "-hv", str(path)], what="otool -hv")
        load_text = run_text(["otool", "-l", str(path)], what="otool -l")
        _deps, build_versions = parse_otool_l(load_text)
        for problem in deployment_problems(parse_macho_archs(header_text),
                                           build_versions):
            problems.append("%s: %s" % (rel, problem))
    if problems:
        raise BuildError("Mach-O deployment self-check failed (%d problem(s)):\n  %s"
                         % (len(problems), "\n  ".join(problems[:20])))


def expected_bundle_file_roles(layout, project_files, cameras):
    """Bundle-relative files the build must place, mapped to their reader."""
    roles = {
        "Contents/Info.plist": "bundle metadata",
        "Contents/MacOS/%s" % APP_NAME: "the window executable",
        "Contents/MacOS/%s" % SWIFT_SERVICE_PRODUCT: "the service executable",
        "Contents/Frameworks/" + SCANCORE_LIBRARY: "ScanCore linked by the service",
        "Contents/Resources/app.icns": "the application icon",
        "Contents/Resources/bin/exiftool": "ExifTool wrapper on PATH",
        "Contents/Resources/exiftool/exiftool": "ExifTool script opened by Preflight",
        "Contents/Resources/exiftool/README": "ExifTool licence",
        "Contents/Resources/design/tokens.json": "UI theme tokens",
        "Contents/Resources/design/icon/app_icon.svg": "UI icon source",
        "Contents/Resources/calibration/catalogue.json": "CalibrationCatalogue",
        "Contents/Resources/project/app_build.json": "Paths.buildInfo",
    }
    for rel in design_sources():
        roles["Contents/Resources/design/" + rel[len("design/"):]] = "UI design asset"
    for rel in project_files:
        roles["Contents/Resources/project/" + rel] = "native service project input"
    licence_dir = "Contents/Resources/licenses/"
    for name in ("README", "NOTICE", "app-LICENSE", "engine-LICENSE", "LICENSE-DATA",
                 "colour-science-LICENSE", "rawtoaces-data-NOTICE", "Apache-2.0",
                 "libraw/LibRaw-0.22.3.NOTICE", "libraw/LICENSE.LGPL",
                 "libraw/COPYRIGHT"):
        roles[licence_dir + name] = "licence"
    return roles


def bundle_content_problems(bundle, project_files, cameras):
    """Reasons the bundle's file set is wrong; empty when every file is expected
    and every needed input is present."""
    bundle = Path(bundle)
    layout = bundle_layout(bundle)
    roles = expected_bundle_file_roles(layout, project_files, cameras)
    problems = []
    for rel in sorted(roles):
        if not (bundle / rel).is_file():
            problems.append("missing file: %s (%s)" % (rel, roles[rel]))

    allowed_prefixes = (
        "Contents/Resources/calibration/",
        "Contents/Resources/exiftool/",
        "Contents/_CodeSignature/",
    )

    def allowed(rel):
        if rel in roles:
            return True
        return any(rel.startswith(prefix) for prefix in allowed_prefixes)

    for dirpath, _dirnames, filenames in os.walk(str(bundle), followlinks=False):
        for name in sorted(filenames):
            path = Path(dirpath) / name
            if path.is_symlink() or not path.is_file():
                continue
            rel = path.relative_to(bundle).as_posix()
            low = name.lower()
            if low.endswith((".py", ".pyc", ".pyo")):
                problems.append("Python file in the bundle: " + rel)
                continue
            if low.endswith((".txt", ".pdf")):
                problems.append("text or PDF file in the bundle: " + rel)
                continue
            if not allowed(rel):
                problems.append("unexpected file in the bundle: " + rel)

    calibration = layout["calibration"]
    if calibration.is_dir():
        for entry in sorted(calibration.iterdir()):
            if entry.is_file():
                if entry.name != "catalogue.json":
                    problems.append("unexpected file in calibration: " + entry.name)
            elif entry.is_dir():
                if entry.name not in set(cameras):
                    problems.append("unexpected calibration folder: " + entry.name)
    catalogue_path = layout["catalogue"]
    if catalogue_path.is_file():
        try:
            data = json.loads(catalogue_path.read_text(encoding="utf-8"))
            if not isinstance(data, dict) or data.get("format") != CATALOGUE_FORMAT:
                problems.append("calibration catalogue has the wrong format")
        except (OSError, ValueError) as exc:
            problems.append("calibration catalogue is unreadable: %s" % exc)

    for rel_dir, fmt in expected_pack_dirs(project_files, cameras):
        folder = calibration / rel_dir
        manifest_path = folder / "manifest.json"
        if not manifest_path.is_file():
            problems.append("missing calibration pack: " + rel_dir)
            continue
        try:
            manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        except (OSError, ValueError) as exc:
            problems.append("unreadable pack manifest %s: %s" % (rel_dir, exc))
            continue
        if not isinstance(manifest, dict) or manifest.get("format") != fmt:
            problems.append("pack %s has format %r, expected %r"
                            % (rel_dir, manifest.get("format") if isinstance(manifest, dict)
                               else None, fmt))
            continue
        arrays = manifest.get("arrays")
        entries = []
        if isinstance(arrays, list):
            entries = arrays
        elif isinstance(arrays, dict):
            entries = list(arrays.values())
        for entry in entries:
            if not isinstance(entry, dict) or not isinstance(entry.get("file"), str):
                problems.append("pack %s has an invalid array entry" % rel_dir)
                break
            if not (folder / entry["file"]).is_file():
                problems.append("pack %s is missing array %s" % (rel_dir, entry["file"]))
                break
    return problems


def check_bundle_contents(bundle, project_files, cameras):
    problems = bundle_content_problems(bundle, project_files, cameras)
    if problems:
        raise BuildError("bundle content self-check failed (%d problem(s)):\n  %s"
                         % (len(problems), "\n  ".join(problems[:20])))


def clean_self_check_env():
    """The ExifTool check runs with only HOME, TMPDIR and PATH=/usr/bin:/bin."""
    return {
        "HOME": os.environ.get("HOME") or str(Path.home()),
        "TMPDIR": os.environ.get("TMPDIR") or tempfile.gettempdir(),
        "PATH": "/usr/bin:/bin",
    }


def verify_native_bundle(bundle, tmp_dir):
    """Start the bundled service, wait for ready, answer ping and settings."""
    layout = bundle_layout(bundle)
    service = layout["service"]
    if not service.is_file():
        raise BuildError("Missing native service: %s" % service)
    home = tmp_dir / "home"
    home.mkdir(parents=True, exist_ok=True)
    env = {
        "HOME": str(home),
        "TMPDIR": str(tmp_dir),
        "PATH": str(layout["bin"]) + ":/usr/bin:/bin",
        "FILMSCAN_PROJECT": str(layout["project"]),
        "FILMSCAN_CALIB_PACKS": str(layout["calibration"]),
        "FILMSCAN_SETTINGS": str(tmp_dir / "settings.json"),
        "FILMSCAN_LOG": str(tmp_dir / "filmscan.log"),
    }
    try:
        proc = subprocess.Popen(
            [str(service)], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            stderr=subprocess.PIPE, text=True, encoding="utf-8", env=env,
            cwd=str(tmp_dir), bufsize=1)
    except OSError as exc:
        raise BuildError("native service check failed: cannot run %s: %s" % (service, exc))
    # A thread reads the lines: several can arrive at once, and a wait on the
    # pipe would not see the ones already in Python's buffer.
    lines = queue.Queue()

    def read_lines():
        for line in proc.stdout:
            lines.put(line)
        lines.put(None)

    threading.Thread(target=read_lines, daemon=True).start()
    deadline = datetime.datetime.now() + datetime.timedelta(seconds=120)
    ready = None
    pong = None
    settings = None
    try:
        for message in ({"id": 1, "op": "ping"},
                        {"id": 2, "op": "settings.get", "args": {}}):
            proc.stdin.write(json.dumps(message) + "\n")
        proc.stdin.flush()
        while ready is None or pong is None or settings is None:
            remaining = (deadline - datetime.datetime.now()).total_seconds()
            if remaining <= 0:
                raise BuildError("native service check timed out")
            try:
                line = lines.get(timeout=remaining)
            except queue.Empty:
                raise BuildError("native service check timed out")
            if line is None:
                break
            if not line.strip():
                continue
            try:
                message = json.loads(line)
            except ValueError as exc:
                raise BuildError("native service wrote a non-JSON line %r: %s"
                                 % (line[:200], exc))
            if message.get("event") == "ready":
                ready = message
            elif message.get("id") == 1:
                pong = message
            elif message.get("id") == 2:
                settings = message
        if ready is None or ready.get("protocol") != 1:
            raise BuildError("native service did not send ready protocol 1: %r"
                             % (ready,))
        if pong is None or pong.get("ok") is not True or pong.get("result") != "pong":
            raise BuildError("native service did not answer ping: %r" % (pong,))
        if (settings is None or settings.get("ok") is not True
                or not isinstance(settings.get("result"), dict)):
            raise BuildError("native service did not answer settings.get: %r"
                             % (settings,))
    finally:
        try:
            proc.stdin.close()
        except Exception:
            pass
        try:
            status = proc.wait(timeout=30)
        except subprocess.TimeoutExpired:
            proc.kill()
            status = proc.wait(timeout=5)
        stderr = ""
        try:
            stderr = proc.stderr.read() or ""
        except Exception:
            pass
    if status != 0:
        raise BuildError("native service check failed (exit %d): %s"
                         % (status, stderr.strip()[-2000:]))


def self_check(bundle, tmp_dir, project_files, cameras):
    check_forbidden(bundle)
    scan_for_build_home(bundle)
    check_symlinks(bundle)
    check_macho_links(bundle)
    check_macho_deployment(bundle)
    check_bundle_contents(bundle, project_files, cameras)

    env = clean_self_check_env()
    exiftool = bundle / "Contents" / "Resources" / "bin" / "exiftool"
    try:
        result = subprocess.run([str(exiftool), "-ver"], env=env, cwd=str(tmp_dir),
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    except OSError as exc:
        raise BuildError("exiftool self-check failed: cannot run %s: %s" % (exiftool, exc))
    version_text = result.stdout.decode("utf-8", "replace").strip()
    error_text = result.stderr.decode("utf-8", "replace").strip()
    if result.returncode != 0 or not re.match(r"^\d+\.\d+", version_text):
        raise BuildError("exiftool self-check failed: exit %d, output %r, error %r"
                         % (result.returncode, version_text, error_text[:500]))

    verify_native_bundle(bundle, tmp_dir)


# ---------------------------------------------------------------- install ---

def dir_size(path):
    path = Path(path)
    try:
        if path.is_symlink() or path.is_file():
            return path.lstat().st_size
    except OSError:
        return 0
    if not path.is_dir():
        return 0
    total = 0
    for dirpath, _dirnames, filenames in os.walk(str(path), followlinks=False):
        for name in filenames:
            try:
                info = os.lstat(os.path.join(dirpath, name))
            except OSError:
                continue
            if stat.S_ISREG(info.st_mode):
                total += info.st_size
    return total


def human(size):
    return "%.1f MB" % (size / (1024.0 * 1024.0))


def print_sizes(bundle):
    layout = bundle_layout(bundle)
    contents = layout["contents"]
    resources = layout["resources"]
    project = layout["project"]
    parts = [
        ("Contents/MacOS", layout["macos"]),
        ("Contents/Frameworks", layout["frameworks"]),
        ("Contents/Resources/project", project),
        ("Contents/Resources/project/builds", project / "builds"),
        ("Contents/Resources/project/data", project / "data"),
        ("Contents/Resources/project/dctl", project / "dctl"),
        ("Contents/Resources/design", layout["design"]),
        ("Contents/Resources/calibration", layout["calibration"]),
        ("Contents/Resources/licenses", layout["licenses"]),
        ("Contents/Resources/exiftool", layout["exiftool"]),
        ("Contents/Resources/bin", layout["bin"]),
        ("Contents/Resources/app.icns", layout["icns"]),
        ("Contents/Info.plist", layout["info_plist"]),
        ("Contents/_CodeSignature", contents / "_CodeSignature"),
    ]
    print("size by part:")
    for label, path in parts:
        print("  %-42s %10s" % (label, human(dir_size(path))))
    print("  %-42s %10s" % ("total", human(dir_size(bundle))))


def install_bundle(tmp_app, out_dir):
    final = out_dir / (APP_NAME + ".app")
    backup = None
    if final.exists() or final.is_symlink():
        backup = out_dir / (".%s.app.old-%d" % (APP_NAME, os.getpid()))
        drop_path(backup)
        os.replace(str(final), str(backup))
    try:
        os.replace(str(tmp_app), str(final))
    except BaseException:
        if backup is not None and not final.exists():
            os.replace(str(backup), str(final))
        raise
    if backup is not None:
        remove_quietly(backup)
    return final


def make_zip(final_app, out_dir):
    zip_path = out_dir / (APP_NAME + ".zip")
    temp_zip = out_dir / (".%s.tmp-%d.zip" % (APP_NAME, os.getpid()))
    drop_path(temp_zip)
    try:
        run(["ditto", "-c", "-k", "--keepParent", str(final_app), str(temp_zip)],
            what="ditto zip")
        os.replace(str(temp_zip), str(zip_path))
    except BaseException:
        remove_quietly(temp_zip)
        raise
    return zip_path


def parse_args(argv):
    parser = argparse.ArgumentParser(
        description="Build the self-contained Film Scan.app bundle for Apple silicon.")
    parser.add_argument("--project", default=None, metavar="PATH",
                        help="film-scan-calibration checkout (default: FILMSCAN_PROJECT, "
                             "else the parent folder of this app)")
    parser.add_argument("--out", default=None,
                        help="output directory (default: %s)" % (CACHE_DIR / "out"))
    parser.add_argument("--camera", action="append", default=None, metavar="FOLDER",
                        help="camera folder under builds/ to include (repeatable; "
                             "default: every published camera)")
    parser.add_argument("--zip", action="store_true",
                        help="also write Film Scan.zip beside the app")
    return parser.parse_args(argv)


def main(argv=None):
    args = parse_args(sys.argv[1:] if argv is None else argv)
    previous_signals = {}
    for sig in (signal.SIGINT, signal.SIGTERM):
        previous_signals[sig] = signal.getsignal(sig)
        signal.signal(sig, interrupt_build)
    try:
        if sys.version_info < (3, 9):
            raise BuildError("Python 3.9 or newer is required to run the build")
        require_tools(["swift", "cc", "otool", "install_name_tool", "strip",
                       "codesign", "iconutil", "ditto", "brew"])
        global PROJECT_ROOT
        PROJECT_ROOT = resolve_project_root(args.project)
        if not PROJECT_ROOT.is_dir():
            raise BuildError("project checkout not found: %s" % PROJECT_ROOT)
        for path in (REQUIREMENTS_FILE, SWIFT_PACKAGE_DIR / "Package.swift"):
            if not path.is_file():
                raise BuildError("missing packaging file: %s" % path)

        out_dir = Path(args.out).expanduser().resolve() if args.out else (CACHE_DIR / "out")
        for label, base in (("app checkout", APP_ROOT), ("project checkout", PROJECT_ROOT)):
            base_real = os.path.realpath(str(base))
            try:
                inside = os.path.commonpath([str(out_dir), base_real]) == base_real
            except ValueError:
                inside = False
            if inside:
                raise BuildError("--out must not be inside the %s: %s" % (label, out_dir))
        try:
            out_dir.mkdir(parents=True, exist_ok=True)
        except OSError as exc:
            raise BuildError("cannot create the output directory %s: %s" % (out_dir, exc))

        cameras = []
        for camera in (args.camera or DEFAULT_CAMERAS):
            validate_camera_name(camera)
            if camera not in cameras:
                cameras.append(camera)

        app_version = read_app_version()
        revision = git_revision(APP_ROOT)
        project_revision = git_revision(PROJECT_ROOT)
        build_number = commit_count(APP_ROOT) or "0"
        log("version %s, revision %s, project revision %s, build %s, cameras %s"
            % (app_version, revision or "none", project_revision or "none",
               build_number, ", ".join(cameras)))

        python = require_build_python()
        check_project_lists(PROJECT_ROOT)

        tmp_root = Path(tempfile.mkdtemp(prefix=".%s.app.build-" % APP_NAME,
                                         dir=str(out_dir)))
        try:
            bundle = tmp_root / (APP_NAME + ".app")
            layout = bundle_layout(bundle)
            layout["macos"].mkdir(parents=True)
            layout["resources"].mkdir(parents=True)
            layout["frameworks"].mkdir(parents=True)

            log("step 1: ScanCore")
            build_scancore(bundle)

            log("step 2: Swift executables")
            build_swift_app(bundle)

            log("step 3: project inputs")
            project_files = stage_native_project(PROJECT_ROOT, layout["resources"], cameras)
            write_build_info(layout["project"], revision, cameras, project_revision)
            log("  %d project file(s) staged" % len(project_files))

            log("step 4: design assets")
            install_design(layout["resources"])

            log("step 5: exiftool")
            install_exiftool(layout["resources"])

            log("step 6: licences")
            install_native_licences(layout["resources"], PROJECT_ROOT)

            log("step 7: calibration packs and catalogue")
            build_calibration_packs(PROJECT_ROOT, layout["resources"], cameras, python)
            build_catalogue(PROJECT_ROOT, layout["resources"], python)

            log("step 8: Info.plist")
            highest = bundle_min_os(bundle)
            write_info_plist(bundle, app_version, build_number, MIN_MACOS)
            log("  LSMinimumSystemVersion %s (highest label in a bundled binary: %s)"
                % (MIN_MACOS, highest))

            log("step 9: application icon")
            build_icon(bundle, tmp_root)

            log("step 9b: compressed cubes")
            compress_cubes(layout["project"])

            log("step 10: ad hoc code signature")
            sign_bundle(bundle)

            log("step 11: self-check")
            self_check(bundle, tmp_root, project_files, cameras)

            log("installing the bundle into %s" % out_dir)
            final_app = install_bundle(bundle, out_dir)
            zip_path = make_zip(final_app, out_dir) if args.zip else None

            print_sizes(final_app)
            if zip_path is not None:
                print("zip: %s (%s)" % (zip_path, human(zip_path.stat().st_size)))
            print("app: %s" % final_app)
            return 0
        finally:
            remove_quietly(tmp_root)
    except BuildError as exc:
        print("build failed: %s" % exc, file=sys.stderr)
        return 1
    finally:
        for sig, handler in previous_signals.items():
            signal.signal(sig, handler)


if __name__ == "__main__":
    raise SystemExit(main())
