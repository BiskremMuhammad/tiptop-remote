//! Writes the Kotlin side of `src/bindings.rs`. Run it through `generate-kotlin.sh`.

fn main() {
    uniffi::uniffi_bindgen_main()
}
