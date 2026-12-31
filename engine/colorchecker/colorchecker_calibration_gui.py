#!/usr/bin/env python3
"""Windows for colorchecker_calibration: pick the ColorChecker frame, fit the grid on it, choose stock and camera, run.

Started from a scan roll folder through `python3 engine/colorchecker/colorchecker_calibration.py` (no arguments, or
--gui). Window 1 shows thumbnails of the roll's frames. Window 2 shows the chosen frame as a stock-independent
positive with four draggable handles (the centres of patches 1, 6, 19 and 24, the convention of --corners), the 24
patch windows, the stock, camera and light choices, and a Run button. Both windows run in a short-lived child
process that writes the choices as JSON and exits; the analysis then runs in the Terminal's process, printing its
progress and results there. The native macOS matplotlib backend draws the windows (tkinter is not available).
"""
import hashlib, json, math, re, sys
from pathlib import Path
import numpy as np

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT)); sys.path.insert(0, str(ROOT / "engine" / "c41")); sys.path.insert(0, str(Path(__file__).resolve().parent))
import colorchecker_calibration as cc                                             # noqa: E402
import route_c41 as r41                                                # noqa: E402
import route_ecn2 as r2                                                # noqa: E402
from portra_stocks import STOCKS, cube_prefix                          # noqa: E402
from engine.ecn2 import v3_scene_engine as v3                          # noqa: E402

PREFS_PATH = Path.home() / ".config" / "film-scan-calibration" / "colorchecker_calibration.json"
DEFAULT_CAMERA = "Sony_ILCE-7RM3"
PAPERS = {"endura": "PortraEndura", "minilab": "Minilab"}
PAPER_NAMES = {"PortraEndura": "Portra Endura", "Minilab": "Minilab"}
LIGHTS = (("Daylight", "daylight"), ("Tungsten (A)", "A"), ("Tungsten 3200 K", "P:3200"))
THUMB_STEP = 16
PREVIEW_WIDTH = 2000
PICK_RADIUS_PX = 12
ZOOM_FACTOR = 1.25
MIN_VIEW_PX = 200
DENS_STEP = 4
HANDLES = (1, 6, 19, 24)


# ---------------- pure functions ----------------
def roll_json(roll):
    roll = Path(roll)
    p = roll / (roll.name + ".json")
    if p.is_file():
        return p
    js = sorted(roll.glob("*.json"))
    return js[0] if len(js) == 1 else None


def dmin_file(roll):
    p = roll_json(roll)
    if p is None:
        return None
    try:
        return json.load(open(p))["frames"]["dmin"]["R"]["file"]
    except (OSError, KeyError, TypeError, ValueError):
        return None


def list_frames(roll):
    """Sorted *.exr of the roll without plain.exr and the D-min frame named in the roll JSON."""
    skip = {"plain.exr", dmin_file(roll)}
    return [f for f in sorted(Path(roll).glob("*.exr")) if f.name not in skip]


def paper_for(stock):
    p = STOCKS[stock]["print_paper"]
    if p not in PAPERS:
        raise ValueError("stock %s prints on %r: no paper offered" % (stock, p))
    return PAPERS[p]


def is_ecn2(stock):
    """True for a key of v3_scene_engine.STOCKS (the ECN-2 ADX16 route)."""
    return stock in v3.STOCKS


def paper_or_none(stock):
    """Print paper token of a C-41 stock; None for an ECN-2 stock."""
    return None if is_ecn2(stock) else paper_for(stock)


def paper_text(stock):
    if not stock:
        return "Paper: -"
    if is_ecn2(stock):
        return "Paper: none (ECN-2 ADX16 route)"
    return "Paper: %s" % PAPER_NAMES[paper_for(stock)]


def paper_line(stock):
    """The window's paper line: a Kodak run also fits the matrix of Endura Premier."""
    kodak = stock and not is_ecn2(stock) and paper_for(stock) == "PortraEndura"
    return paper_text(stock) + (", Endura Premier" if kodak else "")


