#!/usr/bin/env python3
"""Static checks of the native Film Scan.app bundle: file set, Mach-O links and
rpaths, every library reachable from the window and the service.

Usage: isolated_bundle.py APP PROJECT
Exit 0 and print BUNDLE_OK when the bundle passes; print FAIL and exit 1
otherwise. Reuses build_app.py's refusal rules.
"""
import json
import os
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))
import build_app  # noqa: E402

SYSTEM_PREFIXES = (
    "/usr/lib/", "/System/Library/", "/System/", "/Library/Developer/CommandLineTools/",
)


def fail(message):
    print("FAIL: %s" % message)
    raise SystemExit(1)


def resolve_rpath(rpath, loader_dir, exec_dir):
    if rpath.startswith("@loader_path"):
        return os.path.normpath(os.path.join(loader_dir, rpath[len("@loader_path"):].lstrip("/")))
    if rpath.startswith("@executable_path"):
        return os.path.normpath(os.path.join(exec_dir, rpath[len("@executable_path"):].lstrip("/")))
    return rpath


def inside(path, root):
    return path == root or path.startswith(root + os.sep)


def walk_loads(bundle, bundle_real, exec_dir):
    """Every dependency reachable from the window executable and the service."""
    starts = [bundle / "Contents" / "MacOS" / build_app.APP_NAME,
              bundle / "Contents" / "MacOS" / build_app.SWIFT_SERVICE_PRODUCT]
    visited = set()
    queue = [str(path) for path in starts]
    problems = []
    while queue:
        current = queue.pop(0)
        real = os.path.realpath(current)
        if real in visited:
            continue
        visited.add(real)
        deps, rpaths, _mins = build_app.macho_info(Path(real))
        loader_dir = os.path.dirname(real)
        resolved_rpaths = [resolve_rpath(rpath, loader_dir, exec_dir) for rpath in rpaths]
        for dep in deps:
            if dep.startswith(("/usr/lib/", "/System/")):
                continue
            if dep.startswith("@rpath/"):
                suffix = dep[len("@rpath/"):]
                targets = [os.path.normpath(os.path.join(base, suffix))
                           for base in resolved_rpaths]
                found = next((t for t in targets
                              if inside(t, bundle_real) and os.path.exists(t)), None)
                if found is None:
                    problems.append("%s depends on %s, not found inside the bundle"
                                    % (os.path.relpath(real, bundle_real), dep))
                    continue
                queue.append(found)
            elif dep.startswith("@loader_path/"):
                target = os.path.normpath(
                    os.path.join(loader_dir, dep[len("@loader_path/"):]))
                if not inside(target, bundle_real) or not os.path.exists(target):
                    problems.append("%s depends on %s outside the bundle"
                                    % (os.path.relpath(real, bundle_real), dep))
                    continue
                queue.append(target)
            elif dep.startswith("@executable_path/"):
                target = os.path.normpath(
                    os.path.join(exec_dir, dep[len("@executable_path/"):]))
                if not inside(target, bundle_real) or not os.path.exists(target):
                    problems.append("%s depends on %s outside the bundle"
                                    % (os.path.relpath(real, bundle_real), dep))
                    continue
                queue.append(target)
            else:
                problems.append("%s links outside the bundle and macOS: %s"
                                % (os.path.relpath(real, bundle_real), dep))
    return visited, problems


def check_rpaths(bundle, bundle_real):
    exec_dir = os.path.join(bundle_real, "Contents", "MacOS")
    problems = []
    for path in sorted(build_app.iter_macho_files(bundle)):
        _deps, rpaths, _mins = build_app.macho_info(path)
        real = os.path.realpath(str(path))
        loader_dir = os.path.dirname(real)
        rel = os.path.relpath(real, bundle_real)
        for rpath in rpaths:
            if rpath.startswith(("/usr/lib/", "/System/", "/Library/Developer/CommandLineTools/")):
                continue
            target = resolve_rpath(rpath, loader_dir, exec_dir)
            if not rpath.startswith(("@loader_path", "@executable_path")):
                problems.append("%s: LC_RPATH outside the bundle and macOS: %s" % (rel, rpath))
            elif not inside(target, bundle_real):
                problems.append("%s: LC_RPATH leaves the bundle: %s" % (rel, rpath))
            elif not os.path.isdir(target):
                if rpath in build_app.DEV_SCANCORE_RPATHS:
                    continue
                problems.append("%s: LC_RPATH points to a missing folder: %s" % (rel, rpath))
    return problems


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    if len(argv) != 2:
        print("usage: isolated_bundle.py APP PROJECT", file=sys.stderr)
        return 2
    bundle = Path(argv[0]).resolve()
    project = Path(argv[1]).resolve()
    exec_dir = os.path.realpath(str(bundle / "Contents" / "MacOS"))
    bundle_real = os.path.realpath(str(bundle))
    try:
        build_app.check_forbidden(bundle)
        build_app.check_symlinks(bundle)
        build_app.check_macho_links(bundle)
        build_app.check_macho_deployment(bundle)
        problems = check_rpaths(bundle, bundle_real)
        if problems:
            fail("LC_RPATH check failed: " + "; ".join(problems[:10]))
        reached, problems = walk_loads(bundle, bundle_real, exec_dir)
        if problems:
            fail("library load walk failed: " + "; ".join(problems[:10]))
        project_dir = bundle / "Contents" / "Resources" / "project"
        project_files = sorted(
            path.relative_to(project_dir).as_posix()
            for path in project_dir.rglob("*") if path.is_file())
        info = json.loads((project_dir / "app_build.json").read_text(encoding="utf-8"))
        cameras = list(info.get("cameras") or [])
        problems = build_app.bundle_content_problems(bundle, project_files, cameras)
        if problems:
            fail("bundle content check failed (%d problem(s)): %s"
                 % (len(problems), "; ".join(problems[:10])))
        build_app.check_project_lists(project)
    except build_app.BuildError as exc:
        fail(str(exc))
    print("BUNDLE_OK: %d Mach-O file(s) linked inside the bundle and macOS, "
          "%d loaded from the window and the service, bundle content complete"
          % (len(list(build_app.iter_macho_files(bundle))), len(reached)))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
