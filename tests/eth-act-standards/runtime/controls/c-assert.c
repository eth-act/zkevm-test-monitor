#include <assert.h>
#include <stdint.h>

#include "zkvm_io.h"

#ifdef NDEBUG
#error "The runtime assertion control requires assertions enabled"
#endif

int main(void)
{
    volatile unsigned condition = ASSERT_CONTROL_VALUE;
    assert(condition != 0);
    write_output((const uint8_t *)"PASS", 4);
    return 0;
}
