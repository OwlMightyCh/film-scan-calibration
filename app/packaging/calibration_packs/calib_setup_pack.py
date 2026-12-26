"""Route Setup pack for the native C-41 ColorChecker calibration route.

Builds route_c41.Setup (route_c41.py:145) and writes what the native residual
route needs: manifest.json plus little-endian float64 array files. The manifest
records every array's name, shape, dtype, file and sha256, the engine source
files each came from with sha256, every scalar, both DCTLs' parsed controls, the
stage table and the cube paths (with sha256 and size) relative to the engine
checkout.
"""
import hashlib
import json
import os
from pathlib import Path

import numpy as np

from . import paths

FORMAT = "filmscan.calib.setup"
VERSION = 2
ARRAY_DTYPE = "<f8"


def _sha256(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def _write_array(folder, name, arr):
    a = np.ascontiguousarray(np.asarray(arr, dtype=np.float64)).astype("<f8", copy=False)
    path = Path(folder) / (name + ".f64")
    a.tofile(str(path))
    return {"name": name, "shape": [int(s) for s in a.shape], "dtype": ARRAY_DTYPE,
            "file": path.name, "sha256": _sha256(path)}


def _control_entries(path, tag, source_key):
    import colorchecker_calibration as cc

    out = []
    for name, rec in cc.parse_controls(path).items():
        entry = {"file": tag, "source": source_key, "name": name, "label": rec["label"],
                 "type": rec["type"], "default": float(rec["default"])}
        if rec["type"] == "DCTLUI_SLIDER_FLOAT":
            entry.update(min=float(rec["min"]), max=float(rec["max"]), step=float(rec["step"]))
        elif rec["type"] == "DCTLUI_COMBO_BOX":
            entry.update(ids=list(rec["ids"]), labels=list(rec["labels"]))
        out.append(entry)
    return out


def _wp_xyz(wp):
    """The XYZ white point as colour-science computes it: xyY_to_XYZ(xy_to_xyY(wp))."""
    from colour.models import xyY_to_XYZ, xy_to_xyY
    return np.ascontiguousarray(np.asarray(xyY_to_XYZ(xy_to_xyY(wp)), dtype=np.float64))


def add_matrix(folder, cube_path, project=None, key="own", token="Minilab"):
    """Add or replace one print table of the setup pack's matrix object, for a
    cube outside the build tree (test-only packs). Returns the manifest path.
    The `matrix` object names each table's cube as a path relative to the
    project root; the `matrix_target_lab` array holds colour_matrix.chart_lab's
    viewing targets."""
    paths.add_engine_paths(project)
    import colour_matrix as cm

    root = paths.root(project)
    folder = Path(folder)
    cube_path = Path(cube_path).resolve()
    manifest_path = folder / "manifest.json"
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    source_path = Path(cm.__file__).resolve()
    manifest["sources"]["colour_matrix"] = {
        "path": source_path.relative_to(root).as_posix(), "sha256": _sha256(source_path)}
    arrays = {item["name"]: item for item in manifest["arrays"]}
    if "matrix_target_lab" not in arrays:
        meta = _write_array(folder, "matrix_target_lab",
                            np.stack([cm.chart_lab(*t) for t in cm.TARGETS]))
        meta["sources"] = ["colour_matrix", "locus_follow_dctl"]
        manifest["arrays"].append(meta)
    table = {
        "key": key,
        "token": token,
        "cube": {"path": Path(os.path.relpath(cube_path, root)).as_posix(),
                 "sha256": _sha256(cube_path), "bytes": int(cube_path.stat().st_size)},
    }
    matrix = manifest.get("matrix") or {
        "targets": ["/".join(t) for t in cm.TARGETS],
        "margin": float(cm.MARGIN),
    }
    tables = [t for t in matrix.get("tables", []) if t.get("key") != key]
    tables.append(table)
    matrix["tables"] = tables
    matrix.setdefault("targets", ["/".join(t) for t in cm.TARGETS])
    matrix.setdefault("margin", float(cm.MARGIN))
    manifest["matrix"] = matrix
    manifest_path.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    return manifest_path


def _prep_curve(curve, lf):
    """(kind, nknots, g, R, B, line_f, kmid) matching fast_calibrate._prep_curve."""
    if curve is None:
        return (0, 0, None, None, None, None, 0.0)
    if type(curve) is lf.Curve:
        g = np.ascontiguousarray(curve.g, dtype=np.float64)
        R = np.ascontiguousarray(curve.R, dtype=np.float64)
        B = np.ascontiguousarray(curve.B, dtype=np.float64)
        if g.ndim != 1 or len(g) < 2 or R.shape != g.shape or B.shape != g.shape:
            raise ValueError("Locus curve arrays have incompatible shapes")
        return (1, int(len(g)), g, R, B, None, 0.0)
    if type(curve) is lf.Line:
        f = np.ascontiguousarray(curve.f, dtype=np.float64)
        if f.shape != (3,):
            raise ValueError("Line curve shape")
        return (2, 0, None, None, None, f, float(lf.K_MID))
    raise ValueError("unknown Locus curve kind %r" % (type(curve),))


def write_setup_pack(folder, stock, sensor, paper, locus=True, gamma=1.0, gain=0.0, project=None):
    """Write the Route Setup pack for (stock, sensor, paper, locus, gamma, gain).

    Returns the manifest path. Raises the engine's SystemExit when Setup rejects
    the inputs, and ValueError when the Locus curve cannot be carried.
    """
    paths.add_engine_paths(project)
    import chart_model as cp
    import colorchecker_calibration as cc
    import locus_follow_dctl as lf
    import route_c41 as r41

    folder = Path(folder)
    folder.mkdir(parents=True, exist_ok=True)
    setup = r41.Setup(stock, sensor, paper, locus, gamma, gain)
    root = Path(r41.ROOT).resolve()

    def rel(path):
        p = Path(path)
        try:
            return p.absolute().relative_to(root).as_posix()
        except ValueError:
            return p.resolve().relative_to(root).as_posix()

    sources = {}

    def source(key, path):
        sources[key] = {"path": rel(path), "sha256": _sha256(path)}
        return key

    source("colorchecker_calibration", Path(cc.__file__))
    source("route_c41", Path(r41.__file__))
    source("chart_model", Path(cp.__file__))
    source("locus_follow_dctl", Path(lf.__file__))
    source("density_crosstalk_dctl", r41.XT_DCTL)
    source("print_adjustment_dctl", r41.PA_DCTL)
    source("status_m_cube", setup.sm_path)
    source("print_cube", setup.pr_path)

    arrays = []

    def add(name, arr, srcs):
        meta = _write_array(folder, name, arr)
        meta["sources"] = list(srcs)
        arrays.append(meta)

    params = [str(q) for q in r41.PARAMS]
    defaults = np.array([float(setup.defaults[q]) for q in params], dtype=np.float64)
    add("defaults", defaults,
        ("route_c41", "density_crosstalk_dctl", "print_adjustment_dctl"))
    add("basis_sn", np.asarray(setup.sn, dtype=np.float64),
        ("route_c41", "density_crosstalk_dctl"))
    add("basis_n", np.asarray(setup.n, dtype=np.float64),
        ("route_c41", "density_crosstalk_dctl"))

    curve = _prep_curve(setup.curve, lf)
    kind, nknots, _cg, _cR, _cB, _line, kmid = curve
    if kind == 1:
        for name, arr in (("curve_g", _cg), ("curve_r", _cR), ("curve_b", _cB)):
            a = np.asarray(arr, dtype=np.float64)
            if a.ndim != 1 or len(a) != nknots:
                raise ValueError("Locus curve array shape")
            add(name, a, ("chart_model", "print_adjustment_dctl"))
    elif kind == 2:
        f = np.asarray(_line, dtype=np.float64)
        if f.shape != (3,):
            raise ValueError("Line curve shape")
        add("line_f", f, ("chart_model", "print_adjustment_dctl"))
    elif kind != 0:
        raise ValueError("unknown Locus curve kind %r" % (kind,))

    rgb_matrix = np.ascontiguousarray(np.asarray(lf.P3.matrix_RGB_to_XYZ, dtype=np.float64))
    if rgb_matrix.shape != (3, 3):
        raise ValueError("Display P3 RGB to XYZ matrix shape")
    add("rgb_matrix", rgb_matrix, ("locus_follow_dctl",))
    wp = _wp_xyz(lf.P3.whitepoint)
    if wp.shape != (3,):
        raise ValueError("Lab white point shape")
    add("wp_xyz", wp, ("locus_follow_dctl",))

    # Colour matrix: every print table of the stock's paper that has a cube
    # on disk, with the real chart's target Lab sets (colour_matrix.py
    # TARGETS, chart_lab). A pack of an earlier version carries no tables and
    # is rebuilt.
    import colour_matrix as cm
    source("colour_matrix", Path(cm.__file__))
    add("matrix_target_lab", np.stack([cm.chart_lab(*t) for t in cm.TARGETS]),
        ("colour_matrix", "locus_follow_dctl"))
    tables = []
    for key, token in cm.tables_for(stock, paper):
        cube = root / "builds" / "print" / "DisplayP3" / (
            "%s_%s_DisplayP3.cube" % (setup.prefix, token))
        if cube.is_file():
            tables.append({
                "key": key, "token": token,
                "cube": {"path": rel(cube), "sha256": _sha256(cube),
                         "bytes": int(cube.stat().st_size)},
            })
    matrix_meta = {
        "tables": tables,
        "targets": ["/".join(t) for t in cm.TARGETS],
        "margin": float(cm.MARGIN),
    }

    controls = _control_entries(r41.XT_DCTL, "xt", "density_crosstalk_dctl")
    controls += _control_entries(r41.PA_DCTL, "pa", "print_adjustment_dctl")

    stages = []
    for st in r41.STAGES:
        entry = {"name": st["name"], "params": [str(x) for x in st["params"]],
                 "fit": st["fit"], "basis": st["basis"], "text": st["text"]}
        if "patches" in st:
            entry["patches"] = [int(p) for p in st["patches"]]
        if st.get("objective"):
            entry["objective"] = st["objective"]
        stages.append(entry)
    grey = r41.GREY_STAGE
    greys = {"name": grey["name"], "params": [str(x) for x in grey["params"]],
             "fit": grey["fit"], "patches": [int(p) for p in grey["patches"]],
             "objective": grey["objective"], "basis": grey["basis"],
             "text": grey["text"], "slope_warning": r41.SLOPE_WARNING}

    manifest = {
        "format": FORMAT,
        "version": VERSION,
        "inputs": {"stock": stock, "sensor": sensor, "paper": paper,
                   "locus": bool(setup.locus), "gamma": float(setup.gamma),
                   "gain": float(setup.gain)},
        "route": {"name": "c41", "stem": setup.stem, "prefix": setup.prefix,
                  "basis_id": setup.basis_id, "stock_id": setup.stock_id},
        "sources": sources,
        "cubes": {
            "status_m": {"path": rel(setup.sm_path), "sha256": _sha256(setup.sm_path),
                         "bytes": int(setup.sm_path.stat().st_size)},
            "print": {"path": rel(setup.pr_path), "sha256": _sha256(setup.pr_path),
                      "bytes": int(setup.pr_path.stat().st_size)},
        },
        "matrix": matrix_meta,
        "scalars": {
            "pivot": float(r41.PIVOT),
            "dmax": float(cc.DMAX),
            "n5": int(cc.N5),
            "gamma": float(setup.gamma),
            "gain": float(setup.gain),
            "curve_kind": int(kind),
            "curve_nknots": int(nknots),
            "curve_kmid": float(kmid),
        },
        "params": params,
        "diag": [str(x) for x in r41.DIAG],
        "offd": [str(x) for x in r41.OFFD],
        "trim": [str(x) for x in r41.TRIM],
        "stages": stages,
        "greys": greys,
        "controls": controls,
        "arrays": arrays,
    }
    manifest_path = folder / "manifest.json"
    manifest_path.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    return manifest_path
