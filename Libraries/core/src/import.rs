//! What Browser kept before aza-sync, turned into records: the items it synced, and the files an
//! older version left on this device. To be deleted once every device has moved.
//!
//! The same thing met in the account, here, and by another device becomes one, because it gets
//! the same stamp wherever it's read: a page its last visit, a setting or script the version of
//! the item it was last synced as, or when its file was written if it changed here since.
//!
//! | Old | New |
//! |---|---|
//! | item `history/<month>`, `history.db` | `pages`, `picks`, `openings` |
//! | item `history/picks` | `picks`, `openings` |
//! | item `history/removed`, `history-removed.json` | pages erased as of that day; a clear clears all |
//! | item `tabs/<device>` | `devices` |
//! | items `settings`, `settings/newtab-image`, `settings.json`, `newtab-image` | `settings` |
//! | item `userscripts/<id>`, `Userscripts/<id>.json`, `<id>.values.json` | `scripts`, `scriptFiles`, `scriptValues` |
//! | `tabs.json`, `downloads.json`, `sync.json` | this device's own tables |

use std::path::Path;
use std::time::UNIX_EPOCH;

use aza_store::rusqlite::{Connection, OpenFlags, params};
use aza_sync::{Error, Import, Item, Old, Result, Sync, Value};
use serde_json::Value as Json;

use crate::records::{chunks, file_id, here as read_here, passing, set_here, value_id};
use crate::schema::{Part, opening_id, page_id, pick_id};

const DAY: f64 = 86_400_000.0;

fn parse(b: &[u8]) -> Result<Json> {
    serde_json::from_slice(b).map_err(|_| Error::App("not the JSON it should be".into()))
}
fn text(j: &Json) -> &str {
    j.as_str().unwrap_or("")
}
fn array(j: &Json) -> &[Json] {
    j.as_array().map_or(&[], Vec::as_slice)
}
fn object(j: &Json) -> impl Iterator<Item = (&String, &Json)> {
    j.as_object().into_iter().flatten()
}
fn number(j: &Json) -> f64 {
    j.as_f64().unwrap_or(0.0)
}

/// Apple's compression, or as it is when it wasn't worth compressing.
fn inflate(b: &[u8]) -> Vec<u8> {
    let mut out = Vec::new();
    if lzfse_rust::decode_bytes(b, &mut out).is_ok() { out } else { b.to_vec() }
}

fn at(ms: f64) -> Old {
    Old::At(ms.round().max(1.0) as u64)
}
fn day(n: f64) -> Old {
    at(n * DAY)
}

/// Milliseconds since 1970 of a date as either file has it: `2026-12-25T01:02:03Z` in what was
/// synced, seconds since 2001 on this device.
fn date(j: &Json) -> i64 {
    if let Some(s) = j.as_f64() {
        return ((s + 978_307_200.0) * 1000.0).round() as i64;
    }
    let s = text(j);
    let n = |from: usize, to: usize| s.get(from..to).and_then(|p| p.parse::<i64>().ok());
    let Some((y, m, d)) = n(0, 4).zip(n(5, 7)).zip(n(8, 10)).map(|((y, m), d)| (y, m, d)) else { return 0 };
    let seconds = n(11, 13).unwrap_or(0) * 3600 + n(14, 16).unwrap_or(0) * 60 + n(17, 19).unwrap_or(0);
    // Days since 1970, by the count of days in 400 years.
    let y = if m <= 2 { y - 1 } else { y };
    let (era, of) = (y.div_euclid(400), y.rem_euclid(400));
    let days = era * 146_097 + of * 365 + of / 4 - of / 100 + (153 * (m + if m > 2 { -3 } else { 9 }) + 2) / 5 + d - 1 - 719_468;
    (days * 86_400 + seconds) * 1000
}

struct Page<'a> {
    url: &'a str,
    title: &'a str,
    visits: i64,
    /// Seconds since 1970.
    last: f64,
    frecency: f64,
}

fn page(p: &Page<'_>, out: &mut Import<'_>) {
    let mut r = out.record("pages", &page_id(p.url));
    r.at(at(p.last * 1000.0)).value("url", p.url).value("title", p.title).value("visits", p.visits);
    r.value("last", p.last).value("frecency", p.frecency);
}

