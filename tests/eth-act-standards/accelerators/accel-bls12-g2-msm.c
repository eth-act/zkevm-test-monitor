// START_TEST_CONFIG
// REQUIRED_EXTENSIONS: ['I', 'M']
// MARCH: rv64im_zicclsm
// NEEDS_SIGNATURE: false
// END_TEST_CONFIG
/*
 * zkvm_bls12_g2_msm: BLS12-381 G2 multi-scalar multiplication (EIP-2537); points outside the subgroup must fail.
 */
#include "accel.h"
#ifndef G2_MSM_VECTORS
#define G2_MSM_VECTORS "vectors/zkvm_bls12_g2_msm.h"
#define G2_MSM_FIRST_CASE 0
#endif
#include G2_MSM_VECTORS

_Static_assert(sizeof(zkvm_bls12_381_g2_msm_pair) == 224, "G2 MSM vector pair size");

int main(void) {
    for (size_t i = 0; i < NUM_CASES; i++) {
        zkvm_bls12_381_g2_point out;
        test_bytes_fill(&out, OUTPUT_MARKER, sizeof out);
        size_t num_pairs = cases[i].pairs_len / sizeof(zkvm_bls12_381_g2_msm_pair);
        zkvm_status status = zkvm_bls12_g2_msm((const zkvm_bls12_381_g2_msm_pair *)cases[i].pairs, num_pairs, &out);
        CHECK_OUTPUT_CASE(i, G2_MSM_FIRST_CASE + i, 0, status, &out, cases[i].out, cases[i].out_len);
    }
    rvtest_pass();
    return 0;
}
