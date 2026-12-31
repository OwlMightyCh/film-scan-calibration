"""Build the C-41 and ECN-2 chart calibration packs for ScanCore.

Writes one folder per pack: for C-41, <out>/<camera>/<stock>/setup plus one
<out>/<camera>/<stock>/<light> model pack per app light; for ECN-2,
<out>/<camera>/ecn2/<stock>. The packs hold precomputed model data only.
"""
import argparse
import json
import os
import shutil
import sys
import tempfile
from pathlib import Path

from . import (calib_ecn2_pack, calib_model_pack, calib_setup_pack,
               calibration_rules, paths)

LIGHTS = calib_model_pack.LIGHTS
PAPERS = ("PortraEndura", "Minilab")


def _root(project=None):
    return paths.root(project)


def _stock_prefix(stock):
    paths.add_engine_paths()
    import portra_stocks as ps
    if stock not in ps.STOCKS:
        raise ValueError("calib_packs: unknown stock %r" % (stock,))
    rec = ps.STOCKS[stock]
    return rec["file_prefix"], ps.cube_prefix(rec)


def _paper_token(root, stock):
    paths.add_engine_paths()
    import colorchecker_calibration_gui as CCG
    return CCG.paper_for(stock)


def eligible_stocks(project=None):
    """C-41 stocks the app offers (sensitivity data and print cube present)."""
    paths.add_engine_paths(project)
    import portra_stocks as ps
    import colorchecker_calibration_gui as CCG
    out = []
    for key in ps.STOCKS:
        if not (CCG.ROOT / "data" / "films"
                / ("%s_spectral_sensitivity.json" % CCG.r41.stock_stem(key))).is_file():
            continue
        try:
            paper = CCG.paper_for(key)
        except ValueError:
            continue
        if not CCG.r41.print_path(key, paper).is_file():
            continue
        out.append(key)
    return out


def eligible_cameras(stock, project=None):
    """Camera folders with the stock's Status M cube and the camera's SSF file."""
    root = _root(project)
    paths.add_engine_paths(project)
    import portra_stocks as ps
    import route_c41 as r41
    prefix = ps.cube_prefix(ps.STOCKS[stock])
    builds = root / "builds"
    out = []
    if not builds.is_dir():
        return out
    for d in sorted(p for p in builds.iterdir() if p.is_dir() and not p.name.startswith("_")):
        if not (d / "c41" / ("%s_StatusM.cube" % prefix)).is_file():
            continue
        if not (root / "data" / "cameras" / ("%s_ssf.json" % d.name)).is_file():
            continue
        out.append(d.name)
    return out


def ecn2_cameras(project=None):
    """Camera folders holding an ECN-2 ADX16 table (the monochrome ones included)."""
    root = _root(project)
    builds = root / "builds"
    out = []
    if not builds.is_dir():
        return out
    for d in sorted(p for p in builds.iterdir() if p.is_dir() and not p.name.startswith("_")):
        if (d / "ecn2" / "Vision3 to ADX16.cube").is_file():
            out.append(d.name)
    return out


def ecn2_sensor_problem(camera, project=None):
    """None when the camera's ECN-2 cube sensor data resolves, else the reason.

    A cube naming a sensor file outside data/cameras and data/sensors (the
    IMX455 monochrome builds) needs experiments/monochrome-qe, which a clone
    does not carry.
    """
    root = _root(project)
    paths.add_engine_paths(project)
    import route_ecn2 as r2
    from engine.ecn2 import v3_scene_engine as v3
    cube = root / "builds" / camera / "ecn2" / "Vision3 to ADX16.cube"
    if not cube.is_file():
        return "ECN-2 cube missing: %s" % cube
    try:
        sensor_value = r2.cube_sensor(str(cube))
    except (OSError, SystemExit) as exc:
        return "cannot read the cube's sensor header: %s" % exc
    sensor_arg = r2.sensor_arg("none" if sensor_value.startswith("none") else sensor_value)
    try:
        v3.resolve_sensor(sensor_arg)
        return None
    except SystemExit:
        pass
    name = sensor_value if sensor_value.endswith(".json") else sensor_value + "_ssf.json"
    for sub in ("sensor", "sensor_photon"):
        if (root / "experiments" / "monochrome-qe" / sub / name).is_file():
            return None
    return ("sensor file %s is not in data/cameras, data/sensors or "
            "experiments/monochrome-qe" % name)


