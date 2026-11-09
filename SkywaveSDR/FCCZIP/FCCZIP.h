#ifndef SKYWAVE_FCC_ZIP_H
#define SKYWAVE_FCC_ZIP_H

#include <stddef.h>
#include <stdint.h>

typedef struct SKFCCZip SKFCCZip;
typedef struct {
    const uint8_t *bytes;
    int32_t length;
} SKFCCField;

typedef int32_t (*SKFCCRcv)(void *context, const SKFCCField *fields, int32_t count);

SKFCCZip *sk_fcc_zip_open(const char *path);
void sk_fcc_zip_close(SKFCCZip *zip);

// 0: success; 1: required file missing; 2: invalid data or stream interrupted.
int32_t sk_fcc_zip_rows(SKFCCZip *zip, const char *name, int32_t columns,
                       SKFCCRcv receive, void *context);

#endif
