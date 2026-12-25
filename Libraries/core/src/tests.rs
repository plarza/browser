//! Whole devices, their files on a disk and a node in memory between them. All data is invented.

use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::Duration;

use aza_store::rusqlite::{Connection, params};
use aza_sync::fake::{Client, Node};
use serde_json::json;

use crate::history::{History, Kind};
use crate::index::Visit;
use crate::records::{Device as Tabs, Named, Records, Script, ScriptFile};
use crate::schema::Part;
use crate::{ms, today};

struct Folder(PathBuf);

impl Folder {
    fn new() -> Folder {
        static N: AtomicU64 = AtomicU64::new(0);
        let p = std::env::temp_dir().join(format!("browser-core-{}-{}", std::process::id(), N.fetch_add(1, Ordering::Relaxed)));
        std::fs::create_dir_all(&p).unwrap();
        Folder(p)
    }
    fn put(&self, name: &str, data: impl AsRef<[u8]>) {
        let p = self.0.join(name);
        std::fs::create_dir_all(p.parent().unwrap()).unwrap();
        std::fs::write(p, data).unwrap();
    }
    fn copy(&self) -> Folder {
        fn all(from: &Path, to: &Path) {
            std::fs::create_dir_all(to).unwrap();
            for f in std::fs::read_dir(from).unwrap().flatten() {
                let to = to.join(f.file_name());
                if f.path().is_dir() { all(&f.path(), &to) } else { let _ = std::fs::copy(f.path(), to).unwrap(); }
            }
        }
        let f = Folder::new();
        all(&self.0, &f.0);
        f
    }
    /// Every file in it that holds these bytes.
    fn holding(&self, word: &str) -> Vec<PathBuf> {
        fn look(at: &Path, word: &[u8], out: &mut Vec<PathBuf>) {
            for f in std::fs::read_dir(at).unwrap().flatten().map(|f| f.path()) {
                if f.is_dir() {
                    look(&f, word, out);
                } else if memchr::memmem::find(&std::fs::read(&f).unwrap(), word).is_some() {
                    out.push(f);
                }
            }
        }
        let mut out = vec![];
        look(&self.0, word.as_bytes(), &mut out);
        out
    }
}

impl Drop for Folder {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

struct Device {
    records: Arc<Records>,
    history: Arc<History>,
    log: Client,
}

impl Device {
    async fn open(folder: &Folder, node: &Node, id: u8) -> Device {
        let records = Records::open(Some(folder.0.clone()));
        let history = History::new(records.clone());
        records.start(0).await.unwrap();
        history.load(0).await.unwrap();
        Device { records, history, log: node.client(id) }
    }

    async fn sync(&self) {
        self.settled().await;
        self.records.account().sync(&self.log).await.unwrap();
        assert_eq!(self.records.account().status().problem, None);
        self.settled().await;
    }

    /// Until memory and the store agree, as they do a moment after every change.
    async fn settled(&self) {
        for _ in 0..200 {
            let sync = self.records.engine(Part::History);
            sync.store().write(|_| Ok(())).await.unwrap();
            let rows = sync.store().read(|db| {
                db.query("SELECT url, ifnull(title, ''), visits, last FROM pages ORDER BY last DESC, url", (), |r| {
                    Ok(Visit { url: r.get(0)?, title: r.get(1)?, visits: r.get(2)?, last: r.get(3)? })
                })
            });
            if self.history.is_loaded() && rows.await.unwrap() == self.history.search("", 1 << 20) {
                return;
            }
            tokio::time::sleep(Duration::from_millis(16)).await;
        }
        panic!("memory and the store never agreed");
    }

    fn urls(&self) -> Vec<String> {
        let mut all: Vec<String> = self.history.search("", 1 << 20).into_iter().map(|v| v.url).collect();
        all.sort();
        all
    }

