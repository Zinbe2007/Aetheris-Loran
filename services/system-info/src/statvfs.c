#define _GNU_SOURCE
#include "statvfs.h"
#include <sys/statvfs.h>

int aetheris_statvfs(const char *path, aetheris_statvfs_result *result)
{
    struct statvfs value;
    if (statvfs(path, &value) != 0) {
        return -1;
    }
    result->total_blocks = value.f_blocks;
    result->available_blocks = value.f_bavail;
    result->block_size = value.f_bsize;
    return 0;
}
