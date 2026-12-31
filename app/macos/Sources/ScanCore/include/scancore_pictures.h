#ifndef SCANCORE_PICTURES_H
#define SCANCORE_PICTURES_H

/* Frame pictures for the Swift service: raw files to display pixels.
   Status codes, sc_last_error and sc_free as in scancore.h. */
#include "scancore.h"

#ifdef __cplusplus
extern "C" {
#endif

/* true(): three capture paths (R, G, B), mode "pixelshift"
   or "superpixel", max_side <= 0 for none. Decodes the captures, thins each
   to its sampled channel, stacks the channels, applies the display encoding
   and mirrors horizontally. Writes height x width x 3 uint8 RGB to *out_pixels
   (malloc, release with sc_free); *out_full_w and *out_full_h receive the
   frame size before thinning. threads <= 1 decodes the captures one at a
   time; larger values decode up to min(threads, 3) captures concurrently.
   Errors carry Python's exception text. */
int sc_picture_true(const char* const paths[3], const char* mode, int max_side,
                    int threads, uint8_t** out_pixels, int* out_h, int* out_w,
                    int* out_full_w, int* out_full_h);

/* Count float32 sRGB values to linear
   float32 values (malloc, release with sc_free). */
int sc_picture_srgb_to_linear(const float* values, size_t count, float** out);

/* Display followed by the horizontal mirror the picture
   functions return: height x width x 3 linear float32 to uint8 RGB
   (malloc, release with sc_free). */
int sc_picture_display(const float* rgb, int height, int width,
                       uint8_t** out_pixels);

/* JPEG preview reduction: height x width x 3 uint8 RGB
   decoded from the embedded JPEG through PIL's draft("RGB",
   (max_side, max_side)) and thumbnail((max_side, max_side), BILINEAR) size and
   average rules. max_side <= 0: no draft and no thumbnail. Writes the reduced
   RGB buffer (malloc, release with sc_free) and its size. */
int sc_picture_quick_resize(const uint8_t* rgb, int height, int width,
                            int max_side, uint8_t** out_rgb, int* out_h,
                            int* out_w);

/* Quick channel: take channel (0, 1 or 2) of `pixels`
   interleaved RGB uint8 pixels, divide by 255 in float32 and apply
   srgb_to_linear; writes each linear value to dst[i * dst_stride]. */
int sc_picture_quick_channel(const uint8_t* rgb, size_t pixels, int channel,
                             float* dst, int dst_stride);

/* Pack decoded image samples into height x width x 3 uint8 RGB: src has
   src_bpp bytes per pixel in src_stride-byte rows; the RGB bytes start at
   channel_offset. gray != 0 replicates that byte to R, G and B. Writes a
   malloc'd buffer (release with sc_free). */
int sc_picture_pack_rgb(const uint8_t* src, int height, int width, int src_stride,
                        int src_bpp, int channel_offset, int gray,
                        uint8_t** out_rgb);

#ifdef __cplusplus
}
#endif

#endif /* SCANCORE_PICTURES_H */
