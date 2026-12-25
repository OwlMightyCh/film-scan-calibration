#ifndef SCANCORE_EXR_H
#define SCANCORE_EXR_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Values are allocated with malloc: release them with sc_free. Failures return
   a nonzero SC_ERR_ code and set sc_last_error (scancore.h). */

/* capture_metadata of an OpenEXR header, read without the pixels. *out_text is
   NULL when the header carries no such string attribute (SC_OK either way). */
int sc_exr_capture_metadata(const char* path, char** out_text);

/* RGB pixels of a scanline OpenEXR as height x width x 3 float32, and its
   capture_metadata as above. Channels are HALF or FLOAT, compression NONE,
   ZIPS or ZIP. out_metadata may be NULL. */
int sc_exr_read(const char* path, float** out_rgb, int* out_height, int* out_width,
                char** out_metadata);

/* Writes height x width x 3 binary16 bits as a ZIP scanline OpenEXR with the
   header of the roll files (exr_write.hpp). threads < 1 means one worker. */
int sc_exr_write_half(const char* path, const uint16_t* half_rgb, int height, int width,
                      const char* capture_metadata, int threads);

#ifdef __cplusplus
}
#endif

#endif /* SCANCORE_EXR_H */