def default_light(stock):
    return "P:3200" if stock in ("200T", "500T") else "daylight"


def stock_choices():
    """[(key, display name, available, reason)] for every registry stock, then the Vision3 stocks."""
    out = []
    for key in STOCKS:
        name = STOCKS[key].get("display_name", key)
        if not (ROOT / "data" / "films" / ("%s_spectral_sensitivity.json" % r41.stock_stem(key))).is_file():
            out.append((key, name, False, "no spectral sensitivity data"))
        elif not r41.print_path(key, paper_for(key)).is_file():
            out.append((key, name, False, "print cube missing"))
        else:
            out.append((key, name, True, ""))
    dctl = r2.PL_DCTL.read_text() if r2.PL_DCTL.is_file() else None
    for key, rec in v3.STOCKS.items():
        name = rec["display_name"]
        if not Path(rec["sensitivity"]).is_file():
            out.append((key, name, False, "no spectral sensitivity data"))
        elif dctl is None:
            out.append((key, name, False, "Printer Lights ADX16.dctl missing"))
        elif "LS_VISION3_" + key.upper() not in dctl:
            out.append((key, name, False, "Printer Lights ADX16.dctl lacks this stock"))
        else:
            out.append((key, name, True, ""))
    return out


RADIO_COLOUR = "blue"


def _words(s):
    """The words of a name, lower case; the parentheses of a display name hold a film code, not a part of the name."""
    return re.findall(r"[a-z0-9]+", re.sub(r"\(.*?\)", " ", str(s).lower()))


def _join(words):
    """The words as one text; a border between two digits stays, so "2 50D" is not "250D"."""
    return re.sub(r"(?<=[0-9]) (?![0-9])|(?<![0-9]) ", "", " ".join(words))


def guess_stock(folder_name):
    """The stock whose name stands as whole words in the folder name ("portra_160_2"); None without one, or with two."""
    names = {}
    for key, rec in STOCKS.items():
        for name in (key, rec.get("display_name", key)):
            names[_join(_words(name))] = key
    for key, rec in v3.STOCKS.items():
        for name in (key, rec["display_name"]):
            names[_join(_words(name))] = key
    w = _words(folder_name)
    found = {names.get(_join(w[i:j])) for i in range(len(w)) for j in range(i + 1, len(w) + 1)} - {None}
    return found.pop() if len(found) == 1 else None


def camera_choices(stock):
    """Folder names under builds/ that hold this stock's cube, sorted.

    C-41: the Status M cube, and the camera's SSF file (the sheet model needs it). ECN-2: Vision3 to ADX16.cube."""
    b = ROOT / "builds"
    if is_ecn2(stock):
        return sorted(d.name for d in b.iterdir()
                      if d.is_dir() and not d.name.startswith("_") and (d / r2.CUBE_REL).is_file())
    pre = cube_prefix(STOCKS[stock])
    return sorted(d.name for d in b.iterdir()
                  if d.is_dir() and not d.name.startswith("_") and (d / "c41" / ("%s_StatusM.cube" % pre)).is_file()
                  and (ROOT / "data" / "cameras" / ("%s_ssf.json" % d.name)).is_file())


def load_prefs(path=None):
    try:
        d = json.load(open(path or PREFS_PATH))
        return d if isinstance(d, dict) else {}
    except (OSError, ValueError):
        return {}


def save_prefs(d, path=None):
    p = Path(path or PREFS_PATH)
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(json.dumps(d, indent=1))


def default_camera(choices, prefs):
    if prefs.get("camera") in choices:
        return prefs["camera"]
    if DEFAULT_CAMERA in choices:
        return DEFAULT_CAMERA
    return choices[0] if choices else None


def session_path(roll):
    return Path(roll) / "colorchecker_calibration" / "session.json"


def load_session(roll):
    try:
        d = json.load(open(session_path(roll)))
        return d if isinstance(d, dict) else {}
    except (OSError, ValueError):
        return {}


