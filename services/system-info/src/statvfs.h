#ifndef AETHERIS_STATVFS_H
#define AETHERIS_STATVFS_H

#include <stdint.h>

/* Explicit ABI: never expose libc's version-dependent struct statvfs layout. */
typedef struct {
    uint64_t total_blocks;
    uint64_t available_blocks;
    uint64_t block_size;
} aetheris_statvfs_result;

#endif
