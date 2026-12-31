#ifndef SCANCORE_IMAGING_H
#define SCANCORE_IMAGING_H

#include <stdint.h>

#include "scancore.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Display previews, crops, Pillow LANCZOS resampling and chart-check geometry
   for the Swift service. Status
   codes, sc_last_error and sc_free as in scancore.h. Pixel buffers are
   allocated with malloc and released with sc_free. */

/* Reversal preview (reversal != 0) and
   negative preview on height x width x 3 float32 RGB pixels, sampling
   every step-th row and column. Writes the sampled height x width x 3 uint8
   RGB buffer. For negative frames lo and hi receive the three density limits
   (*out_has_limits is 1); for reversal frames *out_has_limits is 0 and lo/hi
   are left untouched and may be NULL. */
int sc_imaging_preview(const float* rgb, int height, int width, int step, int reversal,
                       uint8_t** out_rgb, int* out_height, int* out_width,
                       double lo[3], double hi[3], int* out_has_limits);

/* Density limits on height x width x channels float64
   densities (channels >= 3; only the first three are used). */
int sc_imaging_density_limits(const double* dens, int height, int width, int channels,
                              double lo[3], double hi[3]);

/* Density preview on height x width x channels
   float64 densities (channels >= 3). Writes height x width x 3 uint8 RGB. */
int sc_imaging_density_preview(const double* dens, int height, int width, int channels,
                               const double lo[3], const double hi[3],
                               uint8_t** out_rgb);

/* Decode EXR `path` to the height x width x 3 float32 RGB
   frame for the chart Grid (malloc, release with sc_free), and its preview
   with step = max(1, ceil(width / 1600)). reversal != 0 selects the reversal
   preview (no density limits); otherwise the negative preview and its limits
   (*out_has_limits is 1). */
int sc_imaging_decode_chart(const char* path, int reversal,
                            float** out_pixels, int* out_height, int* out_width,
                            uint8_t** out_preview, int* out_preview_height,
                            int* out_preview_width, int* out_step,
                            double lo[3], double hi[3], int* out_has_limits);

/* Decode EXR `path`, clamp the box x0, y0, x1, y1 to the
   frame and returns the rect and its uint8 RGB crop mapped with the preview's
   mapping. reversal != 0 selects the reversal preview; otherwise lo/hi carry
   the preview's density limits (NULL in either recomputes them). */
int sc_imaging_decode_crop(const char* path, int reversal, int x0, int y0, int x1, int y1,
                           const double* lo, const double* hi,
                           uint8_t** out_rgb, int* out_height, int* out_width,
                           int* out_x0, int* out_y0, int* out_x1, int* out_y1);

/* Pillow Image.resize(..., Resampling.LANCZOS) on height x width x channels
   uint8 samples (channels 1 or 3) to out_height x out_width, exact pixels.
   Writes malloc'd out_height x out_width x channels. */
int sc_imaging_resize_lanczos(const uint8_t* src, int height, int width, int channels,
                              int out_height, int out_width, uint8_t** out_rgb);

/* colorchecker_calibration.py write_chart_check geometry: apply_h of the
   chart outline corners over a width x height frame, clamped, and
   step = max(1, ceil((x1 - x0) / 1400)). H is a row-major 3x3 matrix. */
int sc_imaging_chart_check_geometry(const double H[9], int width, int height,
                                    int* out_x0, int* out_y0, int* out_x1, int* out_y1,
                                    int* out_step);

#ifdef __cplusplus
}
#endif

#endif /* SCANCORE_IMAGING_H */
