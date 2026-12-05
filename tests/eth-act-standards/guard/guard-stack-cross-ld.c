// START_TEST_CONFIG
// REQUIRED_EXTENSIONS: ['I', 'M']
// MARCH: rv64im_zicclsm
// NEEDS_SIGNATURE: false
// END_TEST_CONFIG
#include "guard.h"

/* Only the lowest byte of this doubleword is in the stack guard. */
int main(void) {
    uintptr_t addr = guard_stack_bottom() - 1;
    guard_sd(addr + 1, 0);
    (void)guard_ld(addr);
    rvtest_pass();
    return 0;
}
