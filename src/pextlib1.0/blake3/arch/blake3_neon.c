/*
 * Build the vendored NEON backend only for AArch64. On every other
 * architecture this file compiles to nothing, so it can be included in
 * universal builds.
 */
#if defined(__aarch64__)
#include "../src/blake3_neon.c"
#endif
