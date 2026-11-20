#include "FCCZIP.h"
#include "miniz.h"

#include <stdlib.h>
#include <string.h>

enum { max_columns = 44, max_line = 64 * 1024 };
struct SKFCCZip { mz_zip_archive archive; };

typedef struct {
    uint8_t line[max_line];
    size_t length;
    int32_t columns;
    SKFCCRcv receive;
    void *context;
} RowReader;

SKFCCZip *sk_fcc_zip_open(const char *path) {
    SKFCCZip *zip = calloc(1, sizeof(*zip));
    if (zip && !mz_zip_reader_init_file(&zip->archive, path, 0)) {
        free(zip);
        zip = NULL;
    }
    return zip;
}

void sk_fcc_zip_close(SKFCCZip *zip) {
    if (zip) {
        mz_zip_reader_end(&zip->archive);
        free(zip);
    }
}

void *sk_fcc_zip_extract(SKFCCZip *zip, const char *name, size_t maximum, size_t *length) {
    if (!zip || !name || !length) return NULL;
    *length = 0;
    int index = mz_zip_reader_locate_file(&zip->archive, name, NULL, 0);
    mz_zip_archive_file_stat stat;
    if (index < 0 || !mz_zip_reader_file_stat(&zip->archive, (mz_uint)index, &stat) ||
        stat.m_uncomp_size == 0 || stat.m_uncomp_size > maximum) return NULL;
    return mz_zip_reader_extract_to_heap(&zip->archive, (mz_uint)index, length, 0);
}

void sk_fcc_zip_free(void *bytes) { mz_free(bytes); }

static int send_line(RowReader *reader, const uint8_t *start, size_t length) {
    if (length && start[length - 1] == '\r') length--;
    SKFCCField fields[max_columns];
    const uint8_t *end = start + length;
    int32_t count = 0;
    while (count < reader->columns) {
        const uint8_t *separator = memchr(start, '|', (size_t)(end - start));
        fields[count].bytes = start;
        fields[count].length = (int32_t)((separator ? separator : end) - start);
        count++;
        if (!separator) break;
        start = separator + 1;
    }
    return reader->receive(reader->context, fields, count);
}

static size_t read_chunk(void *context, mz_uint64 offset, const void *bytes, size_t length) {
    (void)offset;
    RowReader *reader = context;
    const uint8_t *cursor = bytes;
    const uint8_t *end = cursor + length;
    while (cursor < end) {
        const uint8_t *newline = memchr(cursor, '\n', (size_t)(end - cursor));
        size_t segment = (size_t)((newline ? newline : end) - cursor);
        if (reader->length || !newline) {
            if (segment > max_line - reader->length) return 0;
            memcpy(reader->line + reader->length, cursor, segment);
            reader->length += segment;
            if (newline) {
                if (!send_line(reader, reader->line, reader->length)) return 0;
                reader->length = 0;
            }
        } else {
            if (segment > max_line || !send_line(reader, cursor, segment)) return 0;
        }
        if (!newline) break;
        cursor = newline + 1;
    }
    return length;
}

int32_t sk_fcc_zip_rows(SKFCCZip *zip, const char *name, int32_t columns,
                       SKFCCRcv receive, void *context) {
    if (columns < 1 || columns > max_columns) return 2;
    int index = mz_zip_reader_locate_file(&zip->archive, name, NULL, 0);
    if (index < 0) return 1;
    mz_zip_archive_file_stat stat;
    if (!mz_zip_reader_file_stat(&zip->archive, (mz_uint)index, &stat) ||
        stat.m_uncomp_size > UINT64_C(2147483648)) return 2;
    RowReader reader = { .columns = columns, .receive = receive, .context = context };
    if (!mz_zip_reader_extract_to_callback(&zip->archive, (mz_uint)index, read_chunk, &reader, 0)) return 2;
    if (reader.length && !send_line(&reader, reader.line, reader.length)) return 2;
    return 0;
}
