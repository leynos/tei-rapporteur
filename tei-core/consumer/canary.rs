//! Fresh-consumer canary: validate a document title.
//!
//! The `fresh-consumer` check builds this program in a new workspace, against the
//! packaged crate, at the declared `rust-version` and with freshly resolved
//! dependencies, so it may use only the public API. It needs no network,
//! credential or fixture, and fails by not compiling or by a failed assertion.
//!
//! A canary is a small program that uses the library as a new dependant would.
//! This one is declared in `[package.metadata.df12.consumer]` in `Cargo.toml` and
//! run by `.github/workflows/fresh-consumer.yml`; see "Consumer check" in
//! `docs/developers-guide.md`.

use tei_core::DocumentTitle;

fn main() {
    let title = DocumentTitle::new("Vox Machina").expect("the title is not blank");
    assert_eq!(
        title.as_str(),
        "Vox Machina",
        "the title must be kept as given"
    );
}
