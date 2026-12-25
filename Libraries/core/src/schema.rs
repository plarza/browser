//! The records, and the tables that stay on this device.

use aza_sync::{Collection, Fetch, Schema};
use sha2::{Digest, Sha256};

/// Parts of the data a person can keep off a device's syncing.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
#[cfg_attr(feature = "swift", derive(uniffi::Enum))]
pub enum Part {
    Tabs,
    History,
    Settings,
    Userscripts,
}

impl Part {
    pub const ALL: [Part; 4] = [Part::Tabs, Part::History, Part::Settings, Part::Userscripts];

    pub fn name(self) -> &'static str {
        match self {
            Part::Tabs => "tabs",
            Part::History => "history",
            Part::Settings => "settings",
            Part::Userscripts => "userscripts",
        }
    }

    /// Its collections, each with its fields.
    pub(crate) fn collections(self) -> &'static [(&'static str, &'static [&'static str])] {
        match self {
            Part::Tabs => &[("devices", &["name", "tabs", "at"])],
            Part::History => &[
                ("pages", &["url", "title", "visits", "last", "frecency"]),
                ("picks", &["input", "url", "uses", "day"]),
                ("openings", &["site", "slot", "after", "uses", "day"]),
            ],
            Part::Settings => &[("settings", &["value", "file"])],
            Part::Userscripts => &[
                ("scripts", &["source", "enabled", "installURL", "edited", "installed", "updated"]),
                ("scriptFiles", &["kind", "name", "part", "text"]),
                ("scriptValues", &["name", "part", "text"]),
            ],
        }
    }
}

pub(crate) fn schema() -> Schema {
    let all = Part::ALL.iter().flat_map(|p| p.collections()).map(|(name, fields)| {
        fields.iter().fold(Collection::new(*name), |c, f| match (*name, *f) {
            ("pages", "visits") => c.counter(f),
            ("pages", "last") => c.max(f),
            ("settings", "file") => c.file(f, Fetch::Always),
            _ => c.value(f),
        })
    });
    Schema::new(all).local(&[
        // Where History starts reading: the pages visited last.
        "CREATE INDEX pages_last ON pages(last, id);
         CREATE INDEX picks_day ON picks(day, id);
         CREATE INDEX openings_day ON openings(day, id);
         -- What only this device knows: its open tabs with their jars, what's synced, its name to the others.
         CREATE TABLE here (k TEXT PRIMARY KEY, v TEXT NOT NULL) WITHOUT ROWID, STRICT;
         -- `v`: what a record held when its part was turned off.
         CREATE TABLE apart (c TEXT, id TEXT, v TEXT NOT NULL, PRIMARY KEY (c, id)) WITHOUT ROWID, STRICT;
         CREATE TABLE downloads (id INTEGER PRIMARY KEY, name TEXT NOT NULL, file TEXT NOT NULL, site TEXT NOT NULL, state TEXT NOT NULL, size INTEGER NOT NULL) STRICT;",
    ])
}

/// A record's ID out of what it's about. Not the address itself: the engine remembers the ID of
/// what was erased for good, so that an old device can't bring it back.
pub(crate) fn id_of(parts: &[&str]) -> String {
    let mut h = Sha256::new();
    for p in parts {
        h.update((p.len() as u64).to_le_bytes());
        h.update(p.as_bytes());
    }
    const DIGITS: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
    // 132 bits, six at a time.
    let bytes = h.finalize();
    let (mut out, mut held, mut bits) = (String::with_capacity(22), 0u32, 0);
    for b in bytes.iter().take(17) {
        held = held << 8 | u32::from(*b);
        bits += 8;
        while bits >= 6 && out.len() < 22 {
            bits -= 6;
            out.push(DIGITS[(held >> bits & 63) as usize] as char);
        }
    }
    out
}

pub(crate) fn page_id(url: &str) -> String {
    id_of(&["page", url])
}
pub(crate) fn pick_id(input: &str, url: &str) -> String {
    id_of(&["pick", input, url])
}
pub(crate) fn opening_id(site: &str, slot: i64, after: &str) -> String {
    id_of(&["opening", site, &slot.to_string(), after])
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_id_says_nothing_and_is_the_same_everywhere() {
        let id = page_id("https://example.com/");
        assert_eq!(id.len(), 22);
        assert_eq!(id, page_id("https://example.com/"));
        assert_ne!(id, page_id("https://example.com"));
        // Where one part ends and the next begins counts.
        assert_ne!(pick_id("ab", "c"), pick_id("a", "bc"));
    }
}
