/*
 * Per-architecture BLAKE3 settings, included after config.h.
 *
 * The vendored x86 SIMD backends are x86-64 assembly only, so 32-bit x86
 * (including the i386 slice of a universal build) uses portable C.
 */
#if defined(__i386__)
#ifndef BLAKE3_NO_SSE2
#define BLAKE3_NO_SSE2 1
#endif
#ifndef BLAKE3_NO_SSE41
#define BLAKE3_NO_SSE41 1
#endif
#ifndef BLAKE3_NO_AVX2
#define BLAKE3_NO_AVX2 1
#endif
#ifndef BLAKE3_NO_AVX512
#define BLAKE3_NO_AVX512 1
#endif
#endif