fn pick(input: &str, url: &str, uses: f64, on: f64, out: &mut Import<'_>) {
    let mut r = out.record("picks", &pick_id(input, url));
    r.at(day(on)).value("input", input).value("url", url).value("uses", uses).value("day", on);
}

fn opening(site: &str, slot: i64, after: &str, uses: f64, on: f64, out: &mut Import<'_>) {
    let mut r = out.record("openings", &opening_id(site, slot, after));
    r.at(day(on)).value("site", site).value("slot", slot).value("after", after).value("uses", uses).value("day", on);
}

fn removals(j: &Json, out: &mut Import<'_>) {
    for (url, on) in object(&j["pages"]) {
        let on = day(number(on));
        out.record("pages", &page_id(url)).made(on).erased(on);
    }
    let cleared = number(&j["cleared"]);
    if cleared > 0.0 {
        Part::History.collections().iter().for_each(|(c, _)| out.clear(c, day(cleared)));
    }
}

/// A script with all it fetched and stored, in place of what an earlier version had.
fn script(id: &str, s: &Json, values: &Json, old: Old, before: Option<Old>, out: &mut Import<'_>) {
    out.from(old);
    if let Some(before) = before {
        ["scriptFiles", "scriptValues"].into_iter().for_each(|c| out.clear_under(c, id, before));
    }
    out.record("scripts", id)
        .value("enabled", s["enabled"].as_bool().unwrap_or(true))
        .value("installURL", s["installURL"].as_str())
        .value("edited", s["edited"].as_bool().unwrap_or(false))
        .value("installed", date(&s["installed"]))
        .value("updated", date(&s["updated"]));
    let mut file = |kind: &str, name: &str, body: &str| {
        for (part, piece) in chunks(body) {
            out.record("scriptFiles", &file_id(id, kind, name, part)).value("kind", kind).value("name", name).value("part", part).value("text", piece);
        }
    };
    file("source", "", text(&s["source"]));
    for (name, body) in object(&s["requires"]) {
        file("require", name, text(body));
    }
    for (name, r) in object(&s["resources"]) {
        file("resource", name, &r.to_string());
    }
    for (name, v) in object(values) {
        for (part, piece) in chunks(text(v)) {
            out.record("scriptValues", &value_id(id, name, part)).value("name", name.as_str()).value("part", part).value("text", piece);
        }
    }
}

/// An item the old version synced.
pub fn item(i: &Item<'_>, out: &mut Import<'_>) -> Result<()> {
    let old = Old::Version(i.version);
    match i.name.split_once('/').unwrap_or((i.name, "")) {
        ("history", "removed") => removals(&parse(i.data)?, out),
        ("history", "picks") => {
            let j = parse(&inflate(i.data))?;
            for p in array(&j["picks"]) {
                pick(text(&p["input"]), text(&p["url"]), number(&p["uses"]), number(&p["day"]), out);
            }
            for o in array(&j["openings"]) {
                opening(text(&o["site"]), o["slot"].as_i64().unwrap_or(0), text(&o["after"]), number(&o["uses"]), number(&o["day"]), out);
            }
        }
        ("history", _) => {
            for v in array(&parse(&inflate(i.data))?).iter().filter(|v| !text(&v["url"]).is_empty()) {
                let p = Page {
                    url: text(&v["url"]),
                    title: text(&v["title"]),
                    visits: v["count"].as_i64().unwrap_or(1),
                    last: number(&v["last"]),
                    frecency: number(&v["frecency"]),
                };
                page(&p, out);
            }
        }
        ("tabs", id) if !id.is_empty() => {
            let j = parse(i.data)?;
            let when = date(&j["at"]);
            out.record("devices", id)
                .at(at(when as f64))
                .value("name", text(&j["name"]))
                .value("tabs", j["tabs"].to_string())
                .value("at", when);
        }
        ("settings", "newtab-image") if i.data.is_empty() => {
            out.record("settings", "newTabImage").value("file", Value::Null);
        }
        ("settings", "newtab-image") => {
            let hash = out.file(i.data)?;
            out.record("settings", "newTabImage").value("file", hash);
        }
        ("settings", "") => {
            for (k, v) in object(&parse(i.data)?) {
                out.record("settings", k).value("value", v.to_string());
            }
        }
        ("userscripts", id) if !id.is_empty() && i.data.is_empty() => {
            gone(id, old, out);
        }
        ("userscripts", id) if !id.is_empty() => {
            let j = parse(i.data)?;
            script(id, &j["script"], &j["values"], old, i.version.checked_sub(1).map(Old::Version), out);
        }
        _ => return Err(Error::App(format!("no record is made of {}", i.name))),
    }
    Ok(())
}