    async fn close(self) {
        self.settled().await;
        self.records.account().store().close().await.unwrap();
    }
}

fn node() -> Node {
    Node::new(ms() as u64, 1 << 23)
}

const SECRET: &str = "https://secret-lantern.example/private/road";

#[tokio::test(flavor = "multi_thread")]
async fn an_erased_address_is_gone_from_every_file_and_every_device() {
    let (a, b, node) = (Folder::new(), Folder::new(), node());
    old_files(&a.0, true);
    let (one, two) = (Device::open(&a, &node, 1).await, Device::open(&b, &node, 2).await);
    for d in [&one, &two] {
        d.history.visited(SECRET, Kind::Typed, today());
        d.history.visited("https://kept.example/", Kind::Link, today());
        d.history.titled(SECRET, "The secret lantern");
        d.history.picked(SECRET, "secret-lan", today());
        d.history.opened(SECRET, None, 9, today());
    }
    for d in [&one, &two, &one, &two] {
        d.sync().await;
    }
    assert_eq!(two.history.search("lantern", 8)[0].visits, 2 + 7);
    assert!(!a.holding("secret-lan").is_empty() && !b.holding("secret-lan").is_empty());

    // An open tab's address is kept as long as it's open: his is somewhere else by now.
    for d in [&one, &two] {
        d.records.set_here_now("tabs", "{}".into()).unwrap();
    }
    one.history.remove(SECRET);
    one.history.erased().await.unwrap();
    assert_eq!(a.holding("secret-lan"), Vec::<PathBuf>::new());
    assert_eq!(a.holding("secret lantern"), Vec::<PathBuf>::new());
    assert!(one.history.search("lantern", 8).is_empty() && !one.history.knows("secret-lantern.example"));

    one.sync().await;
    two.sync().await;
    two.records.account().store().scrub().await.unwrap();
    assert!(two.history.search("lantern", 8).is_empty());
    assert!(two.history.suggest(None, &[], 9, 8, today()).iter().all(|v| v.url != SECRET));
    assert_eq!(b.holding("secret-lan"), Vec::<PathBuf>::new());

    // Gone to again, it's a new page.
    two.history.visited(SECRET, Kind::Link, today());
    two.sync().await;
    one.sync().await;
    assert_eq!(one.history.search("lantern", 8).iter().map(|v| v.visits).collect::<Vec<_>>(), [1]);

    one.history.clear();
    one.history.erased().await.unwrap();
    one.sync().await;
    two.sync().await;
    two.records.account().store().scrub().await.unwrap();
    for f in [&a, &b] {
        assert_eq!((f.holding("secret-lan"), f.holding("kept.example")), (vec![], vec![]));
    }
    assert_eq!((one.history.count(), two.history.count()), (0, 0));
}

#[tokio::test(flavor = "multi_thread")]
async fn history_is_there_after_a_start_and_counts_on_two_devices_add_up() {
    let (a, b, node) = (Folder::new(), Folder::new(), node());
    let one = Device::open(&a, &node, 1).await;
    for _ in 0..3 {
        one.history.visited("https://both.example/", Kind::Link, today());
    }
    one.history.titled("https://both.example/", "Both");
    one.close().await;
    let (one, two) = (Device::open(&a, &node, 1).await, Device::open(&b, &node, 2).await);
    two.history.visited("https://both.example/", Kind::Link, today());
    for d in [&one, &two, &one] {
        d.sync().await;
    }
    for d in [&one, &two] {
        let v = d.history.search("both", 8);
        assert_eq!((v.len(), v[0].visits, v[0].title.as_str()), (1, 4, "Both"));
        assert_eq!(d.history.complete("bo", 8, today()).fill.as_deref(), Some("both.example"));
    }
}

/// What a version before this one left: 300 pages, one of them visited 7 times.
fn old_files(at: &Path, removed: bool) {
    let folder = Folder(at.to_owned());
    let db = Connection::open(at.join("history.db")).unwrap();
    db.execute_batch(
        "CREATE TABLE visits(id INTEGER PRIMARY KEY, url TEXT NOT NULL UNIQUE, title TEXT NOT NULL DEFAULT '', bare TEXT NOT NULL,
           ltitle TEXT NOT NULL DEFAULT '', words TEXT NOT NULL, host TEXT NOT NULL, site TEXT NOT NULL, count INTEGER NOT NULL DEFAULT 1,
           last REAL NOT NULL, frecency REAL NOT NULL);
         CREATE TABLE picks(input TEXT NOT NULL, url TEXT NOT NULL, uses REAL NOT NULL, day REAL NOT NULL, PRIMARY KEY(input, url)) WITHOUT ROWID;
         CREATE TABLE openings(site TEXT NOT NULL, slot INTEGER NOT NULL, after TEXT NOT NULL, uses REAL NOT NULL, day REAL NOT NULL, PRIMARY KEY(site, slot, after)) WITHOUT ROWID;
         BEGIN;",
    )
    .unwrap();
    let day = today() - 3.0;
    let add = "INSERT INTO visits(url, title, bare, words, host, site, count, last, frecency) VALUES (?1, ?2, '', '', '', '', ?3, ?4, ?5)";
    for n in 0..299 {
        db.execute(add, params![format!("https://old{n}.example/page"), format!("Old page {n}"), 1, (day - f64::from(n)) * 86_400.0, day]).unwrap();
    }
    db.execute(add, params![SECRET, "", 7, day * 86_400.0, day]).unwrap();
    db.execute("INSERT INTO picks VALUES ('ol', 'https://old3.example/page', 2.5, ?1)", [day]).unwrap();
    db.execute("INSERT INTO openings VALUES ('old3.example', 9, '', 4.0, ?1)", [day]).unwrap();
    db.execute_batch("COMMIT").unwrap();
    if removed {
        folder.put("history-removed.json", json!({"pages": {"https://gone.example/": day}, "cleared": 0}).to_string());
    }
    folder.put("tabs.json", json!({"tabs": [{"url": SECRET, "jar": "6E9C3F0A-0000-4000-8000-000000000001"}, {"url": "https://old1.example/page"}], "selected": 1}).to_string());
    folder.put("downloads.json", json!([{"name": "b.pdf", "file": "file:///b.pdf", "site": "b.example", "state": "finished", "size": 12},
        {"name": "a.zip", "file": "file:///a.zip", "site": "a.example", "state": "failed", "size": 3}]).to_string());
    folder.put("settings.json", json!({"searchTemplate": "https://search.example/?q=%s", "whitelist": ["home.example"], "fillBlur": 6.5}).to_string());
    folder.put("newtab-image", "a picture");
    folder.put("Userscripts/s1.json", script("s1", "// one", 7e8).to_string());
    folder.put("Userscripts/s1.values.json", json!({"count": "3", "long": "x".repeat(1 << 20)}).to_string());
    std::mem::forget(folder);
}

