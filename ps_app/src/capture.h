#ifndef ANTBASE_CAPTURE_H
#define ANTBASE_CAPTURE_H

#include <stdint.h>

enum capture_result {
    CAPTURE_OK,
    CAPTURE_TIMEOUT,
    CAPTURE_SHORT_FRAME,
    CAPTURE_INCOMPLETE,
    CAPTURE_FAILED
};

struct capture_source {
    uint16_t width;
    uint16_t height;
    const char *replay_paths[2];
};

int64_t monotonic_ns(void);
enum capture_result capture_pair(const struct capture_source *source, uint64_t capture_id,
                                 int64_t deadline, uint8_t *pixels[2]);

#endif