def save_session(roll, d):
    p = session_path(roll)
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(json.dumps(d, indent=1))


def preview_rgb(img, step):
    """Stock-independent positive for placing the chart: density per channel, 1st..99th percentile -> 0..1, 8-bit."""
    sub = np.asarray(img[::step, ::step], np.float64)
    D = -np.log10(np.maximum(sub, 1e-6))
    out = np.empty(D.shape, np.uint8)
    for c in range(3):
        lo, hi = np.percentile(D[..., c], [1, 99])
        out[..., c] = np.round(np.clip((D[..., c] - lo) / (hi - lo if hi > lo else 1.0), 0.0, 1.0) * 255).astype(np.uint8)
    return out


def grey_order_ok(Dg):
    """True when the scanner-density G medians of patches 19..24 strictly decrease."""
    d = np.asarray(Dg, float)
    return bool(len(d) == 6 and np.isfinite(d).all() and np.all(np.diff(d) < 0))


def thumbnail(path, cache_dir, step=THUMB_STEP):
    """Preview of one frame, cached as PNG keyed by file name, size and mtime."""
    from PIL import Image
    path = Path(path)
    st = path.stat()
    key = hashlib.sha1(("%s|%d|%d" % (path.name, st.st_size, st.st_mtime_ns)).encode()).hexdigest()[:12]
    cache = Path(cache_dir) / ("%s_%s.png" % (path.stem, key))
    try:
        return np.asarray(Image.open(cache).convert("RGB"))
    except (OSError, ValueError):
        pass
    img, _ = cc.read_exr_rgb(path)
    rgb = preview_rgb(img, step)
    cache.parent.mkdir(parents=True, exist_ok=True)
    Image.fromarray(rgb).save(cache)
    return rgb


