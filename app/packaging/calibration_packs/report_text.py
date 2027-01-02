#!/usr/bin/env python3
"""Extract the text constants of the calibration report page from the engine sources.

The CSS and the prose constants of colorchecker_calibration.py, route_c41.py
and route_ecn2.py, and the colour-matrix and Gamma-link constants of the
reference service's calibration module, are read from their source files and written
as Swift constants (default: macos/Sources/FilmScanService/CalibrationJob/CalibrationReportText.swift);
no text is typed twice. `--check` compares the file on disk with a fresh
extraction.

    python3 -B packaging/calibration_packs/report_text.py [--project ROOT] [--swift OUT] [--check]
"""
import argparse
import ast
import os
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
APP = HERE.parents[1]
DEFAULT_OUT = APP / "macos" / "Sources" / "FilmScanService" / "CalibrationJob" / "CalibrationReportText.swift"


def _eval(node, env):
    if isinstance(node, ast.Constant):
        return node.value
    if isinstance(node, ast.Tuple):
        return tuple(_eval(item, env) for item in node.elts)
    if isinstance(node, ast.List):
        return [_eval(item, env) for item in node.elts]
    if isinstance(node, ast.Dict):
        return {_eval(key, env): _eval(value, env)
                for key, value in zip(node.keys, node.values)}
    if isinstance(node, ast.Name):
        if node.id in env:
            return env[node.id]
        raise ValueError(node.id)
    if isinstance(node, ast.BinOp) and isinstance(node.op, ast.Add):
        return _eval(node.left, env) + _eval(node.right, env)
    raise ValueError("not a literal")


def _constants(path):
    """Module-level literal assignments and class-body literal assignments."""
    tree = ast.parse(path.read_text(encoding="utf-8"))
    values = {}
    classes = {}
    for node in tree.body:
        if isinstance(node, ast.Assign):
            for target in node.targets:
                if isinstance(target, ast.Name):
                    try:
                        values[target.id] = _eval(node.value, values)
                    except (ValueError, SyntaxError, TypeError):
                        pass
        elif isinstance(node, ast.FunctionDef):
            strings = _function_strings(node)
            if strings:
                values.setdefault("__fn__" + node.name, strings)
        elif isinstance(node, ast.ClassDef):
            attrs = {}
            for item in node.body:
                if isinstance(item, ast.Assign):
                    for target in item.targets:
                        if isinstance(target, ast.Name):
                            try:
                                attrs[target.id] = _eval(item.value, {**values, **attrs})
                            except (ValueError, SyntaxError, TypeError):
                                pass
                elif isinstance(item, ast.FunctionDef):
                    strings = _function_strings(item)
                    if strings:
                        values.setdefault("__fn__" + item.name, strings)
            classes[node.name] = attrs
    return values, classes


def _function_strings(node):
    """String literals of a function body in source order, docstring excluded."""
    out = []
    body = node.body
    if body and isinstance(body[0], ast.Expr) and isinstance(body[0].value, ast.Constant) \
            and isinstance(body[0].value.value, str):
        body = body[1:]
    for stmt in body:
        for sub in ast.walk(stmt):
            if isinstance(sub, ast.Constant) and isinstance(sub.value, str) \
                    and len(sub.value) >= 16:
                out.append((sub.lineno, sub.col_offset, sub.value))
    out.sort()
    return [item[2] for item in out]


def _function_literals(path, class_name, func_name):
    """Every string literal of a function in source order (no length filter)."""
    tree = ast.parse(path.read_text(encoding="utf-8"))
    for node in tree.body:
        if isinstance(node, ast.ClassDef) and class_name is not None:
            if node.name == class_name:
                for item in node.body:
                    if isinstance(item, ast.FunctionDef) and item.name == func_name:
                        return _strings_of(item, 0)
        elif class_name is None and isinstance(node, ast.FunctionDef) and node.name == func_name:
            return _strings_of(item, 0)
    raise ValueError("%s.%s not found" % (class_name, func_name))


