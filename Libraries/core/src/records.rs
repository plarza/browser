//! Where everything is kept, and the choice between what the account has too and what stays here.
//!
//! There is one store for the account's records. A part whose syncing is off lives in a second one,
//! `Apart`, which never meets an account; the same code reads and writes both.

use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard, RwLock};

use aza_store::rusqlite::params;
use aza_store::{Options, Query, Tx, View, Window};
use aza_sync::{Error, FileState, Result, Sync, SyncTx, Value};

use crate::import;
use crate::schema::{Part, id_of, schema};

/// The most of a text in one record: the engine takes a megabyte.
const CHUNK: usize = 1 << 19;
/// Where a store too damaged to open goes, until something is erased.
pub(crate) const DAMAGED: &str = "Records.damaged";

/// A device's open tabs, as the others show them.
#[derive(Clone, Debug, PartialEq)]
#[cfg_attr(feature = "swift", derive(uniffi::Record))]
pub struct Device {
    pub id: String,
    pub name: String,
    /// `[{"url", "title"}]`.
    pub tabs: String,
    /// Milliseconds since 1970.
    pub at: i64,
}

#[derive(Clone, Debug, Default, PartialEq)]
#[cfg_attr(feature = "swift", derive(uniffi::Record))]
pub struct ScriptFile {
    /// `source`, `require` or `resource`.
    pub kind: String,
    pub name: String,
    pub text: String,
}

#[derive(Clone, Debug, Default, PartialEq)]
#[cfg_attr(feature = "swift", derive(uniffi::Record))]
pub struct Script {
    pub id: String,
    pub enabled: bool,
    pub install_url: Option<String>,
    pub edited: bool,
    /// Milliseconds since 1970.
    pub installed: i64,
    pub updated: i64,
    pub files: Vec<ScriptFile>,
}

#[derive(Clone, Debug, PartialEq)]
#[cfg_attr(feature = "swift", derive(uniffi::Record))]
pub struct Named {
    pub name: String,
    pub value: String,
}

#[derive(Clone, Debug, PartialEq)]
#[cfg_attr(feature = "swift", derive(uniffi::Record))]
pub struct Download {
    pub id: i64,
    pub name: String,
    pub file: String,
    pub site: String,
    pub state: String,
    pub size: i64,
}

pub struct Records {
    /// The app's own folder. None keeps everything in memory, for tests and previews.
    pub(crate) folder: Option<PathBuf>,
    account: RwLock<Sync>,
    apart: Mutex<Option<Sync>>,
    off: RwLock<HashSet<Part>>,
    damaged: std::sync::atomic::AtomicBool,
}

pub(crate) fn locked<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

fn engine(folder: Option<&Path>) -> Sync {
    let none = aza_store::Schema::keep(&[]);
    match folder {
        Some(f) => {
            // A folder that can't be made is an error of the store's opening, which every call answers.
            let _ = std::fs::create_dir_all(f);
            Sync::open(Options::new(f.join("store.sqlite"), none), schema().files(f.join("files")))
        }
        None => Sync::open(Options::memory(none), schema()),
    }
}

pub(crate) fn here(tx: &aza_store::Db<'_>, k: &str) -> aza_store::Result<Option<String>> {
    tx.one("SELECT v FROM here WHERE k = ?1", [k], |r| r.get(0))
}

pub(crate) fn set_here(tx: &Tx<'_>, k: &str, v: &str) -> aza_store::Result<()> {
    tx.run("INSERT INTO here (k, v) VALUES (?1, ?2) ON CONFLICT (k) DO UPDATE SET v = excluded.v WHERE v IS NOT excluded.v", params![k, v]).map(drop)
}

/// A text of any length as the values of records: cut where a letter ends.
pub(crate) fn chunks(text: &str) -> impl Iterator<Item = (i64, &str)> {
    let (mut rest, mut n) = (Some(text), 0);
    std::iter::from_fn(move || {
        let all = rest?;
        let mut end = all.len().min(CHUNK);
        while !all.is_char_boundary(end) {
            end -= 1;
        }
        let (part, more) = all.split_at(end);
        rest = (!more.is_empty()).then_some(more);
        n += 1;
        Some((n - 1, part))
    })
}