fn gone(id: &str, old: Old, out: &mut Import<'_>) {
    for c in ["scriptFiles", "scriptValues"] {
        out.clear_under(c, id, old);
    }
    out.record("scripts", id).made(old).erased(old);
}

// MARK: This device

/// None when there's no such file. One that can't be read now, as on a locked iPhone, stops the
/// import, which is tried again at the next start.
fn file(path: &Path) -> Result<Option<Vec<u8>>> {
    match std::fs::read(path) {
        Ok(b) => Ok(Some(b)),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(passing(&e)),
    }
}

/// A damaged file holds nothing that can be brought over; the rest comes all the same.
fn json(path: &Path) -> Result<Json> {
    Ok(file(path)?.and_then(|b| parse(&b).ok()).unwrap_or(Json::Null))
}

fn written(path: &Path) -> i64 {
    let at = std::fs::metadata(path).and_then(|m| m.modified()).ok().and_then(|t| t.duration_since(UNIX_EPOCH).ok());
    at.map_or(0, |d| d.as_millis() as i64)
}

/// The open tabs, the downloads, and what the old syncing knew of itself: once.
pub(crate) async fn here(sync: &Sync, folder: &Path) -> Result<()> {
    if sync.store().read(|db| read_here(db, "moved")).await?.is_some() {
        return Ok(());
    }
    let (tabs, downloads, state) = (json(&folder.join("tabs.json"))?, json(&folder.join("downloads.json"))?, json(&folder.join("sync.json"))?);
    let write = sync.store().write_durable(move |tx| {
        if tabs["tabs"].is_array() {
            set_here(tx, "tabs", &tabs.to_string())?;
        }
        if let Some(id) = state["device"].as_str() {
            set_here(tx, "device", id)?;
        }
        if let Some(on) = state["parts"].as_array() {
            let off: Vec<&str> = Part::ALL.iter().map(|p| p.name()).filter(|p| !on.iter().any(|o| o.as_str() == Some(p))).collect();
            set_here(tx, "off", &off.join(" "))?;
        }
        // The latest first, as they were listed: the last one put in is the latest.
        for d in array(&downloads).iter().rev() {
            tx.run(
                "INSERT INTO downloads (name, file, site, state, size) VALUES (?1, ?2, ?3, ?4, ?5)",
                params![text(&d["name"]), text(&d["file"]), text(&d["site"]), text(&d["state"]), d["size"].as_i64().unwrap_or(0)],
            )?;
        }
        set_here(tx, "moved", "1")
    });
    Ok(write.await?)
}

/// A part's own files: once for the store it's kept in. `last_synced`: when the old version last
/// reached the account, in milliseconds since 1970; 0 for never.
pub(crate) async fn part(sync: &Sync, part: Part, folder: &Path, last_synced: i64) -> Result<()> {
    let name = format!("files.{}", part.name());
    let key = format!("imported.{name}");
    // Asked first, so that every later start leaves the old files alone.
    if sync.store().read(move |db| db.one("SELECT 1 FROM _sync WHERE k = ?1", [key], |_| Ok(()))).await?.is_some() {
        return Ok(());
    }
    let folder = folder.to_owned();
    sync.import_local(&name, move |out| match part {
        Part::Tabs => Ok(()),
        Part::History => history(&folder, out),
        Part::Settings => settings(&folder, out),
        Part::Userscripts => scripts(&folder, last_synced, out),
    })
    .await
    .map(drop)
}

