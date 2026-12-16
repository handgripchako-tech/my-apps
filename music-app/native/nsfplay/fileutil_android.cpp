// NSFPlay の fileutil.cpp の代わり。ファイルはメモリから読み込むので、iconv は使わない
#include "xgm/fileutil.h"
FILE *fopen_utf8(const char *filename, const char *mode) { return fopen(filename, mode); }
int mbs_to_utf8(char *, size_t, const char *, const char *, size_t) { return -1; }
