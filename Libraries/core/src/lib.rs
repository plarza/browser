//! Browser without its screens: what it remembers, what the address field makes of that, and what
//! goes to a person's other devices.

pub mod history;
pub mod import;
mod index;
pub mod parts;
pub mod records;
mod schema;
#[cfg(feature = "swift")]
mod swift;
#[cfg(test)]
mod tests;

pub use aza_sync::{Error, Result};
#[cfg(feature = "swift")]
pub use {aza_kit, aza_store_swift, aza_sync_swift};

#[cfg(feature = "swift")]
uniffi::setup_scaffolding!("browser_core");

/// Days since 1970, with the time of day: what frecency counts in.
pub fn today() -> f64 {
    ms() as f64 / 86_400_000.0
}

pub(crate) fn ms() -> i64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |d| d.as_millis() as i64)
}