fn script(id: &str, source: &str, installed: impl Into<serde_json::Value>) -> serde_json::Value {
    let installed = installed.into();
    json!({"id": id, "source": source, "enabled": false, "edited": true, "requires": {"https://lib.example/a.js": "/* lib */"},
        "resources": {"icon": {"url": "https://lib.example/i.png", "mime": "image/png", "data": "AAAA"}}, "installed": installed, "updated": installed})
}

async fn has_all_of_it(d: &Device) {
    assert_eq!(d.history.count(), 300);
    let v = &d.history.search("secret-lantern", 8)[0];
    assert_eq!(v.visits, 7);
    assert_eq!(d.history.complete("ol", 8, today()).pages[0].url, "https://old3.example/page");
    assert_eq!(d.history.suggest(None, &[], 9, 1, today())[0].url, "https://old3.example/page");
    let settings = d.records.settings().await.unwrap();
    assert!(settings.contains(&Named { name: "searchTemplate".into(), value: "\"https://search.example/?q=%s\"".into() }));
    assert_eq!(std::fs::read(d.records.new_tab_image().await.unwrap().unwrap()).unwrap(), b"a picture");
    let s = &d.records.scripts().await.unwrap()[0];
    assert_eq!((s.id.as_str(), s.enabled, s.edited, s.installed), ("s1", false, true, (700_000_000i64 + 978_307_200) * 1000));
    let file = |k: &str| s.files.iter().find(|f| f.kind == k).unwrap().text.clone();
    assert_eq!((file("source"), file("require")), ("// one".into(), "/* lib */".into()));
    assert!(file("resource").contains("image/png"));
    let values = d.records.script_values("s1".into()).await.unwrap();
    assert_eq!(values.iter().map(|v| (v.name.as_str(), v.value.len())).collect::<Vec<_>>(), [("count", 1), ("long", 1 << 20)]);
}

