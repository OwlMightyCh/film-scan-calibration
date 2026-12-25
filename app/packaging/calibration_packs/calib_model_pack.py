"""Write the C-41 chart model's input arrays as a pack for ScanCore.

The pack holds a manifest and one little-endian float64 file per array, each
evaluated from the engine's own Python objects (sheet_model, chart_model,
route_c41, colorchecker_calibration). The native chart model loads the pack and
never re-derives what the pack carries: the sheet's scan, its Status M cube,
the reference spectra, the light SPDs and every sensitivity variant of the
band modes and the tail fills.

One pack covers one stock, sensor and light spec (the app's lights only).
"""
import hashlib
import json
from pathlib import Path

import numpy as np

from . import paths

FORMAT_VERSION = 2
# The app's light choices (colorchecker_calibration_gui.LIGHTS).
LIGHTS = ("daylight", "A", "P:3200")


def _sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 16), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _engine(project=None):
    paths.add_engine_paths(project)
    import chart_model as cp
    import colorchecker_calibration as cc
    import neutral_locus as nl
    import portra_stocks as ps
    import route_c41 as r41
    import sheet_model as sm
    return cc, cp, r41, ps, sm, nl


def write_model_pack(folder, stock, sensor, light, project=None):
    """Writes the pack for (stock, sensor, light) into folder and returns its manifest."""
    if light not in LIGHTS:
        raise ValueError("calib_model_pack: unsupported light %r: the app offers only %s"
                         % (light, ", ".join(LIGHTS)))
    root = paths.root(project)
    cc, cp, r41, ps, sm, nl = _engine(project)
    if stock not in ps.STOCKS:
        raise ValueError("calib_model_pack: stock %r is not a key of portra_stocks.STOCKS" % (stock,))
    sm_path = Path(r41.statusm_path(stock, sensor))
    if not sm_path.is_file():
        raise FileNotFoundError("calib_model_pack: Status M cube missing for %s / %s: %s"
                                % (stock, sensor, sm_path))
    model = r41.ChartModel(stock, sensor, str(sm_path))
    label, cases, ic, spds = cc.light_set(light)
    sheet = model.sheet
    stem = sheet.stem
    st = ps.STOCKS[stock]

    folder = Path(folder)
    arrays_dir = folder / "arrays"
    arrays_dir.mkdir(parents=True, exist_ok=True)

    hash_cache = {}

    def rel(path):
        p = Path(path)
        try:
            return p.absolute().relative_to(root).as_posix()
        except ValueError:
            return p.resolve().relative_to(root).as_posix()

    def source(path):
        path = Path(path)
        key = rel(path)
        if key not in hash_cache:
            hash_cache[key] = _sha256(path)
        return {"path": key, "sha256": hash_cache[key]}

    films = root / "data" / "films"
    curves = films / st["curves_json"]
    dye_json = films / st["dye_density_json"]
    sens_file = films / ("%s_spectral_sensitivity.json" % stem)
    standards = root / "data" / "standards" / "StatusM_ISO5-3.json"
    equipment = root / "data" / "equipment" / "film_scanner_SPD_combined.csv"
    camera = root / "data" / "cameras" / ("%s_ssf.json" % sensor)
    registry_sens = [films / ("%s_spectral_sensitivity.json" % s)
                     for s in cp.registry_stems()
                     if (films / ("%s_spectral_sensitivity.json" % s)).is_file()]

    def code(*names):
        return [root / "engine" / name for name in names]

    sheet_py = code("c41/sheet_model.py", "c41/neutral_locus.py", "common/spectral.py")
    chart_py = code("colorchecker/chart_model.py")
    cc_py = code("colorchecker/colorchecker_calibration.py")

    arrays = {}
    code_used = {}

    def add(name, value, data_sources, code_sources):
        a = np.ascontiguousarray(np.asarray(value, dtype=np.float64))
        if not np.all(np.isfinite(a)):
            # Sensitivities and curves are finite; only target outputs carry NaN.
            if name.startswith(("sheet_", "sens_", "traced_", "ref_", "spd_", "light_")):
                raise ValueError("calib_model_pack: non-finite value in array %s" % name)
        a = a.astype("<f8", copy=False)
        array_path = arrays_dir / (name + ".f64")
        a.tofile(str(array_path))
        srcs = data_sources + code_sources
        arrays[name] = {
            "shape": [int(n) for n in a.shape],
            "dtype": "float64",
            "file": "arrays/%s.f64" % name,
            "sha256": _sha256(array_path),
            "sources": [source(p) for p in srcs],
        }
        for p in code_sources:
            code_used[rel(p)] = hash_cache[rel(p)]

    # Sheet arrays (sheet_model.py:34 Sheet).
    add("wl", cp.WL, [], chart_py)
    add("grid", sm.GRID, [], sheet_py)
    add("sheet_lh", sheet.lh, [curves, dye_json, standards], sheet_py)
    add("sheet_amounts", sheet.amounts, [curves, dye_json, standards], sheet_py)
    add("sheet_dye", sheet.dye, [dye_json], sheet_py)
    add("sheet_phi", sheet.phi, [equipment, camera, curves], sheet_py)
    add("sens_traced", model.sens_traced, [sens_file], chart_py)

    band_info = {}
    band_info_json = {}
    for mode in cp.BAND_MODES:
        sens, info = cp.extend_sens(model.sens_traced, stem, mode)
        data = [sens_file]
        if info:
            data = [sens_file] + registry_sens
        add("sens_" + mode, sens, data, chart_py)
        band_info[mode] = info
        band_info_json[mode] = {
            layer: {
                "first_traced_nm": float(b["first_traced_nm"]),
                "mode": b["mode"],
                "references": list(b["references"]),
                "ratio_at_380": {
                    "median": float(b["ratio_at_380"]["median"]),
                    "min": float(b["ratio_at_380"]["min"]),
                    "max": float(b["ratio_at_380"]["max"]),
                },
            }
            for layer, b in info.items()
        }

    for layer in cp.LAYERS:
        wl, val = cp.traced_sensitivity(stem, layer)
        add("traced_wl_" + layer, wl, [sens_file], chart_py)
        add("traced_val_" + layer, val, [sens_file], chart_py)

    for name in cp.REFS:
        add("ref_" + name, cc.ref_spectra(name), [], chart_py)

    for light_name, spd in spds.items():
        add("spd_" + light_name, spd, [], chart_py if light_name != "P%g" % 3200.0 else cc_py)
        low = cc.light_on(light_name, np.arange(300.0, cp.WL[0] + 1.0))
        high = cc.light_on(light_name, np.arange(cp.WL[-1], 831.0))
        if low is None or high is None:
            raise ValueError("calib_model_pack: light %s has no extended spectrum" % light_name)
        add("light_low_" + light_name, low, [], cc_py)
        add("light_high_" + light_name, high, [], cc_py)

    central_light = cases[ic][1]
    contrib = cc.light_below_exposure(
        central_light, spds[central_light],
        [cp.traced_sensitivity(stem, layer) for layer in cp.LAYERS])
    has_contrib = contrib is not None
    if has_contrib:
        add("light_below_contrib", contrib, [sens_file], cc_py + chart_py)

    short_tails = []
    for layer, (edge, fill, stems) in cp.tail_fill(stem, "short").items():
        name = "short_tail_%s_fill" % layer
        refs = [films / ("%s_spectral_sensitivity.json" % s) for s in stems]
        add(name, fill, [sens_file] + refs, chart_py)
        short_tails.append({"layer": layer, "edge": float(edge),
                            "references": list(stems), "fill_array": name})

    long_tails = []
    for layer, (edge, fill, stems) in cp.tail_fill(stem, "long").items():
        name = "long_tail_%s_fill" % layer
        refs = [films / ("%s_spectral_sensitivity.json" % s) for s in stems]
        add(name, fill, [sens_file] + refs, chart_py)
        long_tails.append({"layer": layer, "edge": float(edge),
                           "references": list(stems), "fill_array": name})

    cube_rel = rel(sm_path)
    cube_src = source(sm_path)

    manifest = {
        "format": FORMAT_VERSION,
        "stock": stock,
        "sensor": sensor,
        "light": light,
        "label": label,
        "stem": stem,
        "cube": cube_src,
        "constants": {
            "dmax": float(sm.DMAX),
            "n5": int(cp.N5),
            "k_mid": float(nl.K_MID),
            "lo": float(model.lo),
            "hi": float(model.hi),
            "wl_start": float(cp.WL[0]),
            "wl_end": float(cp.WL[-1]),
            "wl_step": float(cp.WL[1] - cp.WL[0]),
            "wl_count": int(len(cp.WL)),
            "grid_start": float(sm.GRID[0]),
            "grid_end": float(sm.GRID[-1]),
            "grid_count": int(len(sm.GRID)),
            "drawn_tol_nm": float(cp.DRAWN_TOL_NM),
            "drawn_min_rel": float(cp.DRAWN_MIN_REL),
            "anchor_tol_d": float(cp.ANCHOR_TOL_D),
            "central_index": int(ic),
            "refs": list(cp.REFS),
            "illums": list(cp.ILLUMS),
            "cuts": [float(c) for c in cp.CUTS],
            "band_modes": list(cp.BAND_MODES),
            "layers": list(cp.LAYERS),
            "light_names": list(spds),
            "has_light_below_contrib": bool(has_contrib),
        },
        "cases": [{"reference": r, "light": l, "cut": float(c)} for r, l, c in cases],
        "band_info": band_info_json,
        "short_tails": short_tails,
        "long_tails": long_tails,
        "arrays": arrays,
        "sources": {cube_rel: cube_src["sha256"]},
        "code_sources": dict(code_used),
    }
    for entry in arrays.values():
        for src in entry["sources"]:
            manifest["sources"][src["path"]] = src["sha256"]
    manifest["cube"]["path"] = cube_rel
    (folder / "manifest.json").write_text(
        json.dumps(manifest, indent=2, sort_keys=True, allow_nan=False) + "\n",
        encoding="utf-8")
    return manifest
