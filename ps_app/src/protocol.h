#ifndef ANTBASE_PROTOCOL_H
#define ANTBASE_PROTOCOL_H

#include <stddef.h>
#include <stdint.h>

enum {
    HEADER_SIZE = 36,
    IMAGE_METADATA_SIZE = 16,
    MAX_DIMENSION = 2048,
    MAX_PAYLOAD = MAX_DIMENSION * MAX_DIMENSION + IMAGE_METADATA_SIZE
};

enum message_type {
    HELLO = 1, HELLO_REPLY, GET_STATUS, STATUS, CAPTURE, ACK,
    LEFT, RIGHT, DONE, PING, PONG, REAL_CAPTURE, ERROR = 255
};

struct request {
    uint8_t type;
    uint32_t id;
};

int decode_request(const uint8_t header[HEADER_SIZE], struct request *request);
void encode_response(uint8_t header[HEADER_SIZE], uint8_t type,
                     uint32_t request_id, uint64_t capture_id, uint64_t timestamp,
                     const void *payload, uint32_t length);
void encode_image_metadata(uint8_t *payload, uint16_t width, uint16_t height, uint8_t side);

#endif
