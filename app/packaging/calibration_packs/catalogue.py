"""Build-time catalogue of calibration stocks, papers, cameras, lights and DCTLs.

Writes calibration/catalogue.json: the registry facts the native service
cannot read from shipped files at run time (stock keys, names, groups,
order, availability, folder-name hints for guess_stock, papers and default
lights, published camera order, DCTL paths). DCTL controls themselves are
parsed at run time from the shipped DCTL text; camera availability is read
from builds/ at run time.

Usage:
    python3 -B packaging/calibration_packs/catalogue.py OUT --project ROOT
"""
import argparse
import json
import os
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
PACKAGING = HERE.parent
if str(PACKAGING) not in sys.path:
    sys.path.insert(0, str(PACKAGING))

from calibration_packs import calibration_rules, paths  # noqa: E402

FORMAT = "filmscan.calibration.catalogue"
VERSION = 1


def _relative(path, root):
    try:
        return Path(path).resolve().relative_to(Path(root).resolve()).as_posix()
    except (OSError, ValueError):
        return str(path)


def catalogue_data(project=None):
    """The catalogue dict from the engine's own registries (portra_stocks,
    v3_scene_engine, colorchecker_calibration_gui, route_c41, route_ecn2) and
    the stock and camera rules of calibration_rules."""
    root = paths.root(project)
    os.environ["FILMSCAN_PROJECT"] = str(root)
    paths.add_engine_paths(root)
    import colorchecker_calibration as cc
    import colorchecker_calibration_gui as ccg
    import portra_stocks as ps
    import route_c41 as r41
    import route_ecn2 as r2
    from engine.ecn2 import v3_scene_engine as v3

    stocks = []
    for key, display_name, ok, why in ccg.stock_choices():
        ecn2 = ccg.is_ecn2(key)
        record = {
            "key": key,
            "display_name": display_name,
            "label": calibration_rules.stock_label(key, display_name, ecn2),
            "route": "ecn2" if ecn2 else "c41",
            "available": bool(ok),
            "reason": str(why),
            "paper": None if ecn2 else ps.STOCKS[key]["print_paper"],
            "paper_token": ccg.paper_or_none(key),
            "paper_label": calibration_rules.paper_label(ccg, key),
            "default_light": calibration_rules.default_light(ccg, key),
            "cube_prefix": None if ecn2 else ps.cube_prefix(ps.STOCKS[key]),
            "stem": None if ecn2 else r41.stock_stem(key),
        }
        stocks.append(record)

    groups = [{"key": group["key"], "label": group["label"]}
              for group in calibration_rules.stock_groups(ccg)]

    guess = []
    for key in ps.STOCKS:
        guess.append({"stock": key,
                      "names": [key]})
    for key in ps.STOCKS:
        guess.append({"stock": key,
                      "names": [ps.STOCKS[key].get("display_name", key)]})
    for key, rec in v3.STOCKS.items():
        guess.append({"stock": key,
                      "names": [key, "Vision3 " + key,
                                "Kodak Vision3 " + key, rec["display_name"]]})

    papers = {
        "tokens": {str(k): str(v) for k, v in ccg.PAPERS.items()},
        "labels": {str(k): str(v) for k, v in ccg.PAPER_NAMES.items()},
    }
    lights = [{"label": str(label), "token": str(token)}
              for label, token in ccg.LIGHTS]
    published_cameras = [
        {"name": str(name), "label": str(label)}
        for name, label in calibration_rules.PUBLISHED_CAMERAS.items()
    ]
    dctl = {
        "c41": [
            {"key": "density_crosstalk", "label": r41.XT_DCTL.name,
             "path": _relative(r41.XT_DCTL, root)},
            {"key": "print_adjustment", "label": r41.PA_DCTL.name,
             "path": _relative(r41.PA_DCTL, root)},
        ],
        "ecn2": [
            {"key": "density_crosstalk", "label": r2.XT_DCTL.name,
             "path": _relative(r2.XT_DCTL, root)},
            {"key": "printer_lights", "label": r2.PL_DCTL.name,
             "path": _relative(r2.PL_DCTL, root)},
        ],
    }
    report = {
        "held_out": str(cc.HELD_OUT),
        "compiled_tol": float(cc.COMPILED_TOL),
        "dmax": float(cc.DMAX),
        "caveats": {
            "c41": [str(text) for text in r41.CAVEATS],
            "ecn2": [str(text) for text in r2.ECN2_CAVEATS],
            "ecn2_crosstalk": [str(text) for text in r2.XT_CAVEATS],
        },
    }
    colour = _colour_data(r2)
    return {
        "format": FORMAT,
        "version": VERSION,
        "groups": groups,
        "stocks": stocks,
        "guess": guess,
        "papers": papers,
        "lights": lights,
        "published_cameras": published_cameras,
        "ecn2_cube": Path(r2.CUBE_REL).as_posix(),
        "dctl": dctl,
        "report": report,
        "colour": colour,
    }


def _colour_data(r2):
    """Colour-conversion constants the native result reader uses: the
    colour-science matrices and transfer thresholds and the ECN-2 ADX16 decode
    tables, all from the engine's modules."""
    import numpy as np
    import colour

    p3 = colour.RGB_COLOURSPACES["Display P3"]
    srgb = colour.RGB_COLOURSPACES["sRGB"]
    av = r2.av
    pl = r2.pl

    def flat(matrix):
        return [float(value) for value in np.asarray(matrix, float).reshape(-1)]

    aces_matrix = colour.RGB_to_XYZ(
        np.eye(3), "ACES2065-1", illuminant=av.D65,
        chromatic_adaptation_transform="Bradford")
    threshold = float(colour.models.eotf_inverse_sRGB(0.0031308))
    return {
        "p3_to_srgb": flat(colour.matrix_RGB_to_RGB(p3, srgb, "CAT02")),
        "p3_rgb_to_xyz": flat(p3.matrix_RGB_to_XYZ),
        "p3_xyz_to_rgb": flat(p3.matrix_XYZ_to_RGB),
        "srgb_xyz_to_rgb": flat(srgb.matrix_XYZ_to_RGB),
        "p3_whitepoint": flat(colour.models.xyY_to_XYZ(
            colour.models.xy_to_xyY(p3.whitepoint))),
        "srgb_encode_threshold": 0.0031308,
        "srgb_decode_threshold": threshold,
        "aces_to_xyz_d65": flat(aces_matrix),
        "adx": {
            "cdd_to_cid": flat(av.CDD_TO_CID),
            "exp_to_aces": flat(av.EXP_TO_ACES),
            "lut_1d": [[float(x), float(y)] for x, y in np.asarray(av.LUT_1D, float)],
            "ref_pt": float(av.REF_PT),
            "k": flat(pl.K),
            "scale": flat(pl.SCALE),
            "cv0": float(pl.CV0),
        },
    }


def write_catalogue(out, project=None):
    """Write OUT/calibration/catalogue.json (or OUT itself when it ends in
    .json) and return the written path."""
    data = catalogue_data(project)
    out = Path(out)
    target = out if out.suffix == ".json" else out / "calibration" / "catalogue.json"
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(json.dumps(data, indent=1) + "\n", encoding="utf-8")
    return target


def main(argv=None):
    parser = argparse.ArgumentParser(prog="catalogue")
    parser.add_argument("out", type=Path)
    parser.add_argument("--project", type=Path, default=None)
    args = parser.parse_args(argv)
    target = write_catalogue(args.out, project=args.project)
    print(str(target))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