fn history(folder: &Path, out: &mut Import<'_>) -> Result<()> {
    removals(&json(&folder.join("history-removed.json"))?, out);
    let path = folder.join("history.db");
    // Read whole once, so that a locked file is told from a damaged one.
    if file(&path)?.is_none() {
        return Ok(());
    }
    // Damaged halfway, everything up to there still comes.
    let Ok(db) = Connection::open_with_flags(&path, OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_NO_MUTEX) else { return Ok(()) };
    let each = |sql: &str, f: &mut dyn FnMut(&aza_store::rusqlite::Row<'_>) -> aza_store::rusqlite::Result<()>| {
        let Ok(mut st) = db.prepare(sql) else { return };
        let Ok(mut rows) = st.query(()) else { return };
        while let Ok(Some(r)) = rows.next() {
            // A row that makes no sense is left out.
            let _ = f(r);
        }
    };
    each("SELECT url, title, count, last, frecency FROM visits", &mut |r| {
        let (url, title): (String, String) = (r.get(0)?, r.get(1)?);
        page(&Page { url: &url, title: &title, visits: r.get(2)?, last: r.get(3)?, frecency: r.get(4)? }, out);
        Ok(())
    });
    each("SELECT input, url, uses, day FROM picks", &mut |r| {
        pick(&r.get::<_, String>(0)?, &r.get::<_, String>(1)?, r.get(2)?, r.get(3)?, out);
        Ok(())
    });
    each("SELECT site, slot, after, uses, day FROM openings", &mut |r| {
        opening(&r.get::<_, String>(0)?, r.get(1)?, &r.get::<_, String>(2)?, r.get(3)?, r.get(4)?, out);
        Ok(())
    });
    Ok(())
}

fn settings(folder: &Path, out: &mut Import<'_>) -> Result<()> {
    let state = json(&folder.join("sync.json"))?;
    let version = |name: &str| state["versions"][name].as_u64().unwrap_or(0);
    let path = folder.join("settings.json");
    let base = parse(text(&state["synced"]["settings.fields"]).as_bytes()).unwrap_or(Json::Null);
    for (k, v) in object(&json(&path)?) {
        let known = version("settings");
        let changed = known > 0 && base.get(k).is_some_and(|b| b != v);
        let old = if changed { at(written(&path) as f64) } else { Old::Version(known) };
        out.record("settings", k).at(old).value("value", v.to_string());
    }
    let path = folder.join("newtab-image");
    if let Some(bytes) = file(&path)?.filter(|b| !b.is_empty()) {
        let hash = out.file(&bytes)?;
        let same = state["synced"]["settings/newtab-image"].as_str() == Some(hash.as_str());
        let known = version("settings/newtab-image");
        let old = if known > 0 && !same { at(written(&path) as f64) } else { Old::Version(known) };
        out.record("settings", "newTabImage").at(old).value("file", hash);
    }
    Ok(())
}

fn scripts(folder: &Path, last_synced: i64, out: &mut Import<'_>) -> Result<()> {
    let state = json(&folder.join("sync.json"))?;
    let folder_of = folder.join("Userscripts");
    let names = match std::fs::read_dir(&folder_of) {
        Ok(all) => all.flatten().filter_map(|f| f.file_name().into_string().ok()).collect(),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => vec![],
        Err(e) => return Err(passing(&e)),
    };
    let mut here = vec![];
    for id in names.iter().filter(|n| !n.ends_with(".values.json")).filter_map(|n| n.strip_suffix(".json")) {
        let (path, values) = (folder_of.join(format!("{id}.json")), folder_of.join(format!("{id}.values.json")));
        here.push(id);
        let s = json(&path)?;
        if text(&s["source"]).is_empty() {
            continue;
        }
        let known = state["versions"][format!("userscripts/{id}")].as_u64().unwrap_or(0);
        let changed = written(&path).max(written(&values));
        let (old, before) = if known > 0 && changed > last_synced {
            (at(changed as f64), Some(at(changed as f64 - 1.0)))
        } else {
            (Old::Version(known), known.checked_sub(1).map(Old::Version))
        };
        script(id, &s, &json(&values)?, old, before, out);
    }
    // Synced once and gone from here: removed, unless its removal is what was synced.
    let removed = at(written(&folder.join("sync.json")) as f64);
    const NOTHING: &str = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";
    for (name, hash) in object(&state["synced"]) {
        if let Some(id) = name.strip_prefix("userscripts/").filter(|id| !here.contains(id) && text(hash) != NOTHING) {
            gone(id, removed, out);
        }
    }
    Ok(())
}

/// Files of the old version that hold addresses. They stay until something is erased, so that
/// going back to that version loses nothing, and then go with it.
pub(crate) fn forget_history(folder: &Path) {
    for name in ["history.db", "history.db-journal", "history.db-wal", "history.db-shm", "history-removed.json", "tabs.json", "sync.json", "downloads.json"] {
        let _ = std::fs::remove_file(folder.join(name));
    }
    let _ = std::fs::remove_dir_all(folder.join(crate::records::DAMAGED));
}
