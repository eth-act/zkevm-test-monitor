#![no_main]

sp1_zkvm::entrypoint!(main);

fn main() {
    let selector = sp1_zkvm::io::read::<u8>();
    assert_eq!(selector, 0, "Type 2 panic control");
    sp1_zkvm::io::commit_slice(b"aligned");
}