pub(crate) fn file_id(script: &str, kind: &str, name: &str, part: i64) -> String {
    format!("{script}/{}", id_of(&[kind, name, &part.to_string()]))
}
pub(crate) fn value_id(script: &str, name: &str, part: i64) -> String {
    format!("{script}/{}", id_of(&[name, &part.to_string()]))
}

/// Every record under a script, by ID.
fn under(tx: &aza_store::Db<'_>, collection: &str, script: &str) -> aza_store::Result<Vec<String>> {
    tx.query(&format!("SELECT id FROM {collection} WHERE id > ?1 AND id < ?2"), [format!("{script}/"), format!("{script}0")], |r| r.get(0))
}

impl Records {
    /// Opens what's in the folder, or makes it. Answers at once; [`start`](Self::start) comes next.
    pub fn open(folder: Option<PathBuf>) -> Arc<Records> {
        if let Some(f) = &folder {
            crate::parts::settle(f);
        }
        let account = engine(folder.as_deref().map(|f| f.join("Records")).as_deref());
        Arc::new(Records { folder, account: RwLock::new(account), apart: Mutex::default(), off: RwLock::default(), damaged: false.into() })
    }

    /// Reads which parts are off, and brings in what an older version left here, all but History.
    /// `last_synced`: when that version last reached the account, in milliseconds since 1970.
    pub async fn start(&self, last_synced: i64) -> Result<()> {
        if let (Err(Error::Store(aza_store::Error::Corrupt(_))), Some(f)) = (self.account().ready().await, &self.folder) {
            // A browser that remembers nothing beats one that never remembers again. The account,
            // if there is one, gives back what it has.
            let _ = self.account().store().close().await;
            let _ = std::fs::remove_dir_all(f.join(DAMAGED));
            std::fs::rename(f.join("Records"), f.join(DAMAGED)).map_err(|e| passing(&e))?;
            self.replace_account(f);
            self.damaged.store(true, std::sync::atomic::Ordering::Relaxed);
        }
        let account = self.account();
        account.ready().await?;
        account.importer(import::item).await?;
        if let Some(f) = self.folder.clone() {
            import::here(&account, &f).await?;
        }
        let off = account.store().read(|db| here(db, "off")).await?.unwrap_or_default();
        *self.off.write().unwrap_or_else(|e| e.into_inner()) = Part::ALL.into_iter().filter(|p| off.split(' ').any(|o| o == p.name())).collect();
        if let Some(f) = self.folder.clone() {
            import::part(&self.engine(Part::Settings), Part::Settings, &f, last_synced).await?;
            import::part(&self.engine(Part::Userscripts), Part::Userscripts, &f, last_synced).await?;
        }
        Ok(())
    }

    pub fn was_damaged(&self) -> bool {
        self.damaged.load(std::sync::atomic::Ordering::Relaxed)
    }

    pub fn account(&self) -> Sync {
        self.account.read().unwrap_or_else(|e| e.into_inner()).clone()
    }

    pub(crate) fn replace_account(&self, folder: &Path) {
        *self.account.write().unwrap_or_else(|e| e.into_inner()) = engine(Some(&folder.join("Records")));
    }

    pub(crate) fn fresh(folder: &Path) -> Sync {
        engine(Some(folder))
    }

    /// The store for parts that are off, made when the first one is.
    pub(crate) fn apart(&self) -> Sync {
        let folder = self.folder.as_deref().map(|f| f.join("Apart"));
        locked(&self.apart).get_or_insert_with(|| engine(folder.as_deref())).clone()
    }

    pub fn is_on(&self, part: Part) -> bool {
        !self.off.read().unwrap_or_else(|e| e.into_inner()).contains(&part)
    }

