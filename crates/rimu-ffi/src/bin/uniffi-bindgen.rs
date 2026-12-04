//! Generates the Swift bindings: see `apps/macos/build-core.sh`.

/// Run UniFFI's binding generator with the command-line arguments.
fn main() {
    uniffi::uniffi_bindgen_main()
}
