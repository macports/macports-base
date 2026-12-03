/*
 * Build the vendored x86-64 assembly only for x86-64. On every other
 * architecture this file assembles to nothing, so it can be included in
 * universal builds.
 */
#if defined(__x86_64__)
#include "../src/blake3_avx512_x86-64_unix.S"
#endif
