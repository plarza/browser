//! What Swift calls. Everything that answers at once reads memory only.

use std::path::PathBuf;
use std::sync::Arc;

use aza_sync_swift::SyncCore;

use crate::history::{History, Kind};
use crate::index::{Completion, Visit};
use crate::records::{Changes, Device, Download, Named, Records, Script};
use crate::schema::Part;

#[derive(Debug, thiserror::Error, uniffi::Error)]
#[uniffi(flat_error)]
pub enum RecordsError {
    /// The disk is full, or busy: the same again may work later.
    #[error("{0}")]
    Later(aza_sync::Error),
    #[error("{0}")]
    Records(aza_sync::Error),
}

impl From<aza_sync::Error> for RecordsError {
    fn from(e: aza_sync::Error) -> Self {
        if crate::history::later(&e) { RecordsError::Later(e) } else { RecordsError::Records(e) }
    }
}

type Result<T> = std::result::Result<T, RecordsError>;

#[derive(uniffi::Object)]
pub struct BrowserRecords {
    records: Arc<Records>,
    history: Arc<History>,
}

#[uniffi::export(async_runtime = "tokio")]
impl BrowserRecords {
    /// `folder`: the app's own. None keeps everything in memory.
    #[uniffi::constructor]
    pub fn open(folder: Option<String>) -> Arc<BrowserRecords> {
        let records = Records::open(folder.map(PathBuf::from));
        Arc::new(BrowserRecords { history: History::new(records.clone()), records })
    }

    /// Before anything but History is asked for. `last_synced`: when a version before this one
    /// last reached the account, in milliseconds since 1970.
    pub async fn start(&self, last_synced: i64) -> Result<()> {
        Ok(self.records.start(last_synced).await?)
    }

    pub async fn load_history(&self, last_synced: i64) -> Result<()> {
        Ok(self.history.load(last_synced).await?)
    }

    // MARK: The account

    /// The engine of the account's records, for `AzaSync(core:)`.
    pub fn sync(&self) -> Arc<SyncCore> {
        SyncCore::of(self.records.account())
    }

    /// Before connecting. True when the records moved to a new store: take `sync()` again.
    pub async fn belong_to(&self, identity: String) -> Result<bool> {
        let moved = self.records.belong_to(&identity).await?;
        if moved {
            self.history.load(0).await?;
        }
        Ok(moved)
    }

    pub fn is_on(&self, part: Part) -> bool {
        self.records.is_on(part)
    }

    pub async fn turn(&self, part: Part, on: bool, me: String) -> Result<()> {
        self.records.turn(part, on, &me).await?;
        if part == Part::History {
            self.history.load(0).await?;
        }
        Ok(())
    }

    /// Whether what was here before was too damaged to open, and was set aside at this start.
    pub fn was_damaged(&self) -> bool {
        self.records.was_damaged()
    }

    pub fn changes(&self) -> Arc<ChangesCore> {
        Arc::new(ChangesCore(self.records.changes()))
    }

    // MARK: This device

    pub async fn here(&self, key: String) -> Result<Option<String>> {
        Ok(self.records.here(&key).await?)
    }

    pub fn set_here(&self, key: String, value: String) {
        self.records.set_here(&key, value);
    }

    /// Waits for the file: only for an app about to quit.
    pub fn set_here_now(&self, key: String, value: String) -> Result<()> {
        Ok(self.records.set_here_now(&key, value)?)
    }

    pub async fn downloads(&self) -> Result<Vec<Download>> {
        Ok(self.records.downloads().await?)
    }

    pub async fn add_download(&self, download: Download) -> Result<i64> {
        Ok(self.records.add_download(download).await?)
    }

    pub async fn remove_downloads(&self, ids: Vec<i64>) -> Result<()> {
        Ok(self.records.remove_downloads(ids).await?)
    }

    // MARK: Settings, tabs, userscripts

    pub async fn settings(&self) -> Result<Vec<Named>> {
        Ok(self.records.settings().await?)
    }

    pub async fn set_settings(&self, changed: Vec<Named>) -> Result<()> {
        Ok(self.records.set_settings(changed).await?)
    }

