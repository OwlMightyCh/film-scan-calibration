#ifndef SCANCORE_H
#define SCANCORE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define SC_ABI_VERSION 6

/* Status codes returned by the C entry points. */
enum {
  SC_OK = 0,
  SC_ERR_INVALID = 1,     /* bad argument, recipe or unknown process */
  SC_ERR_IO = 2,          /* file read/write or EXR decode */
  SC_ERR_TABLES = 3,      /* cube or DCTL table load */
  SC_ERR_RENDER = 4,      /* film stage or display conversion */
  SC_ERR_MEMORY = 5,      /* allocation failure */
  SC_ERR_INTERNAL = 6,    /* unexpected exception */
  SC_ERR_UNSUPPORTED = 7, /* input layout or format the native code omits */
  SC_ERR_RANGE = 8,       /* half-float overflow or range refusal */
  SC_ERR_SPACE = 9,       /* density store limit or free-space refusal */
  SC_ERR_CALIB_CANCELLED = 10, /* chart analysis cancelled by callback */
  SC_ERR_CALIB_VERDICT = 11    /* chart analysis verdict ("ABORT: ...") */
};

const char* sc_version(void);
int sc_abi_version(void);

/* Message of the last failed call on the calling thread; "" after a success. */
const char* sc_last_error(void);

void sc_free(void* pointer);

/* ------------------------------------------------------------------ roll */

/* Preflight JSON for a scan folder. flats_json is the JSON form of the
   app's flats argument (null, "last", a list of paths, or an invalid value)
   and may be NULL for null. dmin_frame/dmax_frame <= 0 mean absent (None).
   The JSON carries files, frames, flats, checks and sets; out_json must be
   released with sc_free. */
int sc_roll_check_folder(const char* folder, const char* mode, const char* flats_json,
                         int long_set, int dmin_frame, int dmax_frame, char** out_json);
/* Exposure checks for a preflight JSON and an exif JSON object
   {path: {exposure_s, iso, f_number}}. exif_json NULL means exiftool is
   unavailable and yields the exiftool_missing warning check. Returns a JSON
   array of checks in out_json. */
int sc_roll_check_exposures(const char* preflight_json, const char* exif_json,
                            char** out_json);
/* ----------------------------------------------------------------- short */

typedef struct sc_short_geometry {
  int height;
  int width;
  int planes; /* 4 for a quad stack, 0 for a single-shot mosaic */
  int colours;
  int top_margin;
  int left_margin;
  int crop_left_margin;
  int crop_top_margin;
  int crop_width;
  int crop_height;
  int has_pattern;
  int pattern[4]; /* row-major 2x2 CFA pattern */
  int row_stride_bytes; /* distance between rows of the image buffer in bytes,
                           0 means contiguous (width x planes x 2) */
} sc_short_geometry;

typedef struct sc_short_levels {
  float bl[4];  /* R, G1, G2, B black levels */
  float den[3]; /* R, G, B white-minus-black ranges */
} sc_short_levels;

typedef struct sc_orientation {
  int mirror;
  int turns;
} sc_orientation;

/* Fits the three flat channel models (R, G, B) and returns a JSON array of
   {coeffs, degree}. planes is an array of three height x width float32
   buffers. */
int sc_flat_models(const float* const planes[3], int height, int width, int degree,
                   int subsample, int robust_iters, double clip_sigma, char** out_json);
/* Evaluates one flat model to a height x width float32 gain buffer allocated
   with malloc (release with sc_free). max_gain <= 0 uses 3.0; chunk_rows <= 0
   uses 256. */
int sc_flat_gain(const double* coeffs, int degree, int height, int width, double max_gain,
                 int chunk_rows, float** out_gain);
/* Short triplet merge: request_json carries {"mode": "pixelshift"|"superpixel",
   "rotate_180": bool}. images, geometries and levels hold three captures in
   R, G, B order (uint16 buffers; each geometry's row_stride_bytes is the
   distance between rows in bytes, at least the contiguous row size). A quad
   stack has four contiguous samples per pixel, a Bayer mosaic contiguous
   samples along each row. flat_gains, when not NULL, is height x width x 3
   float32 in the source orientation; anchor_gains is three float32 gains;
   orientation NULL means the default. Returns the oriented half bits
   (height x width x 3 uint16) allocated with malloc. */
