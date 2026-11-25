#define _POSIX_C_SOURCE 200809L

#include "capture.h"

#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

enum { PGM_HEADER_LIMIT = 4096 };

int64_t monotonic_ns(void)
{
    struct timespec now;
    if (clock_gettime(CLOCK_MONOTONIC, &now) < 0) {
        return -1;
    }
    return (int64_t)now.tv_sec * INT64_C(1000000000) + now.tv_nsec;
}

static enum capture_result check_deadline(int64_t deadline)
{
    int64_t now = monotonic_ns();
    if (now < 0) return CAPTURE_FAILED;
    return now >= deadline ? CAPTURE_TIMEOUT : CAPTURE_OK;
}

static int header_byte(FILE *file, size_t *remaining)
{
    if (*remaining == 0) return EOF;
    --*remaining;
    return fgetc(file);
}

static int read_token(FILE *file, size_t *remaining, char *token, size_t capacity)
{
    int byte = header_byte(file, remaining);
    while (isspace(byte) || byte == '#') {
        if (byte == '#') {
            do {
                byte = header_byte(file, remaining);
            } while (byte != EOF && byte != '\r' && byte != '\n');
        }
        byte = header_byte(file, remaining);
    }

    size_t length = 0;
    while (byte != EOF && !isspace(byte)) {
        if (byte == '\0' || length == capacity - 1) return -1;
        token[length++] = (char)byte;
        byte = header_byte(file, remaining);
    }
    token[length] = '\0';
    return length == 0 || byte == EOF ? -1 : 0;
}

static int read_dimension(FILE *file, size_t *remaining, unsigned expected)
{
    char token[12];
    if (read_token(file, remaining, token, sizeof(token)) < 0 ||
        token[strspn(token, "0123456789")] != '\0') {
        return -1;
    }
    errno = 0;
    unsigned long value = strtoul(token, NULL, 10);
    return errno == 0 && value == expected ? 0 : -1;
}

static enum capture_result read_pgm(FILE *file, const struct capture_source *source,
                                    uint8_t *pixels)
{
    size_t remaining = PGM_HEADER_LIMIT;
    char magic[3];
    if (read_token(file, &remaining, magic, sizeof(magic)) < 0 || strcmp(magic, "P5") != 0 ||
        read_dimension(file, &remaining, source->width) < 0 ||
        read_dimension(file, &remaining, source->height) < 0 ||
        read_dimension(file, &remaining, 255) < 0) {
        return ferror(file) ? CAPTURE_FAILED : CAPTURE_INCOMPLETE;
    }
    size_t length = (size_t)source->width * source->height;
    if (fread(pixels, 1, length, file) != length) {
        return ferror(file) ? CAPTURE_FAILED : CAPTURE_SHORT_FRAME;
    }
    if (fgetc(file) != EOF) return CAPTURE_INCOMPLETE;
    return ferror(file) ? CAPTURE_FAILED : CAPTURE_OK;
}

static enum capture_result replay_image(const struct capture_source *source, unsigned side,
                                        uint8_t *pixels)
{
    int fd = open(source->replay_paths[side], O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) return errno == ENOENT ? CAPTURE_INCOMPLETE : CAPTURE_FAILED;
    struct stat status;
    if (fstat(fd, &status) < 0 || !S_ISREG(status.st_mode)) {
        close(fd);
        return CAPTURE_FAILED;
    }
    FILE *file = fdopen(fd, "rb");
    if (!file) {
        close(fd);
        return CAPTURE_FAILED;
    }
    enum capture_result result = read_pgm(file, source, pixels);
    if (fclose(file) < 0 && result == CAPTURE_OK) return CAPTURE_FAILED;
    return result;
}

static void generate_image(const struct capture_source *source, uint64_t capture_id,
                           unsigned side, uint8_t *pixels)
{
    for (unsigned row = 0; row < source->height; ++row) {
        unsigned base = 3 * row + (uint8_t)capture_id + 37 * side;
        for (unsigned column = 0; column < source->width; ++column) {
            *pixels++ = (uint8_t)(base + column);
        }
    }
}

enum capture_result capture_pair(const struct capture_source *source, uint64_t capture_id,
                                 int64_t deadline, uint8_t *pixels[2])
{
    for (unsigned side = 0; side < 2; ++side) {
        enum capture_result result = check_deadline(deadline);
        if (result != CAPTURE_OK) return result;
        if (source->replay_paths[side]) {
            result = replay_image(source, side, pixels[side]);
            if (result != CAPTURE_OK) return result;
        } else {
            generate_image(source, capture_id, side, pixels[side]);
        }
    }
    return check_deadline(deadline);
}
