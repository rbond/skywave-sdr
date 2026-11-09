#ifndef SKYWAVE_HD_BRIDGE_H
#define SKYWAVE_HD_BRIDGE_H
#include <stdint.h>
typedef struct skywave_hd skywave_hd;
// Strings and samples are valid only during the callback. Audio count includes both channels.
typedef void (*skywave_hd_callback)(void *, int, unsigned int, const char *, const char *, const int16_t *, unsigned int, float, float, unsigned int);
skywave_hd *skywave_hd_open(const char *library, skywave_hd_callback callback, void *opaque, char *error, unsigned int error_capacity);
typedef struct {
    int type, sequence, part1, part2;
    double timestamp;
    float north, west, south, east;
    const char *name;
    const uint8_t *data;
    unsigned int size;
} skywave_hd_image;
typedef void (*skywave_hd_image_callback)(void *,const skywave_hd_image *);
void skywave_hd_set_image_callback(skywave_hd *,skywave_hd_image_callback);
int skywave_hd_feed(skywave_hd *receiver, const uint8_t *bytes, unsigned int length);
void skywave_hd_close(skywave_hd *receiver);
#endif
