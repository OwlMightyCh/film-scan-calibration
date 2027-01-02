#ifndef SCANCORE_CALIBRATE_H
#define SCANCORE_CALIBRATE_H

#include "scancore.h"

#ifdef __cplusplus
extern "C" {
#endif

/* sc_calibrate status for a Python exception raised by the analysis: the
   exception type, a newline and the message are in sc_last_error (for example
   "ValueError\ncannot convert float NaN to integer"). */
#define SC_ERR_CALIB_EXCEPTION 12

/* Complete ColorChecker calibration result for both routes (C-41 and ECN-2),
   reproducing colorchecker_calibration.analysis_main's report.json
   computation fields, printed lines and exit code. request_json is an object
   with the analysis_main arguments with their defaults (roll_dir, chart,
   stock, sensor, paper, corners, window, exclude, light, exposure,
   grey_lift, gamma, gain, no_locus, crosstalk, out, no_roll_pass, jobs,
   no_batch_jac, preview_only)
   plus pack (the calibration pack root), project (the engine checkout
   root), base (the folder relative paths resolve against, the job's
   working folder) and jobs_line (the job's "jobs:" report line, said
   after the route option checks). on_progress receives one call per printed
   line in order: k and n with step 1 for a step line and 0 for a counter
   line; step 2 carries a say line in text (the unrendered line itself, after
   the progress lines); step 3 marks the point where chart_check.png is
   written (after extraction and the exclude checks, before the
   Neutral 5 and light checks). on_progress and cancel may be NULL. On
   success *out_json receives an ordered JSON object (release with sc_free)
   with recommended, stages, patches, settings, light, bracket, alternatives,
   flags, compiled_check, exit_code, exposure_central, roll_anchor,
   target_outside, extra fields, windows, orientation, events and lines.
   Returns SC_ERR_CALIB_CANCELLED on cancel, SC_ERR_CALIB_VERDICT for an
   engine verdict (the SystemExit text in sc_last_error) and
   SC_ERR_CALIB_EXCEPTION for a Python exception (type and message in
   sc_last_error). */
int sc_calibrate(const char* request_json,
                 sc_calibrate_progress_fn on_progress, void* progress_context,
                 sc_calibrate_cancel_fn cancel, void* cancel_context,
                 char** out_json);

/* Colour matrix option of the C-41 ColorChecker calibration. request_json is an
   object: setup_pack (a setup pack with its matrix object), model_pack,
   project_root (the engine checkout root), stock, sensor, light, gamma,
   strength (0 to 1), matrix ("own" or "off"), table ("own", "sp3000" or "premier",
   default "own": the key of the setup pack's print table whose cube the
   matrix is fitted for), measured_D (24 rows of three Status M values, null
   for a missing value), usable (24 booleans) and chart (the report's
   chart_file path); optional full (six sliders in OFFD order) skips the
   matrix fit and computes only the strength-dependent values. on_progress
   and cancel may be NULL; this entry reports no progress events. On success
   *out_json receives an ordered JSON object (release with sc_free) equal to
   colour_matrix.result() without generated, or {"unavailable": "<reason>"}
   when the chart or its print table cannot give a colour matrix; with full
   only settings, chart_frame_gain, matrix_used, warnings (the EXPOSURE
   warning when any) and compiled_check. Returns SC_ERR_CALIB_CANCELLED on
   cancel, SC_ERR_CALIB_VERDICT for a calibration verdict (the "ABORT: ..."
   text is in sc_last_error), SC_ERR_INVALID for an invalid argument and
   SC_ERR_CALIB_EXCEPTION for a Python exception (type and message in
   sc_last_error). */
int scancore_colour_matrix(const char* request_json,
                           sc_calibrate_progress_fn on_progress, void* progress_context,
                           sc_calibrate_cancel_fn cancel, void* cancel_context,
                           char** out_json);

/* Preview render for height x width float32 linear RGB pixels (interleaved).
   request_json carries route ("c41" or "ecn2"), stock, camera (or sensor),
   paper, values (control values object), basis ("off" or "stock"), exposure
   (ECN-2 Printer Lights Exposure in stops) and grey_lift (ECN-2 Grey Lift
   identifier, such as "GL_ACES2"), both optional or null for the node's
   default, master (an object {gamma, gain} for C-41), locus, before
   (boolean; or phase "before"/"after"), crosstalk (ECN-2), project and pack.
   out_rgb8 receives height x width x 3 bytes, the 8-bit RGB that the route's
   render_before/render_after returns. */
int sc_calibrate_render(const char* request_json,
                        const float* pixels, int height, int width,
                        unsigned char* out_rgb8);

#ifdef __cplusplus
}
#endif

#endif /* SCANCORE_CALIBRATE_H */
