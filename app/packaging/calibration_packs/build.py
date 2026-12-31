#!/usr/bin/env python3
"""Write the native calibration packs: python -B packaging/calibration_packs/build.py OUT --project ROOT."""
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
PACKAGING = HERE.parent
if str(PACKAGING) not in sys.path:
    sys.path.insert(0, str(PACKAGING))

from calibration_packs import calib_packs  # noqa: E402


if __name__ == "__main__":
    raise SystemExit(calib_packs.main())