    pub(crate) fn mark(&self, part: Part, on: bool) {
        let mut off = self.off.write().unwrap_or_else(|e| e.into_inner());
        if on { off.remove(&part) } else { off.insert(part) };
    }

    pub(crate) fn off_with(&self, part: Part, on: bool) -> String {
        Part::ALL.into_iter().filter(|p| if *p == part { !on } else { !self.is_on(*p) }).map(Part::name).collect::<Vec<_>>().join(" ")
    }

    /// Where a part is read and written now.
    pub(crate) fn engine(&self, part: Part) -> Sync {
        if self.is_on(part) { self.account() } else { self.apart() }
    }

    // MARK: This device's own

    pub async fn here(&self, k: &str) -> Result<Option<String>> {
        let k = k.to_owned();
        Ok(self.account().store().read(move |db| here(db, &k)).await?)
    }

    /// Kept a moment later, with whatever is written next.
    pub fn set_here(&self, k: &str, v: String) {
        let k = k.to_owned();
        self.account().store().write_lazy(move |tx| set_here(tx, &k, &v));
    }

    /// The same, in the file before it answers.
    pub fn set_here_now(&self, k: &str, v: String) -> Result<()> {
        let k = k.to_owned();
        Ok(self.account().store().write(move |tx| set_here(tx, &k, &v)).wait()?)
    }

    pub async fn downloads(&self) -> Result<Vec<Download>> {
        let read = self.account().store().read(|db| {
            db.query("SELECT id, name, file, site, state, size FROM downloads ORDER BY id DESC", (), |r| {
                Ok(Download { id: r.get(0)?, name: r.get(1)?, file: r.get(2)?, site: r.get(3)?, state: r.get(4)?, size: r.get(5)? })
            })
        });
        Ok(read.await?)
    }

    /// `d.id` is ignored: it gets the next.
    pub async fn add_download(&self, d: Download) -> Result<i64> {
        let sql = "INSERT INTO downloads (name, file, site, state, size) VALUES (?1, ?2, ?3, ?4, ?5)";
        Ok(self.account().store().write(move |tx| tx.insert(sql, params![d.name, d.file, d.site, d.state, d.size])).await?)
    }

    pub async fn remove_downloads(&self, ids: Vec<i64>) -> Result<()> {
        let store = self.account().store().clone();
        store.write(move |tx| ids.iter().try_for_each(|id| tx.run("DELETE FROM downloads WHERE id = ?1", [id]).map(drop))).await?;
        Ok(store.scrub().await?)
    }

    // MARK: Settings

    /// Each as JSON.
    pub async fn settings(&self) -> Result<Vec<Named>> {
        let read = self.engine(Part::Settings).store().read(|db| {
            db.query("SELECT id, value FROM settings WHERE value IS NOT NULL ORDER BY id", (), |r| Ok(Named { name: r.get(0)?, value: r.get(1)? }))
        });
        Ok(read.await?)
    }

    pub async fn set_settings(&self, all: Vec<Named>) -> Result<()> {
        self.engine(Part::Settings)
            .write(move |tx| all.into_iter().try_for_each(|n| tx.insert("settings", &n.name, [("value", n.value.into())]).map(drop)))
            .await
    }

    /// The picture chosen for new tabs, once it's on this device.
    pub async fn new_tab_image(&self) -> Result<Option<PathBuf>> {
        let sync = self.engine(Part::Settings);
        let hash = sync.store().read(|db| db.one("SELECT file FROM settings WHERE id = 'newTabImage'", (), |r| r.get::<_, Option<String>>(0))).await?;
        Ok(match hash.flatten() {
            Some(h) => match sync.file(&h).await? {
                FileState::Here(p) => Some(p),
                _ => None,
            },
            None => None,
        })
    }

    pub async fn set_new_tab_image(&self, bytes: Option<Vec<u8>>) -> Result<()> {
        let sync = self.engine(Part::Settings);
        let hash = match bytes {
            Some(b) => Some(sync.add_bytes(b).await?),
            None => None,
        };
        sync.write(move |tx| tx.insert("settings", "newTabImage", [("file", hash.into())]).map(drop)).await
    }