def _strings_of(node, min_len):
    out = []
    body = node.body
    if body and isinstance(body[0], ast.Expr) and isinstance(body[0].value, ast.Constant) \
            and isinstance(body[0].value.value, str):
        body = body[1:]
    for stmt in body:
        for sub in ast.walk(stmt):
            if isinstance(sub, ast.Constant) and isinstance(sub.value, str) \
                    and len(sub.value) >= min_len:
                out.append((sub.lineno, sub.col_offset, sub.value))
    out.sort()
    return [item[2] for item in out]


def _one(texts, needle):
    hits = [t for t in texts if needle in t]
    vals = sorted(set(hits))
    if len(vals) != 1:
        raise ValueError("expected one route_c41 literal containing %r, found %d"
                         % (needle, len(hits)))
    return vals[0]


def _cal_value(cal, *names):
    for name in names:
        if name in cal:
            return cal[name]
    raise KeyError("the calibration module has none of %s" % ", ".join(names))


def _rule_template(cc_path, loo_margin):
    """rule_text's format string with the LOO margin rendered, two %s left for the stage names."""
    tree = ast.parse(cc_path.read_text(encoding="utf-8"))
    for node in tree.body:
        if isinstance(node, ast.FunctionDef) and node.name == "rule_text":
            for stmt in ast.walk(node):
                if isinstance(stmt, ast.BinOp) and isinstance(stmt.op, ast.Mod):
                    template = ast.literal_eval(stmt.left)
                    return template % ("%s", "%s", loo_margin)
    raise ValueError("rule_text format string not found")


def _mod_template(path, name):
    """The format template of a function's `"..." % value` return, `%s` left."""
    tree = ast.parse(path.read_text(encoding="utf-8"))
    for node in tree.body:
        if isinstance(node, ast.FunctionDef) and node.name == name:
            for stmt in ast.walk(node):
                if (isinstance(stmt, ast.BinOp) and isinstance(stmt.op, ast.Mod)
                        and isinstance(stmt.left, ast.Constant)
                        and isinstance(stmt.left.value, str)):
                    return stmt.left.value
    raise ValueError("%s format template not found" % name)


