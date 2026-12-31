#!/usr/bin/env python3
"""Synthetic inputs for the isolation check: python -B packaging/isolated_inputs.py OUT.

Writes OUT/scan/{pixelshift,superpixel,long,tiff} (two-frame scan folders)
and OUT/rolls/{c41,ecn2} (three-frame ColorChecker rolls with a chart session
and an anchor record). Needs NumPy, OpenEXR, tifffile and Pillow.

The builders mirror the development suite's synthetic scan folders, EXR
chart rolls and chart renderer.
"""
import json
import struct
import sys
from pathlib import Path

import numpy as np


# --------------------------------------------------------------- TIFF/DNG ---
# Minimal IFD/TIFF writer in the layout of the raw fixture writer.

class IfdRef:
    def __init__(self, target):
        self.target = target


class BlobRef:
    def __init__(self, target):
        self.target = target


FMT = {1: "B", 3: "H", 4: "I", 5: "II"}


def pack_value(typ, value):
    if isinstance(value, (IfdRef, BlobRef)):
        return 1, None
    if typ == 2:
        data = value if isinstance(value, bytes) else value.encode("ascii")
        if not data.endswith(b"\0"):
            data += b"\0"
        return len(data), data
    if typ in (1, 7):
        data = bytes(value)
        return len(data), data
    if typ in (5, 10):
        if (isinstance(value, tuple) and len(value) == 2
                and all(isinstance(v, int) for v in value)):
            vals = [value]
        else:
            vals = list(value)
        flat = []
        for num, den in vals:
            flat.extend((num, den))
        fmt = "<" + ("II" if typ == 5 else "ii") * len(vals)
        return len(vals), struct.pack(fmt, *flat)
    vals = list(value) if isinstance(value, (list, tuple)) else [value]
    return len(vals), struct.pack("<" + FMT[typ] * len(vals), *vals)


def build_tiff(order, ifds, blobs, nexts=None):
    little = order == "II"
    e = "<" if little else ">"
    sizes = []
    for entries in ifds:
        size = 2 + 12 * len(entries) + 4
        for _tag, typ, value in entries:
            if isinstance(value, (IfdRef, BlobRef)):
                continue
            _count, data = pack_value(typ, value)
            if len(data) > 4:
                size += len(data) + (len(data) & 1)
        sizes.append(size)
    offsets = []
    pos = 8
    for size in sizes:
        offsets.append(pos)
        pos += size
    blob_offsets = []
    for blob in blobs:
        pos = (pos + 1) & ~1
        blob_offsets.append(pos)
        pos += len(blob)
    out = bytearray(b"II" if little else b"MM")
    out += struct.pack(e + "HI", 42, offsets[0] if offsets else 0)
    for idx, entries in enumerate(ifds):
        assert len(out) == offsets[idx]
        entries = sorted(entries, key=lambda item: item[0])
        table_size = 2 + 12 * len(entries) + 4
        extra_base = offsets[idx] + table_size
        extra = bytearray()
        out += struct.pack(e + "H", len(entries))
        for tag, typ, value in entries:
            if isinstance(value, IfdRef):
                offset = offsets[value.target]
                count, data = 1, struct.pack(e + "I", offset)
            elif isinstance(value, BlobRef):
                offset = blob_offsets[value.target]
                count, data = 1, struct.pack(e + "I", offset)
            else:
                count, data = pack_value(typ, value)
                if not little and typ not in (1, 2, 7):
                    if typ in (5, 10):
                        pairs = (data[i:i + 4] for i in range(0, len(data), 4))
                        data = b"".join(p[::-1] for p in pairs)
                    else:
                        unit = {3: 2, 8: 2, 4: 4, 9: 4, 11: 4, 12: 8}[typ]
                        data = b"".join(data[i:i + unit][::-1]
                                        for i in range(0, len(data), unit))
            if len(data) <= 4:
                value_field = data + b"\0" * (4 - len(data))
            else:
                offset = extra_base + len(extra)
                value_field = struct.pack(e + "I", offset)
                extra += data
                if len(data) & 1:
                    extra += b"\0"
            out += struct.pack(e + "HHI", tag, typ, count) + value_field
        if nexts is None:
            nxt = offsets[idx + 1] if idx + 1 < len(offsets) else 0
        else:
            target = nexts[idx] if idx < len(nexts) else None
            nxt = offsets[target] if target is not None and target >= 0 else 0
        out += struct.pack(e + "I", nxt)
        out += extra
    for i, blob in enumerate(blobs):
        while len(out) < blob_offsets[i]:
            out += b"\0"
        out += blob
    return bytes(out)


def exif_list(exposure, fnumber, iso):
    return [
        (0x829A, 5, exposure),
        (0x829D, 5, fnumber),
        (0x8827, 3, [iso]),
    ]


