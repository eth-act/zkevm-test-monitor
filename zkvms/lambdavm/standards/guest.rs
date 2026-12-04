use lambda_vm_syscalls::keccak::Keccak256;

// guest.c checks NULL before entering this function. The caller supplies a
// readable input of `len` bytes and writable storage for the 32-byte digest.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lambdavm_keccak256(data: *const u8, len: usize, output: *mut [u8; 32]) {
    let mut sponge = Keccak256::new();
    sponge.update(unsafe { core::slice::from_raw_parts(data, len) });
    sponge.finalize(unsafe { &mut *output });
}
