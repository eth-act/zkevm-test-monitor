use super::{Platform, Runtime};

pub fn run() {
    let input = Runtime::read_input();
    assert_eq!(&*input, &[0], "Rust panic=abort control");
    Runtime::write_output(b"PASS");
}
