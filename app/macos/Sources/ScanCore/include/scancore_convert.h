#ifndef SCANCORE_CONVERT_H
#define SCANCORE_CONVERT_H

/* Frame merges for the Swift service.
   Status codes, sc_last_error and sc_free as in scancore.h. */
#include "scancore.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Cancel callback polled between captures and channels; return nonzero to
   stop. A cancelled call returns SC_ERR_CALIB_CANCELLED (the shared cancel
   status; the message is "cancelled"). */
typedef int (*sc_convert_cancel_fn)(void* context);

/* Path of the loaded ScanCore library file (verification of the converter
   identity). Empty string when the path is unavailable. */
const char* sc_convert_library_path(void);

/* Process-wide switch: 1 (default) makes TIFF files scan captures in folder
   checks, grouping and fingerprints; 0 hides them. The native service sets
   it to 0 at start unless FILMSCAN_TEST_TIFF=1. */
extern int sc_tiff_captures_enabled;

/* Cheap check that path can be decoded by this LibRaw build: opens and
   identifies it without unpacking. Writes *out_status: 0 supported, 1 this
   raw file's compression is not supported (lossy DNG without a JPEG library,
   unknown compression, Foveon or a decoder LibRaw marks unsupported), 2 this
   file cannot be read as a camera raw (damaged or not a raw). Returns SC_OK
   when *out_status was written. */
int sc_convert_raw_support(const char* path, int* out_status);

/* Reads the three flat captures (R, G, B paths in that order) with mode
   ("pixelshift" or "superpixel"), fits the model of channel idx of flat idx
   and returns a JSON array of {coeffs, degree} like sc_flat_models. count is
   the number of flat paths; anything other than 3 is refused with the
   engine's message. cancel may be NULL. */
int sc_convert_flat_models(const char* const* flat_paths, int count,
                           const char* mode, sc_convert_cancel_fn cancel,
                           void* cancel_context, char** out_json);

/* Evaluates the three flat models in models_json (sc_flat_models format)
   into an interleaved height x width x 3 float32 gain buffer allocated with
   malloc (release with sc_free). */
int sc_convert_flat_gains(const char* models_json, int height, int width,
                          float** out_rgb);

/* Merged (height, width) of one raw capture before orientation: the visible
   size for pixelshift, the cropped even size halved for superpixel. */
int sc_convert_merged_shape(const char* path, const char* mode, int* out_height,
                            int* out_width);

/* Checks each capture path in order by decoding it with mode; on the first
   failure writes the engine's "Failed to read ..." message into out_message
   and returns SC_OK. When every path decodes, *out_message is NULL. */
int sc_convert_first_read_error(const char* const* paths, int count,
                                const char* mode, char** out_message);

/* Dimensions of a merged frame path: frame cache header dimensions for
   ".frame", decoded image dimensions otherwise (EXR/TIFF). */
int sc_convert_frame_dimensions(const char* path, int* out_height, int* out_width);

/* Long-set frame: paths hold six captures in the order normal R, G, B then
   long R, G, B. Each channel is read from its normal and long capture,
   merged with sc_merge_long_channel, multiplied by the flat model gain
   (flat_models_json may be NULL), multiplied by anchor_gains (three float32
   gains R, G, B, may be NULL), flipped horizontally, rotated 180 degrees when
   rotate_180 is nonzero, turned by orientation (NULL means the default), and
   converted to half float bits. label is the frame label used in a half
   float overflow message. Returns the oriented half bits allocated with
   malloc (height x width x 3 uint16, release with sc_free), the oriented
   dimensions and a JSON array of the three merge info objects (R, G, B) in
   out_info_json (release with sc_free). cancel may be NULL. */
int sc_convert_long_frame(const char* const* paths, const char* mode,
                          const char* flat_models_json, const float* anchor_gains,
                          const sc_orientation* orientation, int rotate_180,
                          const char* label, sc_convert_cancel_fn cancel,
                          void* cancel_context, uint16_t** out_half,
                          int* out_height, int* out_width, char** out_info_json);

#ifdef __cplusplus
}
#endif

#endif /* SCANCORE_CONVERT_H */