    // MARK: Open tabs

    /// This device's tabs, for the others. Says nothing when nothing changed, but once a day, so
    /// that they know it's still in use.
    pub async fn show_tabs(&self, me: Device) -> Result<()> {
        if !self.is_on(Part::Tabs) {
            return Ok(());
        }
        let store = self.account();
        let id = me.id.clone();
        let held = store
            .store()
            .read(move |db| db.one("SELECT name, tabs, at FROM devices WHERE id = ?1", [id], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?))))
            .await?;
        if held.is_some_and(|(name, tabs, at): (String, String, i64)| name == me.name && tabs == me.tabs && me.at - at < 86_400_000) {
            return Ok(());
        }
        store
            .write_quietly(move |tx| tx.insert("devices", &me.id, [("name", me.name.into()), ("tabs", me.tabs.into()), ("at", me.at.into())]).map(drop))
            .await
    }

    pub async fn devices(&self) -> Result<Vec<Device>> {
        if !self.is_on(Part::Tabs) {
            return Ok(vec![]);
        }
        let read = self.account().store().read(|db| {
            db.query("SELECT id, ifnull(name, ''), ifnull(tabs, '[]'), ifnull(at, 0) FROM devices ORDER BY at DESC", (), |r| {
                Ok(Device { id: r.get(0)?, name: r.get(1)?, tabs: r.get(2)?, at: r.get(3)? })
            })
        });
        Ok(read.await?)
    }

    // MARK: Userscripts

    pub async fn scripts(&self) -> Result<Vec<Script>> {
        let read = self.engine(Part::Userscripts).store().read(|db| {
            let mut all = db.query(
                "SELECT id, ifnull(enabled, 1), installURL, ifnull(edited, 0), ifnull(installed, 0), ifnull(updated, 0) FROM scripts ORDER BY installed, id",
                (),
                |r| Ok(Script { id: r.get(0)?, enabled: r.get(1)?, install_url: r.get(2)?, edited: r.get(3)?, installed: r.get(4)?, updated: r.get(5)?, files: vec![] }),
            )?;
            for s in &mut all {
                let sql = "SELECT kind, name, text FROM scriptFiles WHERE id > ?1 AND id < ?2 ORDER BY kind, name, part";
                let parts = db.query(sql, [format!("{}/", s.id), format!("{}0", s.id)], |r| Ok(ScriptFile { kind: r.get(0)?, name: r.get(1)?, text: r.get(2)? }))?;
                for p in parts {
                    match s.files.last_mut() {
                        Some(f) if (&f.kind, &f.name) == (&p.kind, &p.name) => f.text += &p.text,
                        _ => s.files.push(p),
                    }
                }
            }
            Ok(all)
        });
        Ok(read.await?)
    }

    /// A new script, or all of a changed one but its values.
    pub async fn put_script(&self, s: Script) -> Result<()> {
        self.engine(Part::Userscripts).write(move |tx| put_script(tx, &s)).await
    }

    pub async fn remove_script(&self, id: String) -> Result<()> {
        self.engine(Part::Userscripts)
            .write(move |tx| {
                tx.clear_under("scriptFiles", &id)?;
                tx.clear_under("scriptValues", &id)?;
                tx.erase("scripts", &id).map(drop)
            })
            .await
    }

    pub async fn script_values(&self, script: String) -> Result<Vec<Named>> {
        let read = self.engine(Part::Userscripts).store().read(move |db| {
            let sql = "SELECT name, text FROM scriptValues WHERE id > ?1 AND id < ?2 ORDER BY name, part";
            let mut all: Vec<Named> = vec![];
            for (name, text) in db.query(sql, [format!("{script}/"), format!("{script}0")], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))? {
                match all.last_mut() {
                    Some(n) if n.name == name => n.value += &text,
                    _ => all.push(Named { name, value: text }),
                }
            }
            Ok(all)
        });
        Ok(read.await?)
    }

    /// Values set, and those taken out. They go to other devices with the next thing that does: a
    /// script may set one all day long.
    pub async fn set_script_values(&self, script: String, set: Vec<Named>, gone: Vec<String>) -> Result<()> {
        self.engine(Part::Userscripts).write_quietly(move |tx| set_values(tx, &script, &set, &gone)).await
    }

    // MARK: Being told

    /// Waits for what other devices change.
    pub fn changes(&self) -> Changes {
        let table = |t: &str| {
            // `_s` is the engine's own column: it's another with every change.
            let q = Query::new(&format!("SELECT id, _s FROM {t}"), []).key("id").oldest("id");
            View::new(q, Window::At { offset: 0, limit: 1024 })
        };
        let live = self.account().store().live([table("devices"), table("settings"), table("scripts"), table("scriptValues")]);
        Changes(tokio::sync::Mutex::new(live))
    }
}