def bayer_ifd(width, height, raw_ref, pattern, black, white, exif_ref=None):
    entries = [
        (254, 4, [0]),
        (256, 4, [width]),
        (257, 4, [height]),
        (258, 3, [16]),
        (259, 3, [1]),
        (262, 3, [32803]),
        (271, 2, "TestMake"),
        (272, 2, "TestModel"),
        (273, 4, raw_ref),
        (274, 3, [1]),
        (277, 3, [1]),
        (278, 4, [height]),
        (279, 4, [width * height * 2]),
        (284, 3, [1]),
        (33421, 3, [2, 2]),
        (33422, 1, bytes(pattern)),
        (50706, 1, bytes([1, 4, 0, 0])),
        (50708, 2, "TestCam"),
        (50717, 4, [white]),
    ]
    if len(black) == 4:
        entries.append((50713, 3, [2, 2]))
        entries.append((50714, 4, list(black)))
    else:
        entries.append((50713, 3, [1, 1]))
        entries.append((50714, 4, [int(black[0])]))
    if exif_ref is not None:
        entries.append((34665, 4, exif_ref))
    return entries


def write_bayer(path, img, pattern, black, white, exif=None, order="II"):
    height, width = img.shape
    endian = "<u2" if order == "II" else ">u2"
    raw_bytes = np.ascontiguousarray(img.astype(endian)).tobytes()
    blobs = [raw_bytes]
    exif_idx = 1 if exif is not None else None
    ifds = [bayer_ifd(width, height, BlobRef(0), pattern, black, white,
                      IfdRef(exif_idx) if exif_idx is not None else None)]
    if exif is not None:
        ifds.append(exif)
    Path(path).write_bytes(build_tiff(order, ifds, blobs))


def write_linear_quad(path, arr, black, white, exif=None, order="II"):
    height, width, samples = arr.shape
    assert samples == 4
    endian = "<u2" if order == "II" else ">u2"
    raw_bytes = np.ascontiguousarray(arr.astype(endian)).tobytes()
    entries = [
        (254, 4, [0]),
        (256, 4, [width]),
        (257, 4, [height]),
        (258, 3, [16, 16, 16, 16]),
        (259, 3, [1]),
        (262, 3, [34892]),
        (271, 2, "TestMake"),
        (272, 2, "TestModel"),
        (273, 4, BlobRef(0)),
        (274, 3, [1]),
        (277, 3, [4]),
        (278, 4, [height]),
        (279, 4, [len(raw_bytes)]),
        (284, 3, [1]),
        (50706, 1, bytes([1, 4, 0, 0])),
        (50708, 2, "TestCam"),
        (50713, 3, [1, 1]),
        (50714, 4, list(black)),
        (50717, 4, [white]),
    ]
    ifds = [entries]
    if exif is not None:
        entries.append((34665, 4, IfdRef(1)))
        ifds.append(exif)
    Path(path).parent.mkdir(parents=True, exist_ok=True)
    Path(path).write_bytes(build_tiff(order, ifds, [raw_bytes]))


# ----------------------------------------------------------- scan folders ---

def _quad_frame_values(height, width, white, base):
    ys, xs = np.mgrid[0:height, 0:width]
    wobble = ((xs + ys) % 17).astype(np.uint16)
    value = np.uint16(max(0, min(int(white) - 200, int(base))))
    plate = (value + wobble).astype(np.uint16)
    return np.stack([plate] * 4, axis=-1)


def _bayer_frame_values(height, width, white, base):
    ys, xs = np.mgrid[0:height, 0:width]
    wobble = ((xs + ys) % 17).astype(np.uint16)
    value = np.uint16(max(0, min(int(white) - 200, int(base))))
    return (value + wobble).astype(np.uint16)[:height, :width]


