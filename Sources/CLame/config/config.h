/* Hand-written config.h for LAME 3.100 built as a SwiftPM C target (CLame) on Apple platforms
 * (arm64, x86_64). Sources copied unmodified from lame-3.100.tar.gz
 * (SHA-256 ddfe36cab873794038ae2c1210557ad34857a4b6bdc515785d1da9e175b1da1e, the tarball
 * scripts/build-ffmpeg.sh verifies), minus the decoder (mpglib) and the x86 assembly/SSE helpers.
 * LAME is LGPL: see COPYING and LICENSE next to this folder. */
#ifndef LAME_CONFIG_H
#define LAME_CONFIG_H

#define STDC_HEADERS 1
#define HAVE_ERRNO_H 1
#define HAVE_FCNTL_H 1
#define HAVE_INTTYPES_H 1
#define HAVE_STDINT_H 1
#define HAVE_LIMITS_H 1
#define HAVE_STDLIB_H 1
#define HAVE_STRING_H 1
#define HAVE_STRINGS_H 1
#define HAVE_SYS_STAT_H 1
#define HAVE_SYS_TYPES_H 1
#define HAVE_UNISTD_H 1
#define HAVE_MEMORY_H 1

#define HAVE_INT8_T 1
#define HAVE_INT16_T 1
#define HAVE_INT32_T 1
#define HAVE_INT64_T 1
#define HAVE_UINT8_T 1
#define HAVE_UINT16_T 1
#define HAVE_UINT32_T 1
#define HAVE_UINT64_T 1
#define A_INT32_T int32_t
#define A_INT64_T int64_t
#define A_UINT32_T uint32_t
#define A_UINT64_T uint64_t

typedef float ieee754_float32_t;
typedef double ieee754_float64_t;

#define TAKEHIRO_IEEE754_HACK 1
#define USE_FAST_LOG 1
#define LAME_LIBRARY_BUILD 1
#define NOANALYSIS 1

#define PACKAGE "lame"
#define PACKAGE_NAME "lame"
#define PACKAGE_VERSION "3.100"
#define VERSION "3.100"

#endif