# ---------------- window 1 ----------------
class FramePicker:
    """Thumbnail grid of the roll's frames; click selects, Next continues, Cancel exits."""

    def __init__(self, roll, frames, preselect=None):
        import matplotlib.pyplot as plt
        from matplotlib.widgets import Button
        self.plt, self.roll, self.frames = plt, Path(roll), list(frames)
        self.selected = len(self.frames) - 1
        if preselect:
            for i, f in enumerate(self.frames):
                if f.name == preselect:
                    self.selected = i
        n = len(self.frames)
        self.cols = max(1, int(math.ceil(math.sqrt(n * 1.5))))
        self.rows = int(math.ceil(n / self.cols))
        self.fig = plt.figure(figsize=(11, 8))
        self.fig.canvas.manager.set_window_title("Chart frame") if self.fig.canvas.manager else None
        self.axes = []
        for i in range(n):
            ax = self.fig.add_axes([0.02 + (i % self.cols) / self.cols * 0.96, 0.12 + (self.rows - 1 - i // self.cols) / self.rows * 0.84,
                                    0.96 / self.cols - 0.01, 0.84 / self.rows - 0.04])
            ax.set_xticks([]); ax.set_yticks([])
            ax.set_title(self.frames[i].name, fontsize=8)
            self.axes.append(ax)
        self.msg = self.fig.text(0.5, 0.97, "", ha="center", va="top")
        self.result = None
        bn = Button(self.fig.add_axes([0.70, 0.02, 0.12, 0.06]), "Next"); bc = Button(self.fig.add_axes([0.84, 0.02, 0.12, 0.06]), "Cancel")
        bn.on_clicked(lambda e: self.on_next()); bc.on_clicked(lambda e: self.on_cancel())
        self._buttons = (bn, bc)
        self.fig.canvas.mpl_connect("button_press_event", self.on_click)
        self.mark()

    def load(self):
        cache = self.roll / "colorchecker_calibration" / "thumbs"
        for i, f in enumerate(self.frames):
            self.msg.set_text("loading %d/%d" % (i + 1, len(self.frames)))
            self.fig.canvas.draw_idle(); self.plt.pause(0.001)
            try:
                self.axes[i].imshow(thumbnail(f, cache), aspect="equal")
            except Exception as e:                                 # an unreadable frame stays blank
                self.axes[i].text(0.5, 0.5, "unreadable\n%s" % type(e).__name__, ha="center", transform=self.axes[i].transAxes)
        self.msg.set_text("click the ColorChecker frame, then Next")
        self.fig.canvas.draw_idle()

    def mark(self):
        for i, ax in enumerate(self.axes):
            on = i == self.selected
            for sp in ax.spines.values():
                sp.set_edgecolor("#e0a000" if on else "#888888"); sp.set_linewidth(4 if on else 0.8)
        self.fig.canvas.draw_idle()

    def on_click(self, ev):
        for i, ax in enumerate(self.axes):
            if ev.inaxes is ax:
                self.selected = i
                self.mark()
                return

    def on_next(self):
        self.result = self.frames[self.selected]
        self.plt.close(self.fig)

    def on_cancel(self):
        self.result = None
        self.plt.close(self.fig)


# ---------------- window 2 ----------------
class GridEditor:
    """Frame preview with four draggable handles, 24 windows, stock, camera and light choices, and Run."""

    def __init__(self, roll, frame, img, session=None, prefs=None, window=0.45):
        import matplotlib.pyplot as plt
        from matplotlib.patches import Rectangle
        from matplotlib.widgets import Button, RadioButtons
        self.plt, self.RadioButtons = plt, RadioButtons
        self.roll, self.frame = Path(roll), Path(frame)
        session, prefs = session or {}, prefs or {}
        self.img = img
        self.H_, self.W_ = img.shape[:2]
        self.window = float(session.get("window", window))
        self.dens = -np.log10(np.maximum(np.asarray(img[::DENS_STEP, ::DENS_STEP], np.float64), 1e-6))
        self.stocks = stock_choices()
        self.label_key = {}
        for key, name, ok, why in self.stocks:
            self.label_key["%s%s" % (name, "" if ok else "  [%s]" % why)] = key
        self.avail = {k: ok for k, _, ok, _ in self.stocks}
        if session.get("corners") and len(session["corners"]) == 4:
            self.initial = [list(map(float, c)) for c in session["corners"]]
        else:
            x0, x1, y0, y1 = 0.35 * self.W_, 0.65 * self.W_, 0.35 * self.H_, 0.65 * self.H_
            self.initial = [[x0, y0], [x1, y0], [x0, y1], [x1, y1]]
        self.corners = [list(c) for c in self.initial]
        self.drag, self.grab, self.pan = None, (0.0, 0.0), None
        guess = guess_stock(self.roll.name)     # without a stock, nothing is selected and Run asks for one
        self.stock = next((k for k in (session.get("stock"), guess) if self.avail.get(k)), None)
        self.sensor = session.get("sensor")
        self.prefs = prefs
        # follows the stock until the user picks a light; a session records whether its light was picked (older sessions: picked)
        self.light_auto = session.get("light") not in [v for _, v in LIGHTS] or bool(session.get("light_auto", False))
        self.light = default_light(self.stock) if self.light_auto else session["light"]
        self.result = None
        self.grey_ok, self.inside = False, [True] * 24

        self.fig = plt.figure(figsize=(14, 8))
        if self.fig.canvas.manager:
            self.fig.canvas.manager.set_window_title("Chart grid: %s" % self.frame.name)
        self.ax = self.fig.add_axes([0.03, 0.21, 0.62, 0.75])
        step = max(1, int(math.ceil(self.W_ / PREVIEW_WIDTH)))
        self.ax.imshow(preview_rgb(img, step), extent=(0, self.W_, self.H_, 0), interpolation="nearest")
        self.ax.set_xlim(0, self.W_); self.ax.set_ylim(self.H_, 0)
        self.rects = [Rectangle((0, 0), 1, 1, fill=False, lw=1.2, ec="yellow") for _ in range(24)]
        self.nums = [self.ax.text(0, 0, str(i + 1), color="white", fontsize=9, ha="center", va="center",
                                  bbox=dict(fc="black", ec="none", alpha=0.5, pad=1)) for i in range(24)]
        for r in self.rects:
            self.ax.add_patch(r)
        self.hm = self.ax.plot([], [], "o", ms=10, mfc="none", mec="cyan", mew=2)[0]
        self.hl = [self.ax.text(0, 0, str(n), color="cyan", fontsize=12, weight="bold") for n in HANDLES]
        self.status = self.fig.text(0.03, 0.155, "", fontsize=11)

        self.ax_stock = self.fig.add_axes([0.68, 0.52, 0.30, 0.44])
        labels = list(self.label_key)
        act = list(self.label_key.values()).index(self.stock) if self.stock else 0
        # RadioButtons always starts with one active button: a transparent colour hides it until the user picks a stock
        self.stock_radio = RadioButtons(self.ax_stock, labels, active=act, activecolor=RADIO_COLOUR if self.stock else (0, 0, 0, 0),
                                        label_props=dict(fontsize=[9] * len(labels)))
        self.stock_radio.on_clicked(self.on_stock)
        self.paper_text = self.fig.text(0.68, 0.485, "", fontsize=10)
        self.ax_cam = self.fig.add_axes([0.68, 0.215, 0.30, 0.255])
        self.ax_light = self.fig.add_axes([0.68, 0.11, 0.30, 0.09])
        self.light_radio = RadioButtons(self.ax_light, [n for n, _ in LIGHTS], active=[v for _, v in LIGHTS].index(self.light))
        self.light_radio.on_clicked(self.on_light)
        self._btn = []
        for x, y, w, name, fn in ((0.03, 0.085, 0.09, "Zoom in", self.zoom_in), (0.13, 0.085, 0.09, "Zoom out", self.zoom_out),
                                  (0.23, 0.085, 0.09, "Fit chart", self.fit_chart), (0.33, 0.085, 0.10, "Full frame", self.full_frame),
                                  (0.03, 0.02, 0.09, "Rotate", self.rotate), (0.13, 0.02, 0.09, "Flip", self.flip),
                                  (0.23, 0.02, 0.09, "Reset", self.reset), (0.68, 0.02, 0.13, "Run", self.on_run),
                                  (0.84, 0.02, 0.13, "Cancel", self.on_cancel)):
            b = Button(self.fig.add_axes([x, y, w, 0.05]), name)
            b.on_clicked(lambda e, f=fn: f())
            self._btn.append(b)
        self.build_cameras()
        for ev, fn in (("button_press_event", self.on_press), ("motion_notify_event", self.on_motion),
                       ("button_release_event", self.on_release), ("scroll_event", self.on_scroll)):
            self.fig.canvas.mpl_connect(ev, fn)
        self.pan = None
        if session.get("corners") and len(session["corners"]) == 4:
            self.fit_chart()
        self.update()

    # -- stock, camera, light --
    def build_cameras(self):
        self.ax_cam.clear()
        self.cams = camera_choices(self.stock) if self.stock else []
        if self.sensor not in self.cams:
            self.sensor = default_camera(self.cams, self.prefs)
        if self.cams:
            self.cam_radio = self.RadioButtons(self.ax_cam, self.cams, active=self.cams.index(self.sensor),
                                               label_props=dict(fontsize=[8] * len(self.cams)))
            self.cam_radio.on_clicked(self.on_camera)
        else:
            self.cam_radio = None
            self.ax_cam.text(0.02, 0.5, "no camera build for this stock" if self.stock else "choose a stock first", transform=self.ax_cam.transAxes)
            self.ax_cam.set_xticks([]); self.ax_cam.set_yticks([])
        self.paper_text.set_text(paper_line(self.stock))
        self.fig.canvas.draw_idle()

    def on_stock(self, label):
        self.stock_radio.set_radio_props(dict(facecolor=RADIO_COLOUR))
        key = self.label_key[label]
        if not self.avail[key]:
            self.stock = None
            self.build_cameras()
            self.say("stock not available: %s" % label, "red")
            return
        self.stock = key
        self.build_cameras()
        if self.light_auto and default_light(key) != self.light:
            self.light = default_light(key)
            self._setting_light = True
            try:
                self.light_radio.set_active([v for _, v in LIGHTS].index(self.light))
            finally:
                self._setting_light = False
        self.update()

    def on_camera(self, label):
        self.sensor = label

    def on_light(self, label):
        self.light = dict(LIGHTS)[label]
        if not getattr(self, "_setting_light", False):
            self.light_auto = False

    def say(self, text, colour):
        self.status.set_text(text); self.status.set_color(colour)
        self.fig.canvas.draw_idle()

    # -- grid --
    def rotate(self):
        c = self.corners                       # order 1, 6, 19, 24; the cycle 1 -> 6 -> 24 -> 19 -> 1 moves the labels
        self.corners = [c[2], c[0], c[3], c[1]]
        self.update()

    def flip(self):
        c = self.corners
        self.corners = [c[1], c[0], c[3], c[2]]
        self.update()

    def reset(self):
        self.corners = [list(c) for c in self.initial]
        self.update()

    def _patch_median_g(self, rect):
        x0, y0, x1, y1 = (int(v // DENS_STEP) for v in rect)
        x0, y0 = max(x0, 0), max(y0, 0)
        w = self.dens[y0:max(y1, y0), x0:max(x1, x0), 1]
        return float(np.median(w)) if w.size else math.nan

    def update(self):
        try:
            H = cc.grid_homography(self.corners)
            rects, inside, dg = [], [], []
            for p in range(24):
                c, r = p % 6, p // 6
                rc = cc.window_rect(H, c, r, self.window)
                rects.append(rc); inside.append(cc.window_inside(H, c, r, rc))
                if p >= 18:
                    dg.append(self._patch_median_g(rc))
        except Exception:
            self.grey_ok, self.inside = False, [False] * 24
            self.say("grid is degenerate: move the handles apart", "red")
            return
        self.inside = inside
        for p, (rc, ins) in enumerate(zip(rects, inside)):
            self.rects[p].set_xy((rc[0], rc[1])); self.rects[p].set_width(rc[2] - rc[0]); self.rects[p].set_height(rc[3] - rc[1])
            self.rects[p].set_edgecolor("yellow" if ins else "red")
            self.nums[p].set_position(((rc[0] + rc[2]) / 2, (rc[1] + rc[3]) / 2))
        self.hm.set_data([c[0] for c in self.corners], [c[1] for c in self.corners])
        for t, c in zip(self.hl, self.corners):
            t.set_position((c[0] + 8, c[1] - 8))
        self.grey_ok = grey_order_ok(dg)
        if self.grey_ok:
            self.say("grey column order OK", "green")
        else:
            self.say("grey column runs the wrong way: use Rotate or Flip", "red")
        self.fig.canvas.draw_idle()

    # -- view --
    def view(self):
        """(x0, x1, y_top, y_bottom) of the visible region in full-resolution pixels."""
        x0, x1 = self.ax.get_xlim()
        yb, yt = self.ax.get_ylim()
        return x0, x1, yt, yb

    def set_view(self, x0, x1, yt, yb):
        """Show the region, clamped to the frame (width and height never exceed it)."""
        w, h = min(x1 - x0, self.W_), min(yb - yt, self.H_)
        x0 = min(max(x0, 0.0), self.W_ - w)
        yt = min(max(yt, 0.0), self.H_ - h)
        self.ax.set_xlim(x0, x0 + w)
        self.ax.set_ylim(yt + h, yt)
        self.fig.canvas.draw_idle()

    def zoom(self, factor, cx, cy):
        """Zoom about (cx, cy); the view stays between the full frame and MIN_VIEW_PX wide."""
        x0, x1, yt, yb = self.view()
        w = x1 - x0
        new_w = min(max(w / factor, MIN_VIEW_PX), self.W_)
        f = w / new_w
        self.set_view(cx + (x0 - cx) / f, cx + (x1 - cx) / f, cy + (yt - cy) / f, cy + (yb - cy) / f)

    def zoom_in(self):
        x0, x1, yt, yb = self.view()
        self.zoom(ZOOM_FACTOR, (x0 + x1) / 2, (yt + yb) / 2)

    def zoom_out(self):
        x0, x1, yt, yb = self.view()
        self.zoom(1 / ZOOM_FACTOR, (x0 + x1) / 2, (yt + yb) / 2)

    def full_frame(self):
        self.set_view(0.0, self.W_, 0.0, self.H_)

    def fit_chart(self):
        """View = bounding box of the four handles plus one patch pitch, at the frame's aspect."""
        c = np.asarray(self.corners, float)
        pitch = float(np.linalg.norm(c[1] - c[0])) / 5.0
        x0, x1 = c[:, 0].min() - pitch, c[:, 0].max() + pitch
        y0, y1 = c[:, 1].min() - pitch, c[:, 1].max() + pitch
        asp = self.W_ / self.H_
        w, h = x1 - x0, y1 - y0
        if w / h < asp:
            w = h * asp
        else:
            h = w / asp
        w = max(w, MIN_VIEW_PX)
        h = w / asp
        cx, cy = (x0 + x1) / 2, (y0 + y1) / 2
        self.set_view(cx - w / 2, cx + w / 2, cy - h / 2, cy + h / 2)

    def on_scroll(self, ev):
        if ev.inaxes is not self.ax or ev.xdata is None or ev.ydata is None:
            return
        step = getattr(ev, "step", None)
        if not step:
            step = 1 if getattr(ev, "button", "up") == "up" else -1
        self.zoom(ZOOM_FACTOR ** step, ev.xdata, ev.ydata)

    # -- mouse (event-like objects with x, y, xdata, ydata, inaxes, button) --
    def on_press(self, ev):
        if ev.inaxes is not self.ax or getattr(ev, "button", 1) not in (1, None):
            return
        pts = self.ax.transData.transform(np.asarray(self.corners, float))
        d = np.hypot(pts[:, 0] - ev.x, pts[:, 1] - ev.y)
        i = int(np.argmin(d))
        if d[i] <= PICK_RADIUS_PX:
            self.drag = i
            self.grab = (self.corners[i][0] - ev.xdata, self.corners[i][1] - ev.ydata)
        else:
            self.pan = (ev.x, ev.y, self.view())

    def on_motion(self, ev):
        if self.drag is not None:
            if ev.xdata is None or ev.ydata is None:
                return
            self.corners[self.drag] = [ev.xdata + self.grab[0], ev.ydata + self.grab[1]]
            self.update()
        elif self.pan is not None:
            sx, sy, (x0, x1, yt, yb) = self.pan
            bb = self.ax.bbox
            dx = (ev.x - sx) * (x1 - x0) / bb.width
            dy = (ev.y - sy) * (yb - yt) / bb.height
            self.set_view(x0 - dx, x1 - dx, yt + dy, yb + dy)

    def on_release(self, ev):
        self.drag, self.pan = None, None

    # -- run / cancel --
    def blocker(self):
        if not self.stock:
            return "choose an available stock"
        if not self.sensor:
            return "no camera build for this stock"
        if not self.grey_ok:
            return "grey column order is wrong: use Rotate or Flip"
        if not self.inside[cc.N5]:
            return "the window of patch 22 (Neutral 5) leaves its patch: move the handles"
        return None

    def on_run(self):
        why = self.blocker()
        if why:
            self.say(why, "red")
            return
        self.result = dict(frame=self.frame, corners=[[int(round(v)) for v in c] for c in self.corners], stock=self.stock,
                           sensor=self.sensor, light=self.light, light_auto=self.light_auto, window=self.window, paper=paper_or_none(self.stock))
        save_run_state(self.roll, self.result)
        self.plt.close(self.fig)

    def on_cancel(self):
        self.result = None
        self.plt.close(self.fig)


# ---------------- entry ----------------
def save_run_state(roll, r):
    """Session and last-used camera of a run."""
    save_session(roll, dict(frame=Path(r["frame"]).name, corners=r["corners"], stock=r["stock"], sensor=r["sensor"],
                            light=r["light"], light_auto=bool(r.get("light_auto", False)), window=r["window"]))
    prefs = load_prefs()
    prefs["camera"] = r["sensor"]
    save_prefs(prefs)


def analysis_argv(roll, r):
    """colorchecker_calibration.main arguments of a GUI result."""
    return (["--roll-dir", str(roll), "--chart", str(r["frame"]), "--stock", r["stock"], "--sensor", r["sensor"]]
            + ([] if r.get("paper") is None else ["--paper", r["paper"]]) + ["--corners"]
            + ["%d,%d" % tuple(c) for c in r["corners"]] + ["--light", r["light"], "--window", str(r["window"])]
            + (["--crosstalk"] if r.get("crosstalk") and r.get("paper") is None else []))


def run_analysis(roll, r):
    """Run the analysis in this process, in the Terminal; returns colorchecker_calibration.main's exit code."""
    print()
    print("Running the analysis on %s (%s, %s, %s)..." % (Path(r["frame"]).name, r["stock"], r["sensor"], r.get("paper") or "ECN-2 ADX16"), flush=True)
    return cc.main(analysis_argv(roll, r))


def choose(roll):
    """Both windows; the editor's result dict, or None when cancelled. Runs in the GUI child process."""
    import matplotlib
    matplotlib.use("macosx")
    import matplotlib.pyplot as plt
    frames = list_frames(roll)
    session = load_session(roll)
    pick = FramePicker(roll, frames, session.get("frame"))
    pick.load()
    plt.show()
    if pick.result is None:
        return None
    img, _ = cc.read_exr_rgb(pick.result)
    sess = session if session.get("frame") == pick.result.name else {k: v for k, v in session.items() if k in ("stock", "sensor", "light", "light_auto", "window")}
    editor = GridEditor(roll, pick.result, img, sess, load_prefs())
    plt.show()
    return editor.result


def gui_child(roll, result_path):
    """Entry of the GUI child process: write the choices (or a cancel marker) as JSON, then exit."""
    r = choose(Path(roll))
    out = {"cancelled": True} if r is None else dict(r, frame=str(r["frame"]))
    Path(result_path).write_text(json.dumps(out))
    return 0


def run(roll_dir, crosstalk=False):
    """The windows in a child process, then the analysis here, in the Terminal. Returns an exit code (the
    analysis's, 1 cancelled, 2 not a roll folder, 3 the window process failed). crosstalk adds --crosstalk to the
    analysis of an ECN-2 stock (analysis_argv).

    The windows live in their own process because the native macOS backend removes a closed window only when the
    Cocoa event loop runs again: an analysis started in the same process after Run left a frozen window on screen.
    A process that has exited leaves no window behind."""
    import subprocess, tempfile
    if crosstalk:
        r2.require_crosstalk()
    roll = Path(roll_dir).resolve()
    if not list_frames(roll) or roll_json(roll) is None:
        print("%s is not a scan roll folder: it needs at least one .exr and a roll JSON (<folder name>.json or the only .json)." % roll)
        return 2
    with tempfile.TemporaryDirectory() as t:
        res = Path(t) / "choice.json"
        code = subprocess.run([sys.executable, str(Path(__file__).resolve()), "--gui-child", str(roll), str(res)]).returncode
        if code != 0 or not res.is_file():
            print("The window process failed (exit %d)." % code)
            return 3
        r = json.loads(res.read_text())
    if r.get("cancelled"):
        return 1
    r["frame"] = Path(r["frame"])
    r["crosstalk"] = bool(crosstalk)
    return run_analysis(roll, r)


if __name__ == "__main__" and len(sys.argv) == 4 and sys.argv[1] == "--gui-child":
    sys.exit(gui_child(sys.argv[2], sys.argv[3]))