def extract(project):
    project = Path(project).resolve()
    cc_dir = project / "engine" / "colorchecker"
    cc, _ = _constants(cc_dir / "colorchecker_calibration.py")
    c41, _ = _constants(cc_dir / "route_c41.py")
    cal_path = APP / "filmscan" / "calibration.py"
    cal, _ = _constants(cal_path)
    ecn2, ecn2_classes = _constants(cc_dir / "route_ecn2.py")
    ecn2_route = ecn2_classes["Ecn2Route"]
    settings_strings = ecn2["__fn__settings_html"]
    chain = [s for s in settings_strings if "Resolve chain from the anchored EXR" in s]
    if len(chain) != 2:
        raise ValueError("expected two Resolve chain literals in settings_html, found %d" % len(chain))
    chain_with_xt = next(s for s in chain if "Density Crosstalk ADX16.dctl (experimental)" in s)
    chain_plain = next(s for s in chain if s is not chain_with_xt)
    band = c41["__fn__band_text"]
    if len(band) != 3:
        raise ValueError("expected three band_text literals, found %d" % len(band))
    separation = c41["__fn__separation_text"]
    separation_error = _one(separation, "not available")
    separation_value = _one(separation, "information only")
    build = cc["__fn__build_html"]
    settings_lits = _function_literals(cc_dir / "route_c41.py", "Setup", "settings_html")
    print_lits = _function_literals(cc_dir / "route_c41.py", "Setup", "print_settings")

    def note(needle):
        hits = [s for s in build if needle in s]
        if len(hits) != 1:
            raise ValueError("expected one build_html literal containing %r, found %d"
                             % (needle, len(hits)))
        return hits[0]
    return [
        ("css", "String", cc["CSS"]),
        ("heldOut", "String", cc["HELD_OUT"]),
        ("noGain", "String", cc["NO_GAIN"]),
        ("lightNote", "String", cc["LIGHT_NOTE"]),
        ("ruleTemplate", "String", _rule_template(cc_dir / "colorchecker_calibration.py",
                                                  cc["LOO_MARGIN"])),
        ("embedWidth", "Int", cc["EMBED_WIDTH"]),
        ("bracketSpreadMax", "Double", cc["BRACKET_SPREAD_MAX"]),
        ("dmax", "Double", cc["DMAX"]),
        ("ruleLine", "String", note("Means run over the usable patches")),
        ("alternativesNote", "String", note("Alternatives to the sensitivity model")),
        ("lightSensitivityNote", "String", note("Refits of every stage for each case")),
        ("commonSetNote", "String", note("Common evaluation set")),
        ("rangeSuppressedNote", "String", note("range suppressed: common patch set too small")),
        ("targetOutsideNote", "String", note("Target values outside [0, 1]")),
        ("rollMismatchManyNote", "String", note("frame(s) carry capture metadata")),
        ("rollMismatchOneNote", "String", note("metadata differs from the chart frame")),
        ("c41Footnote", "String", c41["FOOTNOTE"]),
        ("c41SameMaster", "String", c41["SAME_MASTER"]),
        ("c41Scope", "String", c41["SCOPE"]),
        ("c41RollText", "String", c41["ROLL_TEXT"]),
        ("c41Caveats", "[String]", list(c41["CAVEATS"])),
        ("c41Params", "[String]", list(c41["PARAMS"])),
        ("c41Trim", "[String]", list(c41["TRIM"])),
        ("c41BandText", "String", band[0]),
        ("c41BandTextFujicolor", "String", band[1]),
        ("c41BandTextAlternatives", "String", band[2]),
        ("c41SeparationError", "String", separation_error),
        ("c41SeparationValue", "String", separation_value),
        ("ecn2RouteLabel", "String", ecn2_route["route_label"]),
        ("ecn2Footnote", "String", ecn2["ECN2_FOOTNOTE"]),
        ("ecn2SameMaster", "String", ecn2["ECN2_SAME_MASTER"]),
        ("ecn2Scope", "String", ecn2["ECN2_SCOPE"]),
        ("ecn2N5Note", "String", ecn2["ECN2_N5_NOTE"]),
        ("ecn2PreviewNote", "String", ecn2["ECN2_PREVIEW_NOTE"]),
        ("ecn2RollText", "String", ecn2["ECN2_ROLL_TEXT"]),
        ("ecn2Caveats", "[String]", list(ecn2["ECN2_CAVEATS"])),
        ("ecn2XtCaveats", "[String]", list(ecn2["XT_CAVEATS"])),
        ("ecn2Params", "[String]", list(ecn2["PARAMS_ECN2"])),
        ("ecn2ParamsXt", "[String]", list(ecn2["PARAMS_XT"])),
        ("ecn2Diag", "[String]", list(ecn2["DIAG"])),
        ("ecn2Offd", "[String]", list(ecn2["OFFD"])),
        ("ecn2XtNode", "String", ecn2["XT_NODE"]),
        ("ecn2XtChain", "String", ecn2["XT_CHAIN"]),
        ("ecn2ChainWithCrosstalk", "String", chain_with_xt),
        ("ecn2ChainPlain", "String", chain_plain),
        ("c41GreysRule", "String", c41["GREYS_RULE"]),
        ("c41SlopeWarning", "String", c41["SLOPE_WARNING"]),
        ("c41PaperGamma", "[String: Double]", c41["PAPER_GAMMA"]),
        ("c41Diag", "[String]", list(c41["DIAG"])),
        ("c41Offd", "[String]", list(c41["OFFD"])),
        ("colourMatrixTitleRoll", "String", _cal_value(cal, "COLOUR_MATRIX_TITLE_ROLL")),
        ("colourMatrixTitlePrint", "String", _cal_value(cal, "COLOUR_MATRIX_TITLE_PRINT")),
        ("colourMatrixTitleMatrix", "String", _cal_value(cal, "COLOUR_MATRIX_TITLE_MATRIX")),
        ("colourMatrixNodeInstruction", "String", _cal_value(cal, "COLOUR_MATRIX_NODE_INSTRUCTION")),
        ("colourMatrixOmitInstruction", "String", _cal_value(cal, "COLOUR_MATRIX_OMIT_INSTRUCTION")),
        ("colourMatrixTableLabel", "String", _cal_value(cal, "COLOUR_MATRIX_TABLE_LABEL")),
        ("colourMatrixStrengthLabel", "String", _cal_value(cal, "COLOUR_MATRIX_STRENGTH_LABEL")),
        ("colourMatrixStrengthHelp", "String", _cal_value(cal, "COLOUR_MATRIX_STRENGTH_HELP")),
        ("colourMatrixQuietTitle", "String", _cal_value(cal, "COLOUR_MATRIX_QUIET_TITLE")),
        ("colourMatrixQuietText", "String", _cal_value(cal, "COLOUR_MATRIX_QUIET_TEXT")),
        ("colourMatrixQuietValid", "String", _cal_value(cal, "COLOUR_MATRIX_QUIET_VALID")),
        ("colourMatrixPreviewNote", "String", _cal_value(cal, "COLOUR_MATRIX_PREVIEW_NOTE")),
        ("colourMatrixScoresTitle", "String", _cal_value(cal, "COLOUR_MATRIX_SCORES_TITLE")),
        ("colourMatrixScoresSubtitle", "String", _cal_value(cal, "COLOUR_MATRIX_SCORES_SUBTITLE")),
        ("colourMatrixScoreRows", "[[String]]",
         [list(pair) for pair in _cal_value(cal, "COLOUR_MATRIX_SCORE_ROWS")]),
        ("colourMatrixTableHelp", "String", _cal_value(cal, "COLOUR_MATRIX_SCANNER_HELP")),
        ("colourMatrixSp3000Label", "String", _cal_value(cal, "COLOUR_MATRIX_SP3000_LABEL")),
        ("colourMatrixUnavailable", "String", _cal_value(cal, "COLOUR_MATRIX_UNAVAILABLE")),
        ("colourMatrixNoMatrix", "String", _cal_value(cal, "COLOUR_MATRIX_NO_MATRIX")),
        ("colourMatrixFewerPatches", "String", _cal_value(cal, "COLOUR_MATRIX_FEWER_PATCHES")),
        ("colourMatrixExposure", "String", _cal_value(cal, "COLOUR_MATRIX_EXPOSURE")),
        ("legacyNote", "String", _cal_value(cal, "LEGACY_NOTE")),
        ("c41MatrixNodeHeading", "String",
         _one(settings_lits, "Density Crosstalk.dctl (node 3, optional)</h3>")),
        ("c41MatrixPrintTableHtml", "String", _one(settings_lits, "Print table: %s")),
        ("c41MatrixComparisonHtml", "String", _one(settings_lits, "Colour patches, mean dE2000")),
        ("c41MatrixWarningsHtml", "String", _one(settings_lits, "<p>%s</p>")),
        ("c41MatrixWarningsPrefix", "String", next(t for t in settings_lits if t == "Warnings: ")),
        ("c41MatrixWarningsJoin", "String", next(t for t in settings_lits if t == "; ")),
        ("c41MatrixWarningsNone", "String", _one(settings_lits, "Warnings: none")),
        ("c41MatrixLeaveOutHtml", "String", _one(settings_lits, "Leave this node out")),
        ("c41MatrixShadowsNoteHtml", "String", "<p>%s.</p>" % c41["SHADOWS_NOTE"]),
        ("colourMatrixPrintHeading", "String",
         _one(print_lits, "Density Crosstalk.dctl (node 3, optional)")),
        ("colourMatrixPrintTableLabel", "String", _one(print_lits, "Print table")),
        ("colourMatrixPrintRowFormat", "String", _one(print_lits, "%-22s")),
        ("colourMatrixPrintComparison", "String",
         _one(print_lits, "colour patches, mean dE2000")),
        ("colourMatrixPrintWarning", "String", _one(print_lits, "WARNING %s")),
        ("colourMatrixPrintWarningsNone", "String", _one(print_lits, "  Warnings: none")),
        ("colourMatrixPrintLeaveOut", "String", _one(print_lits, "Leave this node out")),
        ("colourMatrixPrintShadowsNote", "String", "%s." % c41["SHADOWS_NOTE"]),
        ("gammaLinkLabel", "String", cal["GAMMA_LINK_LABEL"]),
        ("gammaLinkHelp", "String", cal["GAMMA_LINK_HELP"]),
        ("gammaLinkNote", "String", cal["GAMMA_LINK_NOTE"]),
        ("chartLightPrefix", "String", cal["CHART_LIGHT_PREFIX"]),
        ("chartLightTemplate", "String", _mod_template(cal_path, "_chart_light_warning")),
    ]


