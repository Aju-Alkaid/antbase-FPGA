#include "protocol.h"

#include <string.h>

static uint32_t read_u32(const uint8_t *bytes)
{
    return ((uint32_t)bytes[0] << 24) | ((uint32_t)bytes[1] << 16) |
           ((uint32_t)bytes[2] << 8) | bytes[3];
}

static void write_u16(uint8_t *bytes, uint16_t value)
{
    bytes[0] = (uint8_t)(value >> 8);
    bytes[1] = (uint8_t)value;
}

static void write_u32(uint8_t *bytes, uint32_t value)
{
    write_u16(bytes, (uint16_t)(value >> 16));
    write_u16(bytes + 2, (uint16_t)value);
}

static void write_u64(uint8_t *bytes, uint64_t value)
{
    write_u32(bytes, (uint32_t)(value >> 32));
    write_u32(bytes + 4, (uint32_t)value);
}

static uint32_t crc32(const uint8_t *bytes, size_t length)
{
    static const uint32_t table[] = {
        0x00000000, 0x1db71064, 0x3b6e20c8, 0x26d930ac,
        0x76dc4190, 0x6b6b51f4, 0x4db26158, 0x5005713c,
        0xedb88320, 0xf00f9344, 0xd6d6a3e8, 0xcb61b38c,
        0x9b64c2b0, 0x86d3d2d4, 0xa00ae278, 0xbdbdf21c
    };
    uint32_t crc = UINT32_MAX;
    while (length != 0) {
        crc ^= *bytes++;
        crc = (crc >> 4) ^ table[crc & 15];
        crc = (crc >> 4) ^ table[crc & 15];
        --length;
    }
    return ~crc;
}

int decode_request(const uint8_t header[HEADER_SIZE], struct request *request)
{
    static const uint8_t empty_fields[24] = {0};
    if (memcmp(header, "ANTB", 4) != 0 || header[4] != 1 ||
        header[6] != 0 || header[7] != 0 ||
        memcmp(header + 12, empty_fields, sizeof(empty_fields)) != 0) {
        return -1;
    }
    request->id = read_u32(header + 8);
    request->type = header[5];
    return request->id == 0 ? -1 : 0;
}

void encode_response(uint8_t header[HEADER_SIZE], uint8_t type,
                     uint32_t request_id, uint64_t capture_id, uint64_t timestamp,
                     const void *payload, uint32_t length)
{
    memcpy(header, "ANTB", 4);
    header[4] = 1;
    header[5] = type;
    write_u16(header + 6, 1);
    write_u32(header + 8, request_id);
    write_u32(header + 12, length);
    write_u64(header + 16, capture_id);
    write_u64(header + 24, timestamp);
    write_u32(header + 32, crc32(payload, length));
}

void encode_image_metadata(uint8_t *payload, uint16_t width, uint16_t height, uint8_t side)
{
    write_u16(payload, width);
    write_u16(payload + 2, height);
    write_u32(payload + 4, width);
    payload[8] = 1;
    payload[9] = side;
    write_u16(payload + 10, 0);
    write_u32(payload + 12, (uint32_t)width * height);
}
