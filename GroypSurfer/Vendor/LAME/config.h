/* config.h for LAME 3.100 as built inside Groyp Surfer (macOS, clang, arm64 and x86_64).
 * Hand-written in place of the one `configure` makes. Only the encoder is built:
 * no decoder (mpglib), no frontend, no assembly or SSE paths. */
#ifndef LAME_CONFIG_H
#define LAME_CONFIG_H

#define STDC_HEADERS 1
#define HAVE_ERRNO_H 1
#define HAVE_FCNTL_H 1
#define HAVE_INTTYPES_H 1
#define HAVE_LIMITS_H 1
#define HAVE_STDINT_H 1
#define HAVE_STDLIB_H 1
#define HAVE_STRING_H 1
#define HAVE_STRCHR 1
#define HAVE_MEMCPY 1
#define HAVE_UNISTD_H 1
#define PROTOTYPES 1
#define __PROTOTYPES 1

#define LAME_LIBRARY_BUILD 1
#define USE_FAST_LOG 1
#define TAKEHIRO_IEEE754_HACK 1

#ifndef NDEBUG
#define NDEBUG 1
#endif

#define PACKAGE "lame"
#define VERSION "3.100"

typedef float ieee754_float32_t;
typedef double ieee754_float64_t;
typedef long double ieee854_float80_t;

#endif