    pub async fn new_tab_image(&self) -> Result<Option<String>> {
        Ok(self.records.new_tab_image().await?.map(|p| p.to_string_lossy().into_owned()))
    }

    pub async fn set_new_tab_image(&self, bytes: Option<Vec<u8>>) -> Result<()> {
        Ok(self.records.set_new_tab_image(bytes).await?)
    }

    pub async fn show_tabs(&self, me: Device) -> Result<()> {
        Ok(self.records.show_tabs(me).await?)
    }

    pub async fn devices(&self) -> Result<Vec<Device>> {
        Ok(self.records.devices().await?)
    }

    pub async fn scripts(&self) -> Result<Vec<Script>> {
        Ok(self.records.scripts().await?)
    }

    pub async fn put_script(&self, script: Script) -> Result<()> {
        Ok(self.records.put_script(script).await?)
    }

    pub async fn remove_script(&self, id: String) -> Result<()> {
        Ok(self.records.remove_script(id).await?)
    }

    pub async fn script_values(&self, script: String) -> Result<Vec<Named>> {
        Ok(self.records.script_values(script).await?)
    }

    pub async fn set_script_values(&self, script: String, set: Vec<Named>, gone: Vec<String>) -> Result<()> {
        Ok(self.records.set_script_values(script, set, gone).await?)
    }

    // MARK: History

    pub fn history_is_loaded(&self) -> bool {
        self.history.is_loaded()
    }

    /// Answers once History is another than at `seen`: loaded, or changed by another device.
    pub async fn history_after(&self, seen: u64) -> u64 {
        let mut v = self.history.versions();
        v.wait_for(|v| *v > seen).await.map_or(seen, |v| *v)
    }

    pub fn complete(&self, typed: String, limit: u32, today: f64) -> Completion {
        self.history.complete(&typed, limit as usize, today)
    }

    pub fn suggest(&self, after: Option<String>, besides: Vec<String>, slot: i64, limit: u32, today: f64) -> Vec<Visit> {
        self.history.suggest(after.as_deref(), &besides, slot, limit as usize, today)
    }

    pub fn search(&self, query: String, limit: u32) -> Vec<Visit> {
        self.history.search(&query, limit as usize)
    }

    /// Every page found, the latest first: place and stamp (`UInt32`), last visit (`Double`), little end first.
    pub fn listing(&self, query: String) -> Vec<u8> {
        self.history.listing(&query)
    }

    /// The page at a place of a listing.
    pub fn page_at(&self, place: u32) -> Option<Visit> {
        self.history.at(place)
    }

    /// Empty if the page has none; nothing if it isn't in History.
    pub fn title(&self, url: String) -> Option<String> {
        self.history.title(&url)
    }

    pub fn knows(&self, host: String) -> bool {
        self.history.knows(&host)
    }

    pub fn visited(&self, url: String, kind: Kind, today: f64) {
        self.history.visited(&url, kind, today);
    }

    pub fn redirected(&self, url: String, today: f64) {
        self.history.redirected(&url, today);
    }

    pub fn titled(&self, url: String, title: String) {
        self.history.titled(&url, &title);
    }

    pub fn picked(&self, url: String, input: String, today: f64) {
        self.history.picked(&url, &input, today);
    }

    pub fn opened(&self, url: String, after: Option<String>, slot: i64, today: f64) {
        self.history.opened(&url, after.as_deref(), slot, today);
    }

    /// Forgotten at once by everything that asks here.
    pub fn remove(&self, url: String) {
        self.history.remove(&url);
    }

    pub fn clear(&self) {
        self.history.clear();
    }

    /// Answers once nothing removed or cleared before is left in this device's files.
    pub async fn erased(&self) -> Result<()> {
        Ok(self.history.erased().await?)
    }
}

#[derive(uniffi::Object)]
pub struct ChangesCore(Changes);

#[uniffi::export(async_runtime = "tokio")]
impl ChangesCore {
    pub async fn next(&self) -> Option<Vec<Part>> {
        self.0.next().await
    }
}
