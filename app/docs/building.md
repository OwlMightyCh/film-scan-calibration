# Building Film Scan

Film Scan lives in the folder `app/` of the
[Film Scan Calibration](https://github.com/OwlMightyCh/film-scan-calibration)
project and builds from that checkout. The build puts the data, DCTLs and
tables the app reads into the bundle. The built app needs no checkout, Python,
Homebrew or Terminal.

## What the build needs

- A Mac with Apple silicon running macOS 15 or later.
- The command line developer tools (`xcode-select --install`). Xcode is not
  needed.
- Python 3.10 or later with the packages in `packaging/build-requirements.in`.
  The build prepares the calibration data with it. No Python enters the app.
- ExifTool from Homebrew (`brew install exiftool`). The build copies it into
  the app, where it runs on the Perl that macOS provides.
- The project's tables. They come from the archives of the project's
  [release](https://github.com/OwlMightyCh/film-scan-calibration/releases/latest).

## Build

Get the project and install the Python packages in an environment of their own:

```bash
git clone --branch app-v0.4.11 https://github.com/OwlMightyCh/film-scan-calibration.git
cd film-scan-calibration
python3 -m venv ~/film-scan-build
source ~/film-scan-build/bin/activate
python3 -m pip install -r app/packaging/build-requirements.in
```

Create `builds/` and unpack the release archives into it. Each archive holds
one folder: `print` or a camera. The macOS `tar` reads 7z files:

```bash
mkdir -p builds
for archive in ~/Downloads/film-scan-tables/*.7z; do tar -xf "$archive" -C builds; done
```

Then build:

```bash
python3 -B app/packaging/build_app.py
```

The build writes the app to
`~/Library/Caches/film-scan-app-build/out/Film Scan.app`. At the end it checks
the bundle: every file the app opens is present, every library is inside the
bundle or part of macOS, and the signature is valid.

| Option | Effect |
|---|---|
| `--project DIR` | Reads the data and tables from another checkout. The default is the folder that contains `app/`. |
| `--camera FOLDER` | Includes only the tables from this camera folder. Repeat the flag for more cameras. The default includes every published camera. |
| `--out DIR` | Writes the app into `DIR`. |
| `--zip` | Also writes `Film Scan.zip` beside the app. |

The tables inside the app are stored with HFS+ compression. Copy the app with
`ditto --hfsCompression` to keep it compact:

```bash
ditto --hfsCompression "$HOME/Library/Caches/film-scan-app-build/out/Film Scan.app" "/Applications/Film Scan.app"
```

The app carries no signing certificate. On another Mac, macOS asks for
approval in System Settings the first time the app opens.

## Check the build

Run the isolation check with the same Python environment, from a folder outside
the checkout. After a build with `--out`, name the app as the argument:

```bash
sh /path/to/film-scan-calibration/app/packaging/check_isolated.sh "/path/to/Film Scan.app"
```

The script runs the built app's service with the checkout, Homebrew and every
Python environment hidden. It converts and calibrates synthetic frames, then
prints `ISOLATED_OK` as its last line.

## Development

The app has three parts:

| Part | Folder | Language |
|---|---|---|
| Window | `macos/Sources/FilmScan`, `FilmScanUI`, `FilmScanCore` | Swift |
| Service: every flow, rule and text | `macos/Sources/filmscan-service`, `FilmScanService` | Swift |
| Raw decoding, merging, measuring and fitting | `macos/Sources/ScanCore`, `native/` | C++ |

`packaging/` holds the build: `build_app.py`, and in `calibration_packs/` the
scripts that prepare the calibration data. `build.py` runs `calib_packs.py`,
which makes one pack for each camera and stock with `calib_setup_pack.py`,
`calib_ecn2_pack.py` and `calib_model_pack.py`. `catalogue.py` lists what the
app offers, by the rules in `calibration_rules.py` and the texts in
`report_text.py`. The isolation check uses `isolated_bundle.py`,
`isolated_inputs.py` and `isolated_probe.py`.

The window starts the service and exchanges one JSON object per line with it.
Build the C++ library first, then the Swift package:

```bash
cd app
sh native/build_scancore.sh
cd macos
swift build
```

Outside a built app, the window needs `FILMSCAN_SERVICE`, the path of the
service executable:

```bash
FILMSCAN_SERVICE="$PWD/.build/debug/filmscan-service" swift run FilmScan
```

The window and the service find the project in the folder above `app/`.
`FILMSCAN_PROJECT` names another checkout. Calibration needs
`FILMSCAN_CALIB_PACKS`, a folder of prepared calibration data. A built app
holds one in `Contents/Resources/calibration`.
