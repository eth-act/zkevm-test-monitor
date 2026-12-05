// START_TEST_CONFIG
// REQUIRED_EXTENSIONS: ['I', 'M']
// MARCH: rv64im_zicclsm
// NEEDS_SIGNATURE: false
// END_TEST_CONFIG
#include "guard.h"

/* The same misaligned sd/ld pair succeeds entirely within the stack. */
int main(void) {
    uintptr_t addr = guard_stack_bottom() + 1;
    uint64_t value = UINT64_C(0x8123456789abcdef);
    guard_sd(addr, value);
    CHECK(1, guard_ld(addr) == value);
    rvtest_pass();
    return 0;
}
