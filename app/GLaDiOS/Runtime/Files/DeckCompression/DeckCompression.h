// SPDX-License-Identifier: GPL-3.0-only
#ifndef IDECK_COMPRESSION_H
#define IDECK_COMPRESSION_H
#include <stdint.h>
#include <sys/types.h>
#include <zlib.h>

// Only the reader API of the SDK's libarchive. The iOS SDK exports the
// symbols but omits archive.h. No archive-supplied name is opened by C.
struct archive;
struct archive_entry;
struct archive *archive_read_new(void);
int archive_read_support_filter_none(struct archive *);
int archive_read_support_format_zip_seekable(struct archive *);
int archive_read_support_format_7zip(struct archive *);
int archive_read_open_fd(struct archive *, int, size_t);
int archive_read_next_header(struct archive *, struct archive_entry **);
ssize_t archive_read_data(struct archive *, void *, size_t);
int archive_read_free(struct archive *);
int archive_read_close(struct archive *);
const char *archive_entry_pathname_utf8(struct archive_entry *);
const char *archive_entry_pathname(struct archive_entry *);
const char *archive_entry_hardlink(struct archive_entry *);
const char *archive_entry_symlink(struct archive_entry *);
int archive_entry_is_encrypted(struct archive_entry *);
mode_t archive_entry_filetype(struct archive_entry *);
int archive_entry_size_is_set(struct archive_entry *);
int64_t archive_entry_size(struct archive_entry *);

// liblzma's 64-bit stream ABI. iPhoneOS ships the library without the
// development header. xdelta3 uses three independent, sync-flushed XZ streams.
typedef struct {
    const uint8_t *next_in;
    size_t avail_in;
    uint64_t total_in;
    uint8_t *next_out;
    size_t avail_out;
    uint64_t total_out;
    void *allocator, *internal, *reserved_ptr[4];
    uint64_t reserved_int[2];
    size_t reserved_size[2];
    int reserved_enum[2];
} ideck_xz_stream;
extern int lzma_stream_decoder(ideck_xz_stream *, uint64_t, uint32_t);
extern int lzma_code(ideck_xz_stream *, int);
extern void lzma_end(ideck_xz_stream *);

static inline int ideck_delta_section(ideck_xz_stream *stream, const uint8_t *source,
                                      size_t count, uint8_t *out, size_t length) {
    if (!stream->internal && lzma_stream_decoder(stream, 64ull << 20, 0)) return 0;
    stream->next_in = source;
    stream->avail_in = count;
    stream->next_out = out;
    stream->avail_out = length;
    while (stream->avail_out) {
        size_t input = stream->avail_in, output = stream->avail_out;
        int status = lzma_code(stream, 0); // LZMA_RUN
        if (status == 1) break;
        if (status != 0 || (input == stream->avail_in && output == stream->avail_out)) return 0;
    }
    stream->next_in = NULL;
    stream->next_out = NULL;
    return !stream->avail_in && !stream->avail_out;
}

static inline uint32_t ideck_delta_adler(const uint8_t *data, uint32_t size) {
    return (uint32_t)adler32(1, data, size);
}
#endif
