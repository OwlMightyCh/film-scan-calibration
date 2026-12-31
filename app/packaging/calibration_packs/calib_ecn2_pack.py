"""Write the ECN-2 ADX16 chart model's input arrays as a pack for ScanCore.

One pack covers one Vision3 stock on one camera folder (builds/<camera>/ecn2):
the scene engine's neutral tables and scan model, the camera cube path, the
chart reference spectra, the stock's traced sensitivities, the ECN-2 tail fills
against the other Vision3 stocks, the CIE illuminant tables and the colour
matrices the previews need. Everything comes from the engine's own Python
objects (v3_scene_engine, chart_model, colorchecker_calibration, route_ecn2).
"""
import hashlib
import json
from pathlib import Path

import numpy as np

from . import paths

FORMAT = "filmscan.calib.ecn2"
FORMAT_VERSION = 1
LAYERS = ("cyan", "magenta", "yellow")
NAMED_ILLUMINANTS = ("A", "D50", "D55", "D65")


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
    import route_ecn2 as r2
    from engine.ecn2 import v3_scene_engine as v3
    return cc, cp, r2, v3


def cube_path(root, camera):
    return Path(root) / "builds" / camera / "ecn2" / "Vision3 to ADX16.cube"


def write_ecn2_pack(folder, stock, camera, project=None, cube=None):
    """Writes the ECN-2 pack for (stock, camera) into folder and returns its manifest."""
    root = paths.root(project)
    cc, cp, r2, v3 = _engine(project)
    if stock not in v3.STOCKS:
        raise ValueError("calib_ecn2_pack: stock %r is not a key of v3_scene_engine.STOCKS" % (stock,))
    cube_path_ = Path(cube) if cube is not None else globals()["cube_path"](root, camera)
    if not cube_path_.is_file():
        raise FileNotFoundError("calib_ecn2_pack: cube missing for %s / %s: %s"
                                % (stock, camera, cube_path_))
    sensor_value = r2.cube_sensor(str(cube_path_))
    sensor_arg = r2.sensor_arg("none" if sensor_value.startswith("none") else sensor_value)
    try:
        sensor_path, sensor_label = v3.resolve_sensor(sensor_arg)
    except SystemExit:
        # Monochrome sensor files live in experiments/monochrome-qe, outside data/.
        name = sensor_value if sensor_value.endswith(".json") else sensor_value + "_ssf.json"
        cand = root / "experiments" / "monochrome-qe" / "sensor" / name
        if not cand.is_file():
            cand = root / "experiments" / "monochrome-qe" / "sensor_photon" / name
        if not cand.is_file():
            raise
        sensor_path, sensor_label = cand, cand.name
    import contextlib
    import io
    capture = io.StringIO()
    with contextlib.redirect_stdout(capture):
        eng = v3.V3SceneEngine(stock, sensor_path, sensor_label)
    warnings = [line for line in capture.getvalue().splitlines() if line.strip()]

    stem = "Vision3_" + stock
    other_refs = ["Vision3_%s" % k for k in v3.STOCKS if k != stock]
    folder = Path(folder)
    arrays_dir = folder / "arrays"
    arrays_dir.mkdir(parents=True, exist_ok=True)

    def rel(path):
        p = Path(path)
        try:
            return p.absolute().relative_to(root).as_posix()
        except ValueError:
            return p.resolve().relative_to(root).as_posix()

    arrays = {}

    def add(name, value, sources=()):
        a = np.ascontiguousarray(np.asarray(value, dtype=np.float64)).astype("<f8", copy=False)
        array_path = arrays_dir / (name + ".f64")
        a.tofile(str(array_path))
        arrays[name] = {
            "shape": [int(n) for n in a.shape],
            "dtype": "float64",
            "file": "arrays/%s.f64" % name,
            "sha256": _sha256(array_path),
            "sources": [rel(p) for p in sources],
        }

    add("wl", cp.WL)
    for name in cp.REFS:
        add("ref_" + name, cc.ref_spectra(name))
    add("sens_traced", cp.layer_sens(stem))

    sens_file = root / "data" / "films" / (stem + "_spectral_sensitivity.json")
    import json as _json
    raw = _json.load(open(sens_file))
    raw_wl = np.array(raw["wavelength_nm"], float)
    for layer in LAYERS:
        w, v = cp.traced_sensitivity(stem, layer)
        add("traced_wl_" + layer, w)
        add("traced_val_" + layer, v)
        lv = np.array([np.nan if x is None else 10.0 ** x for x in raw["log_sensitivity"][layer]], float)
        m = np.isfinite(lv)
        add("uv_wl_" + layer, raw_wl[m])
        add("uv_val_" + layer, lv[m])
    for i, layer in enumerate(LAYERS):
        amount, logh = eng.neutral_tab[i]
        add("neutral_amount_" + layer, amount)
        add("neutral_logh_" + layer, logh)
    add("dye_grid", eng.DGRID)
    add("dye", eng.DYE)
    add("phi", eng.PHI_n)

    short_tails = []
    for layer, (edge, fill, stems) in cp.tail_fill(stem, "short", other_refs).items():
        name = "short_tail_%s_fill" % layer
        refs = [root / "data" / "films" / ("%s_spectral_sensitivity.json" % s) for s in stems]
        add(name, fill, refs)
        short_tails.append({"layer": layer, "edge": float(edge),
                            "references": [str(s) for s in stems], "fill_array": name})
    long_tails = []
    for layer, (edge, fill, stems) in cp.tail_fill(stem, "long", other_refs).items():
        name = "long_tail_%s_fill" % layer
        refs = [root / "data" / "films" / ("%s_spectral_sensitivity.json" % s) for s in stems]
        add(name, fill, refs)
        long_tails.append({"layer": layer, "edge": float(edge),
                           "references": [str(s) for s in stems], "fill_array": name})

    # CIE illuminant tables and daylight basis for the native light_set / uv_weight.
    import colour
    import colour.colorimetry.illuminants as ci
    bases = ci.SDS_BASIS_FUNCTIONS_CIE_ILLUMINANT_D_SERIES
    add("daylight_basis_wl", bases["S0"].wavelengths)
    add("daylight_basis_s0", bases["S0"].values)
    add("daylight_basis_s1", bases["S1"].values)
    add("daylight_basis_s2", bases["S2"].values)
    illum_wl = None
    for name in NAMED_ILLUMINANTS:
        sd = colour.SDS_ILLUMINANTS[name]
        if illum_wl is None:
            illum_wl = np.array(sd.wavelengths, float)
            add("illum_wl", illum_wl)
        else:
            if not np.array_equal(illum_wl, np.array(sd.wavelengths, float)):
                raise ValueError("calib_ecn2_pack: illuminant %s has a different wavelength grid" % name)
        add("illum_" + name, sd.values)

    # NumPy's inverse of the crosstalk Sn (used by xt_transform); storing it
    # keeps the native matrix product bit-identical to the Python route.
    xt_path = root / "dctl" / "experimental" / "Density Crosstalk ADX16.dctl"
    if xt_path.is_file():
        try:
            xt_tables = r2.parse_crosstalk(str(xt_path))
            if stock in xt_tables:
                add("xt_sn_inv", np.linalg.inv(xt_tables[stock]["Sn"]))
        except Exception:
            pass

    p3 = colour.RGB_COLOURSPACES["Display P3"]
    add("p3_xyz_to_rgb", np.asarray(p3.matrix_XYZ_to_RGB, float))
    aces = colour.RGB_COLOURSPACES["ACES2065-1"]
    from colour.models import xyY_to_XYZ, xy_to_xyY
    from engine.ecn2 import adx_validate as av
    rgb_matrix = np.asarray(aces.matrix_RGB_to_XYZ, float)
    cat_matrix = np.asarray(colour.adaptation.matrix_chromatic_adaptation_VonKries(
        xyY_to_XYZ(xy_to_xyY(aces.whitepoint)),
        xyY_to_XYZ(xy_to_xyY(av.D65)), transform="Bradford"), float)
    wp_xyz = np.asarray(xyY_to_XYZ(xy_to_xyY(av.D65)), float)
    add("aces_rgb_to_xyz", rgb_matrix)
    add("aces_cat_d65", cat_matrix)
    add("d65_wp_xyz", wp_xyz)

    cube_rel = rel(cube_path_)
    manifest = {
        "format": FORMAT,
        "version": FORMAT_VERSION,
        "stock": stock,
        "camera": camera,
        "display_name": v3.STOCKS[stock]["display_name"],
        "stem": stem,
        "cube": {"path": cube_rel, "sha256": _sha256(cube_path_)},
        "constants": {
            "logH_mid": float(eng.logH_mid),
            "n5": int(cp.N5),
            "divide": float(v3.DMAX),
        },
        "short_tails": short_tails,
        "long_tails": long_tails,
        "warnings": warnings,
        "arrays": arrays,
        "sources": {
            cube_rel: _sha256(cube_path_),
            sens_file.relative_to(root).as_posix(): _sha256(sens_file),
        },
    }
    (folder / "manifest.json").write_text(
        json.dumps(manifest, indent=2, sort_keys=True, allow_nan=False) + "\n", encoding="utf-8")
    return manifest
