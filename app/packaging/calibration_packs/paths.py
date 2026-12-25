"""Project root and engine import paths for the pack builders."""
import os
import sys
from pathlib import Path


def root(project=None):
    """Engine checkout root: explicit argument, else FILMSCAN_PROJECT."""
    value = project if project is not None else os.environ.get("FILMSCAN_PROJECT")
    if not value:
        raise RuntimeError("set FILMSCAN_PROJECT (or pass --project) to the engine checkout")
    return Path(value).expanduser().resolve()


def add_engine_paths(project=None):
    base = root(project)
    for path in (base, base / "engine" / "scan", base / "engine" / "c41",
                 base / "engine" / "colorchecker"):
        text = str(path)
        if text not in sys.path:
            sys.path.append(text)
    return base