int sc_merge_short(const char* request_json, const uint16_t* const* images,
                   const sc_short_geometry* geometries, const sc_short_levels* levels,
                   const float* flat_gains, const float* anchor_gains,
                   const sc_orientation* orientation, uint16_t** out_half,
                   int* out_height, int* out_width);
/* Short triplet merge straight from three raw files (R, G, B). request_json
   is sc_merge_short's request; the captures are decoded with LibRaw (threads
   <= 0 picks the default worker count) and their geometry and levels are
   taken from the raw as rawpy reports them, then sc_merge_short's core runs. */
int sc_merge_short_files(const char* request_json, const char* const* paths,
                         const float* flat_gains, const float* anchor_gains,
                         const char* orientation_json, int threads, uint16_t** out_half,
                         int* out_height, int* out_width);

/* ------------------------------------------------------------------- raw */

/* One unpacked raw file; one handle per thread. */
typedef struct sc_raw sc_raw;
/* Opens and unpacks path with LibRaw (no postprocessing). */
int sc_raw_open(const char* path, sc_raw** out);
/* Same handle without decoding the image data: for sc_raw_thumbnail alone. */
int sc_raw_open_preview(const char* path, sc_raw** out);
void sc_raw_close(sc_raw* raw);
/* rawpy-equivalent fields as JSON: raw_image_visible {height, width, planes,
   row_stride_bytes}, num_colors, raw_pattern, black_level_per_channel,
   white_level, color_desc and sizes (rawpy's ImageSizes fields). */
int sc_raw_info(const sc_raw* raw, char** out_json);
/* First visible sample, valid until sc_raw_close; rows are spaced by
   row_stride_bytes. */
int sc_raw_visible(const sc_raw* raw, const uint16_t** out);
/* Embedded thumbnail (rawpy extract_thumb bytes). format 1 = JPEG,
   2 = BITMAP. Missing and unsupported thumbnails fail with the messages
   "no thumbnail" and "unsupported thumbnail". */
int sc_raw_thumbnail(sc_raw* raw, uint8_t** out, size_t* len, int* format);
/* paths_json is a JSON array of paths or {"paths": [...], "threads": n}.
   Returns {path: {exposure_s, iso, f_number}} with ExifTool -n semantics
   (missing tags and unreadable files null). */
int sc_read_exif(const char* paths_json, char** out_json);
/* Stack raw to float32 H x W x 3 as the engine's make_reader(mode) does;
   threads <= 0 picks the default worker count. Release with sc_free. */
int sc_raw_read_rgb01(const char* path, const char* mode, int threads, float** out,
                      int* height, int* width);

/* ------------------------------------------------------------------ long */

/* merge_long_channel on height x width float32 planes: returns the merged
   plane (malloc, release with sc_free) and the info JSON object. */
int sc_merge_long_channel(const float* short_plane, const float* long_plane, int height,
                          int width, float** out_merged, char** out_info_json);
/* Check results as JSON; errors are reported in the JSON "error" field and
   warnings in "warnings". count carries "frames" (null on error). */
int sc_check_long_count(const char* files_json, char** out_json);
int sc_check_long_tiffs(const char* files_json, char** out_json);
int sc_check_long_exposures(const char* files_json, const char* exif_json,
                            char** out_json);

/* --------------------------------------------------------------- measure */

/* Request JSON: roll_id, optional out_path and film_family (default
   "reversal"), rois {role: roi spec}, and roles plain/dmin/dmax (null, an
   args array, or {"args": [...], "raw": [raw descriptors]}). Returns the
   run_extraction record JSON. */
int sc_measure_run_extraction(const char* request_json, char** out_json);

typedef struct sc_roi_frame sc_roi_frame;
/* Decodes one merged frame (roi.RoiFrame). */
int sc_roi_open(const char* path, sc_roi_frame** out_frame, int* out_height,
                int* out_width);
void sc_roi_close(sc_roi_frame* frame);
/* rgb == 0: grey preview (height x width); otherwise RGB (height x width x 3).
   Pixels are allocated with malloc. */
int sc_roi_preview(const sc_roi_frame* frame, int rgb, uint8_t** out_pixels,
                   int* out_height, int* out_width, int* out_step);
/* box_json is a JSON array of four numbers; returns the RoiFrame.measure
   JSON object. */
