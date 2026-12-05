/*
 * Shared helpers for the memory safety guard region tests.
 *
 * Use volatile instructions, since GCC -O2 replaces a C load or store
 * through a known null pointer with a trap, not a memory access.
 *
 * An access to a guard region must terminate the guest abnormally (.outcome:
 * fail, with any code). If the access completes, the guest calls
 * rvtest_pass(): it finishes normally, and the runner reports "did not panic".
 */
#ifndef GUARD_H
#define GUARD_H

#include "checks.h"

/* Load one byte from addr. */
static inline void guard_lb(uintptr_t addr) {
    volatile uintptr_t a = addr;
    uintptr_t p = a;
    uint64_t value;
    __asm__ volatile("lb %0, 0(%1)" : "=r"(value) : "r"(p) : "memory");
    (void)value;
}

/* Store one byte (0xa5) to addr. */
static inline void guard_sb(uintptr_t addr) {
    volatile uintptr_t a = addr;
    uintptr_t p = a;
    __asm__ volatile("sb %0, 0(%1)" : : "r"(0xa5), "r"(p) : "memory");
}

static inline uint64_t guard_ld(uintptr_t addr) {
    uint64_t value;
    __asm__ volatile("ld %0, 0(%1)" : "=r"(value) : "r"(addr) : "memory");
    return value;
}

static inline void guard_sd(uintptr_t addr, uint64_t value) {
    __asm__ volatile("sd %0, 0(%1)" : : "r"(value), "r"(addr) : "memory");
}

/*
 * The stack bottom, the lowest byte of the stack: the vendor linker symbol that
 * zkvms/<zkvm>/standards/profile.json names (symbols.stack_bottom).
 * build-guests.sh defines LAYOUT_STACK_BOTTOM as that symbol (as for the
 * layout/ guests). A platform that declares no stack bottom has no stack guard
 * region to test, so the guard-stack-* guests fail.
 */
#ifdef LAYOUT_STACK_BOTTOM
extern char LAYOUT_STACK_BOTTOM[];

static inline uintptr_t guard_stack_bottom(void) {
    return (uintptr_t)LAYOUT_STACK_BOTTOM;
}
#else
static inline uintptr_t guard_stack_bottom(void) {
    print_error("the platform declares no stack bottom\n");
}
#endif

#endif /* GUARD_H */
