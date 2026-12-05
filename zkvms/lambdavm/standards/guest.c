#include "zkvm_accelerators.h"

extern void lambdavm_keccak256(const uint8_t *data, size_t len, uint8_t *output);
extern void sys_panic(const uint8_t *message, size_t len);

zkvm_status zkvm_keccak256(const uint8_t *data, size_t len, zkvm_keccak256_hash *output) {
    if (!data || !output) {
        static const uint8_t message[] = "zkvm_keccak256: NULL argument";
        sys_panic(message, sizeof(message) - 1);
        __builtin_unreachable();
    }
    lambdavm_keccak256(data, len, output->data);
    return ZKVM_EOK;
}

/* Unlike memcpy, memmove and memset in LambdaVM's native entrypoint, this is a
 * software routine. The linker forces in the uniquely named implementation so
 * the standard symbol also wins against weak definitions in C guests. */
int lambdavm_memcmp(const void *lhs, const void *rhs, size_t len) {
    const unsigned char *a = lhs, *b = rhs;
    for (size_t i = 0; i < len; ++i) {
        if (a[i] != b[i]) {
            return (int)a[i] - (int)b[i];
        }
    }
    return 0;
}

int memcmp(const void *lhs, const void *rhs, size_t len)
    __attribute__((alias("lambdavm_memcmp")));

/* LambdaVM exposes an x-only secp256k1 scalar multiplication primitive, not
 * ECDSA verification or key recovery. Neither those APIs nor the other absent
 * accelerators are emulated. Return EFAIL for all inputs, including NULL. */
#define UNSUPPORTED(name, ...) zkvm_status name(__VA_ARGS__) { return ZKVM_EFAIL; }

UNSUPPORTED(zkvm_secp256k1_verify, const zkvm_secp256k1_hash *msg,
            const zkvm_secp256k1_signature *sig, const zkvm_secp256k1_pubkey *pubkey,
            bool *verified)
UNSUPPORTED(zkvm_secp256k1_ecrecover, const zkvm_secp256k1_hash *msg,
            const zkvm_secp256k1_signature *sig, uint8_t recid, zkvm_secp256k1_pubkey *output)
UNSUPPORTED(zkvm_sha256, const uint8_t *data, size_t len, zkvm_sha256_hash *output)
UNSUPPORTED(zkvm_ripemd160, const uint8_t *data, size_t len, zkvm_ripemd160_hash *output)
UNSUPPORTED(zkvm_modexp, const uint8_t *base, size_t base_len, const uint8_t *exp, size_t exp_len,
            const uint8_t *modulus, size_t mod_len, uint8_t *output)
UNSUPPORTED(zkvm_bn254_g1_add, const zkvm_bn254_g1_point *p1, const zkvm_bn254_g1_point *p2,
            zkvm_bn254_g1_point *result)
UNSUPPORTED(zkvm_bn254_g1_mul, const zkvm_bn254_g1_point *point, const zkvm_bn254_scalar *scalar,
            zkvm_bn254_g1_point *result)
UNSUPPORTED(zkvm_bn254_pairing, const zkvm_bn254_pairing_pair *pairs, size_t num_pairs, bool *verified)
UNSUPPORTED(zkvm_blake2f, uint32_t rounds, zkvm_blake2f_state *h, const zkvm_blake2f_message *m,
            const zkvm_blake2f_offset *t, uint8_t f)
UNSUPPORTED(zkvm_kzg_point_eval, const zkvm_kzg_commitment *commitment,
            const zkvm_kzg_field_element *z, const zkvm_kzg_field_element *y,
            const zkvm_kzg_proof *proof, bool *verified)
UNSUPPORTED(zkvm_bls12_g1_add, const zkvm_bls12_381_g1_point *p1, const zkvm_bls12_381_g1_point *p2,
            zkvm_bls12_381_g1_point *result)
UNSUPPORTED(zkvm_bls12_g1_msm, const zkvm_bls12_381_g1_msm_pair *pairs, size_t num_pairs,
            zkvm_bls12_381_g1_point *result)
UNSUPPORTED(zkvm_bls12_g2_add, const zkvm_bls12_381_g2_point *p1, const zkvm_bls12_381_g2_point *p2,
            zkvm_bls12_381_g2_point *result)
UNSUPPORTED(zkvm_bls12_g2_msm, const zkvm_bls12_381_g2_msm_pair *pairs, size_t num_pairs,
            zkvm_bls12_381_g2_point *result)
UNSUPPORTED(zkvm_bls12_pairing, const zkvm_bls12_381_pairing_pair *pairs, size_t num_pairs,
            bool *verified)
UNSUPPORTED(zkvm_bls12_map_fp_to_g1, const zkvm_bls12_381_fp *field_element,
            zkvm_bls12_381_g1_point *result)
UNSUPPORTED(zkvm_bls12_map_fp2_to_g2, const zkvm_bls12_381_fp2 *field_element,
            zkvm_bls12_381_g2_point *result)
UNSUPPORTED(zkvm_secp256r1_verify, const zkvm_secp256r1_hash *msg,
            const zkvm_secp256r1_signature *sig, const zkvm_secp256r1_pubkey *pubkey,
            bool *verified)