int sc_roi_measure(const sc_roi_frame* frame, const char* box_json, char** out_json);
/* planes_json is {"R": [...], "G": [...], "B": [...]} (or three arrays).
   Returns {valid, finite: {...} or null, verdict, colour}. */
int sc_hist_verdict(const char* planes_json, char** out_json);
/* Request JSON: {"args": [...], "box": roi spec, "raw": optional raw
   descriptors}. Returns {"R": [...], "G": [...], "B": [...]}. */
int sc_frame_hist_planes(const char* request_json, char** out_json);
/* JSON array of {index, channel, path}. */
int sc_missing_exposures(const char* frame_args_json, const char* exif_json,
                         char** out_json);
int sc_parse_shutter_input(const char* text, double* out_seconds);

/* ---------------------------------------------------------------- anchor */

/* Anchor gains JSON {dmin_exr_scale, gain, anchor_json, rule} or a nonzero
   code with the Python error text verbatim in sc_last_error. */
int sc_anchor_from_record(const char* record_json, const char* json_name,
                          char** out_json);
/* Applies three float32 gains (NULL for none) and converts to half bits
   (height x width x 3 uint16, malloc). On overflow returns SC_ERR_RANGE with
   the Python error text in sc_last_error and *out_half NULL. */
int sc_anchor_to_half(const float* rgb, int height, int width, const float* gains,
                      uint16_t** out_half);

/* -------------------------------------------------------------- calibrate */

/* Progress callback for sc_analyse_chart: one progress(k, n, text, step)
   call of the analysis; step is 1 for a step line and 0 for a
   counter. */
typedef void (*sc_calibrate_progress_fn)(int k, int n, const char* text, int step,
                                         void* context);
/* Cancel callback: return nonzero to stop the analysis. */
typedef int (*sc_calibrate_cancel_fn)(void* context);

/* C-41 ColorChecker chart analysis on a frame cache or EXR frame path.
   frame_name is the frame's name in progress text and messages. corners holds
   eight doubles: x, y pixel centres of patches 1, 6, 19 and 24. exclude holds
   exclude_count 1-based patch numbers (NULL when zero). setup_dir and
   model_dir are pack folders; engine_root is the checkout root. threads <= 0
   uses the ScanCore worker count. on_progress and cancel may be NULL. On
   success *out_json receives the result JSON (release with sc_free):
   recommended, flags, stages, compiled_check, exit_code and
   exposure_central. Returns SC_ERR_CALIB_CANCELLED when cancelled and
   SC_ERR_CALIB_VERDICT for an analysis verdict (the "ABORT: ..." text is in
   sc_last_error). */
int sc_analyse_chart(const char* frame_path, const char* frame_name,
                     const double* corners, double window,
                     const int* exclude, int exclude_count,
                     const char* setup_dir, const char* model_dir,
                     const char* engine_root, int threads,
                     sc_calibrate_progress_fn on_progress, void* progress_context,
                     sc_calibrate_cancel_fn cancel, void* cancel_context,
                     char** out_json);

typedef struct sc_chart_grid sc_chart_grid;
/* Default grid corners for a width x height frame: out_corners receives
   eight doubles (x, y of patches 1, 6, 19 and 24 in that order). */
int sc_chart_grid_default_corners(int width, int height, double* out_corners);
/* Grid handle from a frame cache or EXR frame path, eight corner doubles
   (patches 1, 6, 19, 24) and the window fraction. */
int sc_chart_grid_open(const char* frame_path, const double* corners, double window,
                       sc_chart_grid** out_grid);
/* Grid handle from height x width x 3 float32 RGB pixels. */
int sc_chart_grid_from_pixels(const float* rgb, int height, int width,
                              const double* corners, double window,
                              sc_chart_grid** out_grid);
void sc_chart_grid_close(sc_chart_grid* grid);
/* Sets the corners (eight doubles, as above) and updates the grid. */
int sc_chart_grid_set_corners(sc_chart_grid* grid, const double* corners);
int sc_chart_grid_rotate(sc_chart_grid* grid);
int sc_chart_grid_flip(sc_chart_grid* grid);
/* JSON state object: corners, windows, inside, status, blocker (null when
   none), degenerate and grey_ok. Release with sc_free. */
int sc_chart_grid_state(const sc_chart_grid* grid, char** out_json);

#ifdef __cplusplus
}
#endif

#endif /* SCANCORE_H */
