//! Fresh-consumer canary: serialize a document title to XML.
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

use tei_xml::serialize_document_title;

fn main() {
    let xml = serialize_document_title("Vox Machina").expect("the title is valid");
    assert!(xml.contains("Vox Machina"), "the XML must carry the title");
}
