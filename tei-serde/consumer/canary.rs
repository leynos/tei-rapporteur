//! Fresh-consumer canary: round-trip a value as JSON.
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

use tei_serde::json;

fn main() {
    let text = json::to_string(&"tei").expect("a string serializes");
    let back: String = json::from_str(&text).expect("and parses again");
    assert_eq!(back, "tei", "a string must survive a JSON round trip");
}
