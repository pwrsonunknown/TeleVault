fn main() {
    // Minimal Windows resource setup — zero external tooling or runtime drops.
    println!("cargo:rerun-if-changed=build.rs");
    println!("cargo:rerun-if-changed=src/db/schema.sql");
}