def _valid_arrays(folder, entries):
    import hashlib
    for name, entry in entries:
        try:
            path = Path(folder) / entry["file"]
            if not path.is_file() or hashlib.sha256(path.read_bytes()).hexdigest() != entry["sha256"]:
                return False
        except (KeyError, TypeError, OSError):
            return False
    return True


def _valid_pack(folder, fmt, version=None):
    import json as _json
    try:
        manifest = _json.loads((Path(folder) / "manifest.json").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return False
    if not isinstance(manifest, dict) or manifest.get("format") != fmt:
        return False
    if version is not None and manifest.get("version") != version:
        return False
    arrays = manifest.get("arrays")
    if isinstance(arrays, list):
        return bool(arrays) and _valid_arrays(folder, [(a.get("name"), a) for a in arrays])
    if isinstance(arrays, dict):
        return bool(arrays) and _valid_arrays(folder, list(arrays.items()))
    return False


def _ensure_pack(target, writer, validator, label):
    for attempt in range(3):
        if target.is_dir():
            try:
                if validator(target):
                    return
            except Exception:
                pass
        target.parent.mkdir(parents=True, exist_ok=True)
        tmp = Path(tempfile.mkdtemp(prefix=".%s." % target.name, dir=str(target.parent)))
        try:
            writer(tmp)
            if not validator(tmp):
                raise RuntimeError("calib_packs: generated %s pack is invalid" % label)
            if target.exists():
                try:
                    if validator(target):
                        return
                except Exception:
                    pass
                aside = Path(tempfile.mkdtemp(prefix=".old-%s." % target.name, dir=str(target.parent)))
                try:
                    os.replace(target, aside)
                except OSError:
                    pass
                else:
                    shutil.rmtree(aside, ignore_errors=True)
            try:
                os.replace(tmp, target)
                return
            except OSError:
                if target.is_dir():
                    try:
                        if validator(target):
                            return
                    except Exception:
                        pass
                if attempt == 2:
                    raise
        finally:
            if tmp.exists():
                shutil.rmtree(tmp, ignore_errors=True)
    raise RuntimeError("calib_packs: could not write %s pack %s" % (label, target))


def packs(stock, camera, light, project=None, out=None):
    """(setup folder, model folder) for stock, camera and light, generated
    under out, FILMSCAN_CALIB_PACKS, or the user cache when absent."""
    project_root = _root(project)
    if light not in LIGHTS:
        raise ValueError("calib_model_pack: unsupported light %r: the app offers only %s"
                         % (light, ", ".join(LIGHTS)))
    _stock_prefix(stock)
    paper = _paper_token(project_root, stock)
    base = Path(out) if out is not None else Path(
        os.environ.get("FILMSCAN_CALIB_PACKS")
        or Path.home() / "Library/Caches/film-scan-calibration/calib")
    setup = base / camera / stock / "setup"
    model = base / camera / stock / light.replace(":", "")
    _ensure_pack(setup, lambda folder: calib_setup_pack.write_setup_pack(
        folder, stock, camera, paper, True, 1.0, 0.0, project=project),
        lambda folder: _valid_pack(folder, calib_setup_pack.FORMAT,
                                   calib_setup_pack.VERSION), "setup")
    _ensure_pack(model, lambda folder: calib_model_pack.write_model_pack(
        folder, stock, camera, light, project=project),
        lambda folder: _valid_pack(folder, calib_model_pack.FORMAT_VERSION), "model")
    return setup, model


def ecn2_pack(stock, camera, project=None):
    root = _root(project)
    folder = root / "ecn2" / camera / stock
    _ensure_pack(folder, lambda target: calib_ecn2_pack.write_ecn2_pack(
        target, stock, camera, project=project),
        lambda target: _valid_pack(target, calib_ecn2_pack.FORMAT), "ecn2")
    return folder


def write_bundled(out, project=None, cameras=None):
    """Writes the bundled layout for every eligible stock and camera.

    With cameras None every camera whose data is present is built; a default
    (published) camera must be complete and any other camera without data is
    skipped with a message. An explicitly requested camera without its sensor
    data is an error naming the missing file.
    """
    root = Path(out)
    project_root = _root(project)
    paths.add_engine_paths(project)
    from engine.ecn2 import v3_scene_engine as v3
    requested = list(cameras) if cameras else None
    defaults = list(calibration_rules.PUBLISHED_CAMERAS)
    per_camera = {}

    def note(camera, count=1):
        per_camera[camera] = per_camera.get(camera, 0) + count

    model_count = 0
    setup_count = 0
    ecn2_count = 0
    for stock in eligible_stocks(project):
        paper = _paper_token(project_root, stock)
        cams = [c for c in eligible_cameras(stock, project)
                if requested is None or c in requested]
        for camera in cams:
            setup_dir = root / camera / stock / "setup"
            calib_setup_pack.write_setup_pack(setup_dir, stock, camera, paper, True, 1.0, 0.0,
                                              project=project)
            setup_count += 1
            note(camera)
            for light in LIGHTS:
                model_dir = root / camera / stock / light.replace(":", "")
                calib_model_pack.write_model_pack(model_dir, stock, camera, light,
                                                  project=project)
                model_count += 1
                note(camera)
    for camera in ecn2_cameras(project):
        if requested is not None and camera not in requested:
            continue
        problem = ecn2_sensor_problem(camera, project)
        if problem:
            if requested is not None:
                raise RuntimeError(
                    "calib_packs: cannot build ECN-2 packs for camera %s: %s"
                    % (camera, problem))
            if camera in defaults:
                raise RuntimeError(
                    "calib_packs: default camera %s cannot be built: %s"
                    % (camera, problem))
            print("calib_packs: skipping camera %s: %s" % (camera, problem),
                  file=sys.stderr)
            continue
        for stock in v3.STOCKS:
            ecn2_dir = root / camera / "ecn2" / stock
            calib_ecn2_pack.write_ecn2_pack(ecn2_dir, stock, camera, project=project)
            ecn2_count += 1
            note(camera)
    if requested is not None:
        for camera in requested:
            if not per_camera.get(camera):
                raise RuntimeError(
                    "calib_packs: no packs could be built for camera %s: its data is "
                    "missing under builds/ and data/" % camera)
    elif defaults:
        incomplete = [camera for camera in defaults if not per_camera.get(camera)]
        if incomplete:
            raise RuntimeError(
                "calib_packs: default cameras incomplete, no packs for: %s"
                % ", ".join(incomplete))
    total = sum(path.stat().st_size for path in root.rglob("*") if path.is_file())
    return setup_count, model_count, ecn2_count, total


def main(argv=None):
    parser = argparse.ArgumentParser(prog="calibration_packs")
    parser.add_argument("out", type=Path)
    parser.add_argument("--project", type=Path, default=None)
    parser.add_argument("--camera", action="append", default=None)
    args = parser.parse_args(argv)
    if args.project is not None:
        os.environ["FILMSCAN_PROJECT"] = str(args.project)
    try:
        setup_count, model_count, ecn2_count, total = write_bundled(
            args.out, project=args.project, cameras=args.camera)
    except RuntimeError as exc:
        print(str(exc), file=sys.stderr)
        return 2
    print("%d packs (%d setup, %d model, %d ecn2), %d bytes"
          % (setup_count + model_count + ecn2_count, setup_count, model_count, ecn2_count, total))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