async fn has_its_own(d: &Device) {
    assert!(d.records.here("tabs").await.unwrap().unwrap().contains("6E9C3F0A"));
    let names: Vec<String> = d.records.downloads().await.unwrap().into_iter().map(|d| d.name).collect();
    assert_eq!(names, ["b.pdf", "a.zip"]);
}

#[tokio::test(flavor = "multi_thread")]
async fn what_the_old_version_left_comes_over_once() {
    let (a, node) = (Folder::new(), node());
    old_files(&a.0, true);
    let d = Device::open(&a, &node, 1).await;
    has_all_of_it(&d).await;
    has_its_own(&d).await;
    d.history.visited(SECRET, Kind::Link, today());
    d.close().await;
    // Again, with the old files still there.
    let d = Device::open(&a, &node, 1).await;
    assert_eq!(d.history.search("secret-lantern", 8)[0].visits, 8);
    assert_eq!(d.records.downloads().await.unwrap().len(), 2);
    // And on to a device that never had them.
    let b = Folder::new();
    let e = Device::open(&b, &node, 2).await;
    d.sync().await;
    e.sync().await;
    assert_eq!((e.history.count(), e.history.search("secret-lantern", 8)[0].visits), (300, 8));
}

#[tokio::test(flavor = "multi_thread")]
async fn the_same_history_from_files_and_items_is_one() {
    let (a, node) = (Folder::new(), node());
    old_files(&a.0, true);
    let day = today() - 3.0;
    // What it had synced: one page as it is here, and one visited less then.
    let visits = json!([{"url": SECRET, "title": "", "count": 7, "last": day * 86_400.0, "frecency": day},
        {"url": "https://old1.example/page", "title": "Old page 1", "count": 1, "last": (day - 1.0) * 86_400.0, "frecency": day},
        {"url": "https://elsewhere.example/", "title": "Elsewhere", "count": 2, "last": (day - 9.0) * 86_400.0, "frecency": day},
        {"url": "https://gone.example/", "title": "", "count": 2, "last": (day - 9.0) * 86_400.0, "frecency": day}]);
    node.item("history/2026-12", visits.to_string().as_bytes());
    node.item("history/removed", json!({"pages": {"https://gone.example/": day}, "cleared": 0}).to_string().as_bytes());
    node.item("history/picks", json!({"picks": [{"input": "ol", "url": "https://old3.example/page", "uses": 2.5, "day": day}], "openings": []}).to_string().as_bytes());
    node.item("settings", json!({"searchTemplate": "https://other.example/?q=%s", "fill": true}).to_string().as_bytes());
    node.item("userscripts/s2", json!({"script": script("s2", "// two", "2024-02-29T23:59:59Z"), "values": {"k": "1"}}).to_string().as_bytes());
    node.item("tabs/other", json!({"id": "other", "name": "Phone", "tabs": [{"url": "https://t.example/"}], "at": "2026-12-20T10:00:00Z"}).to_string().as_bytes());
    let b = Folder::new();
    let (one, two) = (Device::open(&a, &node, 1).await, Device::open(&b, &node, 2).await);
    for d in [&two, &one, &two, &one] {
        d.sync().await;
    }
    for d in [&one, &two] {
        assert_eq!(d.history.count(), 301);
        assert_eq!(d.history.search("secret-lantern", 8)[0].visits, 7);
        assert!(!d.history.knows("gone.example"));
        // This one never synced its settings: the account's stand, and its own fill the gaps.
        let settings = d.records.settings().await.unwrap();
        let get = |k: &str| settings.iter().find(|n| n.name == k).map(|n| n.value.clone());
        assert_eq!(get("searchTemplate").as_deref(), Some("\"https://other.example/?q=%s\""));
        assert_eq!((get("fill").as_deref(), get("fillBlur").as_deref()), (Some("true"), Some("6.5")));
        let scripts = d.records.scripts().await.unwrap();
        assert_eq!(scripts.iter().map(|s| s.id.as_str()).collect::<Vec<_>>(), ["s1", "s2"]);
        assert_eq!(scripts[1].installed, 1_709_251_199_000);
        assert_eq!(d.records.devices().await.unwrap()[0].name, "Phone");
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn damaged_files_cost_only_themselves() {
    let (a, node) = (Folder::new(), node());
    old_files(&a.0, true);
    let whole = std::fs::read(a.0.join("history.db")).unwrap();
    let mut db = whole.clone();
    // A page from the middle of the visits.
    let at = memchr::memmem::find(&db, b"Old page 200").unwrap() / 4096 * 4096;
    db[at..at + 4096].fill(0xA5);
    a.put("history.db", &db);
    a.put("tabs.json", "{\"tabs\": [");
    a.put("downloads.json", "");
    a.put("Userscripts/s2.json", "nonsense");
    let d = Device::open(&a, &node, 1).await;
    let n = d.history.count();
    assert!((50..300).contains(&n), "{n}");
    assert_eq!(d.records.here("tabs").await.unwrap(), None);
    assert_eq!(d.records.scripts().await.unwrap().len(), 1);
    assert_eq!(d.records.settings().await.unwrap().len(), 3);

    // Not a database at all.
    let b = Folder::new();
    old_files(&b.0, true);
    b.put("history.db", "nothing like one");
    let d = Device::open(&b, &node, 2).await;
    assert_eq!(d.history.count(), 0);
    has_its_own(&d).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn an_import_stopped_at_any_step_is_finished_at_the_next_start() {
    let (a, node) = (Folder::new(), node());
    old_files(&a.0, true);
    for step in 0..3 {
        let f = a.copy();
        // The app is killed after so many steps: the store is left as it is, never closed.
        let records = Records::open(Some(f.0.clone()));
        if step == 1 {
            crate::import::here(&records.account(), &f.0).await.unwrap();
        } else if step == 2 {
            records.start(0).await.unwrap();
        } else {
            records.account().ready().await.unwrap();
        }
        let g = f.copy();
        let d = Device::open(&g, &node, 1).await;
        has_all_of_it(&d).await;
        has_its_own(&d).await;
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_part_turned_off_stays_here_and_comes_together_again() {
    let (a, b, node) = (Folder::new(), Folder::new(), node());
    let (one, two) = (Device::open(&a, &node, 1).await, Device::open(&b, &node, 2).await);
    for url in ["https://shared.example/", "https://dropped.example/"] {
        one.history.visited(url, Kind::Link, today());
    }
    one.sync().await;
    two.sync().await;
    one.records.turn(Part::History, false, "one").await.unwrap();
    one.history.load(0).await.unwrap();
    assert_eq!(one.urls(), ["https://dropped.example/", "https://shared.example/"]);
    one.history.visited("https://shared.example/", Kind::Link, today());
    one.history.visited("https://alone.example/", Kind::Link, today());
    one.history.remove("https://dropped.example/");
    one.history.erased().await.unwrap();
    assert_eq!(a.holding("dropped.example"), Vec::<PathBuf>::new());
    two.history.visited("https://shared.example/", Kind::Link, today());
    two.history.visited("https://two.example/", Kind::Link, today());
    for d in [&one, &two, &one] {
        d.sync().await;
    }
    assert_eq!(one.urls(), ["https://alone.example/", "https://shared.example/"]);
    // Erased is erased, off or not.
    assert_eq!(two.urls(), ["https://shared.example/", "https://two.example/"]);

    // It's still off after a start.
    one.close().await;
    let one = Device::open(&a, &node, 1).await;
    assert!(!one.records.is_on(Part::History) && one.history.count() == 2);
    one.records.turn(Part::History, true, "one").await.unwrap();
    one.history.load(0).await.unwrap();
    for (n, d) in [&one, &two, &one].into_iter().enumerate() {
        d.sync().await;
        assert_eq!((n, d.urls()), (n, ["https://alone.example/", "https://shared.example/", "https://two.example/"].map(String::from).to_vec()));
    }
    for d in [&one, &two] {
        assert_eq!(d.history.search("shared", 8)[0].visits, 3);
    }

    // Tabs: off, the others don't show them.
    let tabs = |n: &str| Tabs { id: n.into(), name: n.into(), tabs: "[]".into(), at: ms() };
    one.records.show_tabs(tabs("one")).await.unwrap();
    one.sync().await;
    two.sync().await;
    assert_eq!(two.records.devices().await.unwrap().len(), 1);
    one.records.turn(Part::Tabs, false, "one").await.unwrap();
    one.records.show_tabs(tabs("one")).await.unwrap();
    one.sync().await;
    two.sync().await;
    assert_eq!(two.records.devices().await.unwrap().len(), 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn another_account_gets_a_store_of_its_own_with_everything_in_it() {
    let (a, node) = (Folder::new(), node());
    old_files(&a.0, true);
    let d = Device::open(&a, &node, 1).await;
    assert!(!d.records.belong_to("first").await.unwrap());
    assert!(!d.records.belong_to("first").await.unwrap());
    d.sync().await;
    assert!(d.records.belong_to("second").await.unwrap());
    d.history.load(0).await.unwrap();
    has_all_of_it(&d).await;
    has_its_own(&d).await;
    let (other, b) = (self::node(), Folder::new());
    let e = Device::open(&b, &other, 2).await;
    // Files go too, which a round of records alone doesn't do.
    d.records.account().once("second", other.client(1)).await.unwrap();
    e.records.account().once("second", other.client(2)).await.unwrap();
    e.settled().await;
    assert_eq!(e.history.count(), 300);
    assert_eq!(std::fs::read(e.records.new_tab_image().await.unwrap().unwrap()).unwrap(), b"a picture");
    // Cut short before the copy was whole, the old one stays.
    std::fs::create_dir_all(a.0.join("Records.next")).unwrap();
    d.close().await;
    let d = Device::open(&a, &other, 1).await;
    has_all_of_it(&d).await;
    assert!(!a.0.join("Records.next").exists());
}

#[tokio::test(flavor = "multi_thread")]
async fn a_script_of_any_length_changes_whole() {
    let (a, b, node) = (Folder::new(), Folder::new(), node());
    let (one, two) = (Device::open(&a, &node, 1).await, Device::open(&b, &node, 2).await);
    let file = |kind: &str, text: String| ScriptFile { kind: kind.into(), name: String::new(), text };
    let long: String = "Größe ".repeat(300_000);
    let mut s = Script { id: "s".into(), enabled: true, files: vec![file("source", long.clone())], ..Script::default() };
    one.records.put_script(s.clone()).await.unwrap();
    let value = |v: &str| Named { name: "v".into(), value: v.into() };
    one.records.set_script_values("s".into(), vec![value(&long), Named { name: "w".into(), value: "1".into() }], vec![]).await.unwrap();
    one.sync().await;
    two.sync().await;
    assert_eq!(two.records.scripts().await.unwrap(), [s.clone()]);
    assert_eq!(two.records.script_values("s".into()).await.unwrap()[0], value(&long));
    s.files = vec![file("require", "short".into()), file("source", "short".into())];
    two.records.put_script(s.clone()).await.unwrap();
    two.records.set_script_values("s".into(), vec![value("short")], vec!["w".into()]).await.unwrap();
    two.sync().await;
    one.sync().await;
    assert_eq!(one.records.scripts().await.unwrap(), [s]);
    assert_eq!(one.records.script_values("s".into()).await.unwrap(), [value("short")]);
    one.records.remove_script("s".into()).await.unwrap();
    one.sync().await;
    two.sync().await;
    assert!(two.records.scripts().await.unwrap().is_empty() && two.records.script_values("s".into()).await.unwrap().is_empty());
}

/// `cargo test --release -- --ignored --nocapture`: what a keystroke costs.
#[test]
#[ignore]
fn speed() {
    use crate::index::{Index, Row};
    for n in [20_000u32, 100_000] {
        let rows = (0..n).map(|i| Row {
            url: format!("https://site{}.example/section/{}/article-{i}?page={}", i % 997, i % 31, i % 7),
            title: format!("Article {i} about subject {} and its {} parts", i % 113, i % 17),
            visits: 1,
            last: f64::from(i),
            frecency: today() - f64::from(i % 4000) / 10.0,
        });
        let i = Index::from(rows);
        for q in ["s", "si", "site9", "article subject", "site9.example/section/3", "nothing like it"] {
            let mut took: Vec<_> = (0..101)
                .map(|_| {
                    let t = std::time::Instant::now();
                    std::hint::black_box(i.complete(q, 8, today()));
                    t.elapsed()
                })
                .collect();
            took.sort();
            println!("{n} pages, {q:?}: {:?} median, {:?} p95", took[50], took[95]);
        }
        let t = std::time::Instant::now();
        std::hint::black_box(i.search("article 77", 500));
        println!("{n} pages, history search: {:?}", t.elapsed());
        for q in ["", "article 77"] {
            let t = std::time::Instant::now();
            let all = std::hint::black_box(i.listing(q)).len() / 16;
            println!("{n} pages, all {all} of {q:?} listed: {:?}", t.elapsed());
        }
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_store_too_damaged_to_open_is_set_aside() {
    let (a, node) = (Folder::new(), node());
    old_files(&a.0, true);
    a.put("Records/store.sqlite", vec![0x5A; 1 << 16]);
    let d = Device::open(&a, &node, 1).await;
    assert!(d.records.was_damaged());
    has_all_of_it(&d).await;
    d.history.clear();
    d.history.erased().await.unwrap();
    assert!(!a.0.join("Records.damaged").exists());
}

#[tokio::test(flavor = "multi_thread")]
async fn what_a_full_disk_refused_is_written_once_there_is_room() {
    let (a, node) = (Folder::new(), node());
    let d = Device::open(&a, &node, 1).await;
    d.history.visited("https://before.example/", Kind::Link, today());
    d.settled().await;
    // SQLite's own limit stands in for the disk's.
    let pages = |n: i64| d.records.account().store().write(move |tx| tx.query(&format!("PRAGMA max_page_count = {n}"), (), |r| r.get::<_, i64>(0)).map(drop));
    pages(1).await.unwrap();
    for n in 0..300 {
        d.history.visited(&format!("https://full{n}.example/{}", "x".repeat(400)), Kind::Link, today());
    }
    tokio::time::sleep(Duration::from_millis(500)).await;
    let kept = || async { d.records.account().store().read(|db| db.one("SELECT count(*) FROM pages", (), |r| r.get::<_, i64>(0))).await.unwrap().unwrap() };
    assert_eq!(d.history.count(), 301);
    assert!(kept().await < 301, "the disk was never full");
    pages(1 << 30).await.unwrap();
    for _ in 0..200 {
        if kept().await == 301 {
            break;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    assert_eq!(kept().await, 301);
    d.settled().await;
}