def _swift_string(text):
    out = ['"']
    for ch in text:
        if ch == "\\":
            out.append("\\\\")
        elif ch == '"':
            out.append('\\"')
        elif ch == "\n":
            out.append("\\n")
        elif ch == "\t":
            out.append("\\t")
        elif ch == "\r":
            out.append("\\r")
        elif ord(ch) < 0x20 or ord(ch) == 0x7F:
            out.append("\\u{%x}" % ord(ch))
        else:
            out.append(ch)
    out.append('"')
    return "".join(out)


def swift_source(project):
    lines = [
        "// Generated by packaging/calibration_packs/report_text.py from the engine",
        "// sources; do not edit.",
        "enum CalibrationReportText {",
    ]
    for name, kind, value in extract(project):
        if kind == "String":
            lines.append("    static let %s = %s" % (name, _swift_string(value)))
        elif kind == "[String]":
            lines.append("    static let %s: [String] = [" % name)
            for item in value:
                lines.append("        %s," % _swift_string(item))
            lines.append("    ]")
        elif kind == "Int":
            lines.append("    static let %s = %d" % (name, int(value)))
        elif kind == "Double":
            lines.append("    static let %s = %r" % (name, float(value)))
        elif kind == "[[String]]":
            lines.append("    static let %s: [[String]] = [" % name)
            for pair in value:
                lines.append("        [%s]," % ", ".join(_swift_string(item) for item in pair))
            lines.append("    ]")
        elif kind == "[String: Double]":
            lines.append("    static let %s: [String: Double] = [" % name)
            for key in sorted(value):
                lines.append("        %s: %r," % (_swift_string(key), float(value[key])))
            lines.append("    ]")
        else:
            raise ValueError("unknown kind %s" % kind)
    lines.append("}")
    return "\n".join(lines) + "\n"


def main(argv=None):
    parser = argparse.ArgumentParser(description="Extract the calibration report text constants.")
    parser.add_argument("--project", default=None)
    parser.add_argument("--swift", default=str(DEFAULT_OUT))
    parser.add_argument("--check", action="store_true")
    options = parser.parse_args(argv)
    project = options.project or os.environ.get("FILMSCAN_PROJECT") or str(HERE.parents[2])
    source = swift_source(project)
    target = Path(options.swift)
    if options.check:
        if not target.is_file() or target.read_text(encoding="utf-8") != source:
            print("%s is out of date; run packaging/calibration_packs/report_text.py" % target,
                  file=sys.stderr)
            return 1
        return 0
    target.write_text(source, encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