def write_scan_folder(folder, kind, frames=2, size=(64, 48)):
    """One synthetic raw scan folder: pixelshift, superpixel, long or tiff."""
    folder = Path(folder)
    folder.mkdir(parents=True, exist_ok=True)
    width, height = size
    exposure, fnumber, iso = (1, 125), (8, 1), 100
    white = 4095
    counter = 1
    if kind == "tiff":
        import tifffile
        for frame in range(frames):
            for base in (30000, 29000, 31000):
                value = base - frame * 2000
                arr = np.full((height, width, 3), int(value), dtype=np.uint16)
                extratags = [
                    (33434, 5, 1, tuple(exposure), False),
                    (34855, 3, 1, (iso,), False),
                    (33437, 5, 1, tuple(fnumber), False),
                ]
                tifffile.imwrite(str(folder / ("%04d.tif" % counter)), arr,
                                 extratags=extratags)
                counter += 1
        return
    for frame in range(frames):
        if kind == "superpixel":
            exif = exif_list(exposure, fnumber, iso)
            for offset in (0, 200, 400):
                img = _bayer_frame_values(height, width, white,
                                          2200 - frame * 600 + offset)
                write_bayer(folder / ("%04d.dng" % counter), img,
                            (0, 1, 1, 2), [64], white, exif=exif)
                counter += 1
        elif kind == "long":
            normal = exif_list(exposure, fnumber, iso)
            longer = exif_list((1, 30), fnumber, iso)
            for half_exif, offset, scale in ((normal, 0, 1), (longer, 600, 3)):
                for delta in (0, 200, 400):
                    base = 1200 * scale + frame * 300 + delta + offset
                    arr = _quad_frame_values(height, width, white, base)
                    write_linear_quad(folder / ("%04d.dng" % counter), arr,
                                      [100, 200, 300, 400], white, exif=half_exif)
                    counter += 1
        else:
            exif = exif_list(exposure, fnumber, iso)
            for offset in (0, 200, 400):
                base = 2000 - frame * 600 + offset
                arr = _quad_frame_values(height, width, white, base)
                write_linear_quad(folder / ("%04d.dng" % counter), arr,
                                  [100, 200, 300, 400], white, exif=exif)
                counter += 1


# ------------------------------------------------------------ chart rolls ---

def write_chart_exr(path, *, width=1280, height=960, pitch=160, patch=120,
                    background=0.18):
    """A synthetic EXR with a rendered 24-patch chart; returns patch centres."""
    import OpenEXR
    height = int(height)
    width = int(width)
    img = np.full((height, width, 3), float(background), dtype=np.float32)
    grid = np.zeros((24, 3), dtype=np.float64)
    rng = np.random.default_rng(5)
    for p in range(18):
        grid[p] = [rng.uniform(0.4, 1.4) for _ in range(3)]
    for i, p in enumerate(range(18, 24)):
        density = 1.35 - 0.20 * i
        grid[p] = [density + 0.05, density, density - 0.04]
    x0 = (width - (5 * pitch + patch)) // 2
    y0 = (height - (3 * pitch + patch)) // 2
    centres = []
    for p in range(24):
        col, row = p % 6, p // 6
        xa, ya = x0 + col * pitch, y0 + row * pitch
        img[ya:ya + patch, xa:xa + patch] = np.power(10.0, -grid[p]).astype(np.float32)
    header = {
        "compression": OpenEXR.ZIP_COMPRESSION,
        "type": OpenEXR.scanlineimage,
        "capture_metadata": json.dumps({"roll_anchor": {
            "rule": "synthetic", "gain": {"R": 1.5, "G": 1.25, "B": 2.0}}}),
    }
    OpenEXR.File(header, {"RGB": img}).write(str(path))
    for p in (0, 5, 18, 23):
        col, row = p % 6, p // 6
        centres.append([x0 + col * pitch + patch // 2, y0 + row * pitch + patch // 2])
    return centres


def write_roll(folder, stock, sensor, light="daylight"):
    """A three-frame synthetic ColorChecker roll with a saved chart session."""
    folder = Path(folder)
    folder.mkdir(parents=True, exist_ok=True)
    centres = None
    for index in range(1, 4):
        centres = write_chart_exr(folder / ("%04d.exr" % index))
    (folder / (folder.name + ".json")).write_text(json.dumps({
        "film_family": "negative",
        "measured": "2026-01-01",
        "dmin_exr_scale": {"R": 0.12, "G": 0.10, "B": 0.09},
        "gain": {"R": 1.05, "G": 1.0, "B": 0.97},
        "baked_into_exrs": {"gain": {"R": 1.05, "G": 1.0, "B": 0.97}},
    }, indent=1), encoding="utf-8")
    session = {
        "frame": "0002.exr",
        "corners": centres,
        "stock": stock,
        "sensor": sensor,
        "light": light,
        "light_auto": False,
        "window": 0.45,
    }
    cc = folder / "colorchecker_calibration"
    cc.mkdir(parents=True, exist_ok=True)
    (cc / "session.json").write_text(json.dumps(session), encoding="utf-8")
    return folder


def build(out):
    out = Path(out)
    sizes = {"pixelshift": (64, 48), "superpixel": (128, 96),
             "long": (64, 48), "tiff": (64, 48)}
    for kind in ("pixelshift", "superpixel", "long", "tiff"):
        write_scan_folder(out / "scan" / kind, kind, size=sizes[kind])
    write_roll(out / "rolls" / "c41", "portra400", "Canon_EOS_R5")
    write_roll(out / "rolls" / "ecn2", "50D", "Canon_EOS_R5")
    return out


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    if len(argv) != 1:
        print("usage: isolated_inputs.py OUT", file=sys.stderr)
        return 2
    build(argv[0])
    print("INPUTS_OK", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