pub struct Changes(tokio::sync::Mutex<aza_store::Live>);

impl Changes {
    /// The parts something changed in, this device's own changes included. None once it's over.
    pub async fn next(&self) -> Option<Vec<Part>> {
        let mut live = self.0.lock().await;
        loop {
            match live.next().await? {
                Ok(u) => {
                    let mut parts: Vec<Part> =
                        u.changes.iter().map(|c| [Part::Tabs, Part::Settings, Part::Userscripts, Part::Userscripts][c.view]).collect();
                    parts.dedup();
                    return Some(parts);
                }
                Err(aza_store::Error::Closed) => return None,
                Err(_) => tokio::time::sleep(std::time::Duration::from_secs(1)).await,
            }
        }
    }
}

pub(crate) fn put_script(tx: &SyncTx<'_>, s: &Script) -> Result<()> {
    tx.insert(
        "scripts",
        &s.id,
        [
            ("enabled", s.enabled.into()),
            ("installURL", s.install_url.clone().into()),
            ("edited", s.edited.into()),
            ("installed", s.installed.into()),
            ("updated", s.updated.into()),
        ],
    )?;
    let mut old: HashSet<String> = under(tx.store()?, "scriptFiles", &s.id)?.into_iter().collect();
    for f in &s.files {
        for (part, text) in chunks(&f.text) {
            let id = file_id(&s.id, &f.kind, &f.name, part);
            tx.insert("scriptFiles", &id, [("kind", f.kind.as_str().into()), ("name", f.name.as_str().into()), ("part", part.into()), ("text", text.into())])?;
            old.remove(&id);
        }
    }
    old.iter().try_for_each(|id| tx.erase("scriptFiles", id).map(drop))
}

pub(crate) fn set_values(tx: &SyncTx<'_>, script: &str, set: &[Named], gone: &[String]) -> Result<()> {
    let held: HashSet<String> = under(tx.store()?, "scriptValues", script)?.into_iter().collect();
    // What's left of a longer value there was.
    let rest = |name: &str, from: i64| (from..).map(|n| value_id(script, name, n)).take_while(|id| held.contains(id)).collect::<Vec<_>>();
    for n in set {
        let mut parts = 0;
        for (part, text) in chunks(&n.value) {
            let fields: [(&str, Value); 3] = [("name", n.name.as_str().into()), ("part", part.into()), ("text", text.into())];
            tx.insert("scriptValues", &value_id(script, &n.name, part), fields)?;
            parts = part + 1;
        }
        rest(&n.name, parts).iter().try_for_each(|id| tx.erase("scriptValues", id).map(drop))?;
    }
    gone.iter().flat_map(|n| rest(n, 0)).try_for_each(|id| tx.erase("scriptValues", &id).map(drop))
}

/// Whether an error is of a disk or a lock, so that trying again later may work.
pub(crate) fn passing(e: &std::io::Error) -> Error {
    Error::App(format!("can't be read now: {}", e.kind()))
}
