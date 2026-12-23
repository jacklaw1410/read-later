#pragma once

#include <stddef.h>

int pack_gunzip(const char *srcPath, const char *dstPath, char *err, size_t errLen);

int pack_gzip(const char *srcPath, const char *dstPath, char *err, size_t errLen);
