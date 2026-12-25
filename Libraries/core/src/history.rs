//! Pages visited: no contents, only the address, the title, how often and when. Also what was
//! typed before picking a page, and the sites gone to on purpose.
//!
//! Reads come from memory and answer at once. Writes change memory at once and the store behind
//! it. What another device did is followed through a live window on the store.

use std::collections::{HashMap, HashSet};
use std::sync::atomic::{AtomicUsize, Ordering::SeqCst};
use std::sync::{Arc, Mutex};

use aza_store::{Db, Query, View, Window};
use aza_sync::{Result, Sync, SyncTx};
use tokio::sync::watch;
use tokio::task::JoinHandle;

use crate::import;
use crate::index::{Completion, FADE, Index, LOW, Opening, Pick, Row, Visit, host, openings, picks, site};
use crate::records::{Records, locked};
use crate::schema::{Part, opening_id, page_id, pick_id};

/// How a page was reached, which sets how much the visit counts.
#[derive(Clone, Copy, Debug, PartialEq)]
#[cfg_attr(feature = "swift", derive(uniffi::Enum))]
pub enum Kind {
    /// Typed or picked in the address field. Not a search.
    Typed,
    /// A link, a page's own navigation, back or forward.
    Link,
    /// A reload, or a tab opened again at launch.
    Reload,
}

impl Kind {
    fn weight(self) -> f64 {
        match self {
            Kind::Typed => 2.0,
            Kind::Link => 1.0,
            Kind::Reload => LOW,
        }
    }
}

#[derive(Clone, Debug)]
pub(crate) enum Op {
    Visit { url: String, weight: f64, today: f64 },
    /// A page that sent itself on to another without being clicked away from counts as little as
    /// a reload.
    Redirected { url: String, today: f64 },
    Title { url: String, title: String },
    Picked { url: String, input: String, today: f64 },
    Opened { url: String, after: Option<String>, slot: i64, today: f64 },
    Remove { url: String },
    Clear,
}

#[derive(Default)]
struct State {
    index: Index,
    loaded: bool,
    /// What happened before it was loaded.
    waiting: Vec<Op>,
    /// Told apart from an earlier loading that's still under way.
    round: u64,
    /// Addresses erased here and when, in seconds since 1970, and when everything was: a look at
    /// the store from just before mustn't bring them back.
    gone: HashMap<String, f64>,
    cleared: f64,
}


pub struct History {
    records: Arc<Records>,
    state: Mutex<State>,
    version: watch::Sender<u64>,
    follower: Mutex<Option<JoinHandle<()>>>,
    /// Changes that couldn't be written, as on a full disk: tried again, in order, until they can.
    unwritten: Arc<Mutex<Vec<(Sync, Job)>>>,
    /// Changes not in the store yet. While there are any, memory knows more than the store.
    writing: Arc<AtomicUsize>,
    runtime: Mutex<Option<tokio::runtime::Handle>>,
}

fn web(url: &str) -> bool {
    url.starts_with("https://") || url.starts_with("http://")
}

/// The site of an address someone can go to.
fn site_of(url: &str) -> Option<String> {
    let host = host(url);
    (web(url) && !host.is_empty()).then(|| site(&host).to_owned())
}

type Job = Arc<dyn Fn(&SyncTx<'_>) -> Result<()> + Send + std::marker::Sync>;

const PAGES: &str = "SELECT id, last, url, title, visits, frecency FROM pages";
const PICKS: &str = "SELECT id, day, input, url, uses FROM picks";
const OPENINGS: &str = "SELECT id, day, site, slot, after, uses FROM openings";
/// How much of each a live window holds: what changes is always among the latest.
const LATEST: u32 = 64;

impl History {
    pub fn new(records: Arc<Records>) -> Arc<History> {
        Arc::new(History { records, state: Mutex::default(), version: watch::Sender::new(0), follower: Mutex::default(), unwritten: Arc::default(), writing: Arc::default(), runtime: Mutex::default() })
    }

    /// Reads everything into memory and follows it from there. Also after its part was turned on
    /// or off. `last_synced` as for [`Records::start`].
    pub async fn load(self: &Arc<Self>, last_synced: i64) -> Result<()> {
        *locked(&self.runtime) = Some(tokio::runtime::Handle::current());
        // Stopped first: cut short in the middle of reading, it would leave everything waiting.
        let old = locked(&self.follower).take();
        if let Some(old) = old {
            old.abort();
            let _ = old.await;
        }
        let round = {
            let mut s = locked(&self.state);
            s.loaded = false;
            s.round += 1;
            s.round
        };
        let sync = self.records.engine(Part::History);
        if let Some(f) = self.records.folder.clone() {
            import::part(&sync, Part::History, &f, last_synced).await?;
        }
        self.read(&sync, round).await?;
        self.forget_faded(&sync);
        let me = Arc::downgrade(self);
        let next = tokio::spawn(async move { follow(me, sync, round).await });
        *locked(&self.follower) = Some(next);
        Ok(())
    }

    /// Reads it all and puts it in place, with what happened meanwhile on top.
    async fn read(&self, sync: &Sync, round: u64) -> Result<()> {
        // What happens from here on waits, so that it's in the store after this has read it.
        {
            let mut s = locked(&self.state);
            if s.round != round {
                return Ok(());
            }
            s.loaded = false;
        }
        // A write that went before has to be in the file first: reads don't wait for writes.
        let _ = sync.store().write(|_| Ok(())).await;
        let index = sync
            .store()
            .read(|db| {
                let mut i = Index::from(db.query(PAGES, (), page)?);
                for p in db.query(PICKS, (), pick)? {
                    i.picks.insert((p.input.clone(), p.url.clone()), p);
                }
                for o in db.query(OPENINGS, (), opening)? {
                    i.openings.insert((o.site.clone(), o.slot, o.after.clone()), o);
                }
                Ok(i)
            })
            .await;
        let mut s = locked(&self.state);
        if s.round != round {
            return Ok(());
        }
        s.loaded = true;
        if let Ok(i) = index {
            s.index = i;
        }
        for op in std::mem::take(&mut s.waiting) {
            self.apply(&mut s.index, op);
        }
        drop(s);
        self.version.send_modify(|v| *v += 1);
        Ok(())
    }

    /// Rises when another device changed something, or a reading finished.
    pub fn versions(&self) -> watch::Receiver<u64> {
        self.version.subscribe()
    }

    pub fn is_loaded(&self) -> bool {
        locked(&self.state).loaded
    }

    // MARK: Asking

    pub fn complete(&self, typed: &str, limit: usize, today: f64) -> Completion {
        locked(&self.state).index.complete(typed, limit, today)
    }

    /// Where a new tab is likeliest to go, opened while `after` shows, leaving out the sites open
    /// already. `slot`: the hour, and 24 more at the weekend.
    pub fn suggest(&self, after: Option<&str>, besides: &[String], slot: i64, limit: usize, today: f64) -> Vec<Visit> {
        let open: HashSet<String> = besides.iter().filter_map(|u| site_of(u)).collect();
        let after = after.and_then(site_of).unwrap_or_default();
        locked(&self.state).index.suggest(&after, &open, slot, limit, today)
    }

    pub fn search(&self, query: &str, limit: usize) -> Vec<Visit> {
        locked(&self.state).index.search(query, limit)
    }

    pub fn listing(&self, query: &str) -> Vec<u8> {
        locked(&self.state).index.listing(query)
    }

    pub fn at(&self, place: u32) -> Option<Visit> {
        locked(&self.state).index.at(place)
    }

    pub fn title(&self, url: &str) -> Option<String> {
        locked(&self.state).index.get(url).map(|r| r.title)
    }

    pub fn knows(&self, host: &str) -> bool {
        locked(&self.state).index.knows(&host.to_lowercase())
    }

    pub fn count(&self) -> usize {
        locked(&self.state).index.len()
    }

    // MARK: Telling

    pub fn visited(&self, url: &str, kind: Kind, today: f64) {
        self.go(Op::Visit { url: url.into(), weight: kind.weight(), today });
    }

    pub fn redirected(&self, url: &str, today: f64) {
        self.go(Op::Redirected { url: url.into(), today });
    }

    pub fn titled(&self, url: &str, title: &str) {
        if !title.is_empty() {
            self.go(Op::Title { url: url.into(), title: title.into() });
        }
    }

    /// `url` was picked from the list after typing `input`.
    pub fn picked(&self, url: &str, input: &str, today: f64) {
        let input = input.trim().to_lowercase();
        if !input.is_empty() {
            self.go(Op::Picked { url: url.into(), input, today });
        }
    }

    /// Gone to on purpose, from the page showing before.
    pub fn opened(&self, url: &str, after: Option<&str>, slot: i64, today: f64) {
        self.go(Op::Opened { url: url.into(), after: after.map(Into::into), slot, today });
    }

    /// The page goes, with what was typed to pick it: here at once, and on every device.
    pub fn remove(&self, url: &str) {
        self.go(Op::Remove { url: url.into() });
    }

    /// Everything goes.
    pub fn clear(&self) {
        self.go(Op::Clear);
    }

    /// Answers once nothing removed or cleared before is left in this device's files.
    pub async fn erased(&self) -> Result<()> {
        if let Some(f) = self.records.folder.clone() {
            import::forget_history(&f);
        }
        for sync in self.both() {
            sync.store().scrub().await?;
        }
        Ok(())
    }

    /// The account's records, and with History's part off also those kept apart: what's erased is
    /// erased in both.
    fn both(&self) -> Vec<Sync> {
        let account = self.records.account();
        if self.records.is_on(Part::History) { vec![account] } else { vec![self.records.apart(), account] }
    }

    fn go(&self, op: Op) {
        let mut s = locked(&self.state);
        let now = crate::today() * 86_400.0;
        match &op {
            Op::Clear => {
                s.waiting.clear();
                s.gone.clear();
                s.cleared = now;
            }
            Op::Remove { url } => drop(s.gone.insert(url.clone(), now)),
            _ => {}
        }
        if s.loaded { self.apply(&mut s.index, op) } else { s.waiting.push(op) }
    }

    /// To memory, and on its way to the store. The lock is held, so both hear it in one order.
    fn apply(&self, i: &mut Index, op: Op) {
        let sync = self.records.engine(Part::History);
        match op {
            Op::Visit { url, weight, today } => {
                let old = i.get(&url);
                let new = match old {
                    None => Row { url, title: String::new(), visits: 1, last: today * 86_400.0, frecency: today + weight.ln() / FADE },
                    Some(o) => Row {
                        visits: o.visits + 1,
                        last: o.last.max(today * 86_400.0),
                        frecency: today + ((FADE * (o.frecency - today)).exp() + weight).ln() / FADE,
                        ..o
                    },
                };
                i.put(new.clone());
                self.write(&sync, false, move |tx| {
                    let id = page_id(&new.url);
                    tx.insert("pages", &id, [("url", new.url.as_str().into()), ("last", new.last.into()), ("frecency", new.frecency.into())])?;
                    tx.add("pages", &id, "visits", 1).map(drop)
                });
            }
            Op::Redirected { url, today } => {
                let Some(mut r) = i.get(&url) else { return };
                let link = Kind::Link.weight();
                r.frecency = today + ((FADE * (r.frecency - today)).exp() - (link - LOW)).max(0.05).ln() / FADE;
                i.put(r.clone());
                self.write(&sync, true, move |tx| tx.set("pages", &page_id(&r.url), "frecency", r.frecency).map(drop));
            }
            Op::Title { url, title } => {
                let Some(mut r) = i.get(&url).filter(|r| r.title != title) else { return };
                r.title = title;
                i.put(r.clone());
                self.write(&sync, true, move |tx| tx.set("pages", &page_id(&r.url), "title", r.title.as_str()).map(drop));
            }
            Op::Picked { url, input, today } => {
                let p = i.picks.entry((input.clone(), url.clone())).or_insert(Pick { input, url, uses: 0.0, day: today });
                p.uses = (p.uses * picks::FADE.powf(today - p.day) * picks::CARRIED + 1.0).min(picks::MOST);
                p.day = today;
                let p = p.clone();
                self.write(&sync, true, move |tx| put_pick(tx, &p));
            }
            Op::Opened { url, after, slot, today } => {
                let Some(site) = site_of(&url) else { return };
                let after = after.as_deref().and_then(site_of).unwrap_or_default();
                let o = i.openings.entry((site.clone(), slot, after.clone())).or_insert(Opening { site, slot, after, uses: 0.0, day: today });
                o.uses = o.uses * openings::FADE.powf(today - o.day) + 1.0;
                o.day = today;
                let o = o.clone();
                self.write(&sync, true, move |tx| put_opening(tx, &o));
            }
            Op::Remove { url } => {
                i.take(&url);
                let picks: Vec<String> = i.picks.extract_if(|_, p| p.url == url).map(|((input, url), _)| pick_id(&input, &url)).collect();
                // A site none of whose pages is left was never gone to.
                let sites: HashSet<String> = [site_of(&url)].into_iter().flatten().filter(|s| !i.knows(s)).collect();
                let gone = i.openings.extract_if(|_, o| sites.contains(&o.site) || sites.contains(&o.after));
                let openings: Vec<String> = gone.map(|((site, slot, after), _)| opening_id(&site, slot, &after)).collect();
                let page = page_id(&url);
                for sync in self.both() {
                    let (page, picks, openings) = (page.clone(), picks.clone(), openings.clone());
                    self.write(&sync, false, move |tx| {
                        for (c, id) in [("pages", &page)].into_iter().chain(picks.iter().map(|p| ("picks", p))).chain(openings.iter().map(|o| ("openings", o))) {
                            tx.erase(c, id)?;
                            tx.store()?.run("DELETE FROM apart WHERE c = ?1 AND id = ?2", [c, id])?;
                        }
                        Ok(())
                    });
                }
            }
            Op::Clear => {
                *i = Index::default();
                for sync in self.both() {
                    self.write(&sync, false, |tx| {
                        for (c, _) in Part::History.collections() {
                            tx.clear(c)?;
                            tx.store()?.run("DELETE FROM apart WHERE c = ?1", [c])?;
                        }
                        Ok(())
                    });
                }
            }
        }
    }

    /// On its way to the store, in order with every other. `quietly`: to other devices with the
    /// next thing that goes.
    fn write(&self, sync: &Sync, quietly: bool, f: impl Fn(&SyncTx<'_>) -> Result<()> + Send + std::marker::Sync + 'static) {
        let job: Job = Arc::new(f);
        self.writing.fetch_add(1, SeqCst);
        {
            // After those already waiting, or an older change would land on top of this one.
            let mut waiting = locked(&self.unwritten);
            if !waiting.is_empty() {
                return waiting.push((sync.clone(), job));
            }
        }
        let run = job.clone();
        let done = if quietly { sync.write_quietly(move |tx| run(tx)) } else { sync.write(move |tx| run(tx)) };
        let Some(runtime) = locked(&self.runtime).clone() else {
            self.writing.fetch_sub(1, SeqCst);
            return done.forget();
        };
        let (sync, unwritten, writing) = (sync.clone(), self.unwritten.clone(), self.writing.clone());
        runtime.spawn(async move {
            if !done.await.is_err_and(|e| later(&e)) {
                writing.fetch_sub(1, SeqCst);
                return;
            }
            let first = {
                let mut all = locked(&unwritten);
                all.push((sync, job));
                all.len() == 1
            };
            if first {
                again(unwritten, writing).await;
            }
        });
    }

    /// Picks and openings that have faded to nothing.
    fn forget_faded(&self, sync: &Sync) {
        let today = crate::today();
        let mut s = locked(&self.state);
        if !s.loaded {
            return;
        }
        let i = &mut s.index;
        let mut gone: Vec<(&'static str, String)> = vec![];
        let faded = i.picks.extract_if(|_, p| p.uses * picks::FADE.powf(today - p.day) < picks::FORGOTTEN);
        gone.extend(faded.map(|((input, url), _)| ("picks", pick_id(&input, &url))));
        let faded = i.openings.extract_if(|_, o| o.uses * openings::FADE.powf(today - o.day) < openings::FORGOTTEN);
        gone.extend(faded.map(|((site, slot, after), _)| ("openings", opening_id(&site, slot, &after))));
        if !gone.is_empty() {
            // Any not written now fade again at the next start.
            sync.write_quietly(move |tx| gone.iter().try_for_each(|(c, id)| tx.erase(c, id).map(drop))).forget();
        }
    }
}

/// Whether a write may work later: the disk was full, or something else held it.
pub(crate) fn later(e: &aza_sync::Error) -> bool {
    matches!(e, aza_sync::Error::Store(aza_store::Error::Full | aza_store::Error::Busy))
}

/// Writes what couldn't be, first to last, as soon as there's room.
async fn again(unwritten: Arc<Mutex<Vec<(Sync, Job)>>>, writing: Arc<AtomicUsize>) {
    let mut wait = 1;
    loop {
        let Some((sync, job)) = locked(&unwritten).first().cloned() else { return };
        if sync.write(move |tx| job(tx)).await.is_err_and(|e| later(&e)) {
            tokio::time::sleep(std::time::Duration::from_secs(wait)).await;
            wait = (wait * 2).min(64);
        } else {
            wait = 1;
            writing.fetch_sub(1, SeqCst);
            let mut all = locked(&unwritten);
            all.remove(0);
            if all.is_empty() {
                return;
            }
        }
    }
}

impl Drop for History {
    fn drop(&mut self) {
        if let Some(f) = locked(&self.follower).take() {
            f.abort();
        }
    }
}

pub(crate) fn put_pick(tx: &SyncTx<'_>, p: &Pick) -> Result<()> {
    let id = pick_id(&p.input, &p.url);
    tx.insert("picks", &id, [("input", p.input.as_str().into()), ("url", p.url.as_str().into()), ("uses", p.uses.into()), ("day", p.day.into())]).map(drop)
}

pub(crate) fn put_opening(tx: &SyncTx<'_>, o: &Opening) -> Result<()> {
    let id = opening_id(&o.site, o.slot, &o.after);
    let fields = [
        ("site", o.site.as_str().into()),
        ("slot", o.slot.into()),
        ("after", o.after.as_str().into()),
        ("uses", o.uses.into()),
        ("day", o.day.into()),
    ];
    tx.insert("openings", &id, fields).map(drop)
}

type Read<T> = aza_store::rusqlite::Result<T>;

// A column another version of the app left out is nothing, never an error.
fn page(r: &aza_store::rusqlite::Row<'_>) -> Read<Row> {
    let text = |c| r.get::<_, Option<String>>(c).map(Option::unwrap_or_default);
    let number = |c| r.get::<_, Option<f64>>(c).map(Option::unwrap_or_default);
    Ok(Row { url: text(2)?, title: text(3)?, visits: number(4)? as i64, last: number(1)?, frecency: number(5)? })
}
fn pick(r: &aza_store::rusqlite::Row<'_>) -> Read<Pick> {
    Ok(Pick { input: r.get(2)?, url: r.get(3)?, uses: r.get(4)?, day: r.get(1)? })
}
fn opening(r: &aza_store::rusqlite::Row<'_>) -> Read<Opening> {
    Ok(Opening { site: r.get(2)?, slot: r.get(3)?, after: r.get(4)?, uses: r.get(5)?, day: r.get(1)? })
}

fn counts(db: &Db<'_>) -> aza_store::Result<[usize; 3]> {
    let n = |t: &str| db.one(&format!("SELECT count(*) FROM {t}"), (), |r| r.get::<_, i64>(0)).map(|n| n.unwrap_or(0) as usize);
    Ok([n("pages")?, n("picks")?, n("openings")?])
}

/// Takes in what other devices change: the latest rows as they come, and all of it again when
/// more changed than those say.
async fn follow(history: std::sync::Weak<History>, sync: Sync, round: u64) {
    let view = |sql: &str, order: &str| View::new(Query::new(sql, []).key("id").newest(order), Window::At { offset: 0, limit: LATEST }).counted();
    let mut live = sync.store().live([view(PAGES, "last, id"), view(PICKS, "day, id"), view(OPENINGS, "day, id")]);
    while let Some(update) = live.next().await {
        let Some(h) = history.upgrade() else { return };
        let Ok(update) = update else {
            tokio::time::sleep(std::time::Duration::from_secs(1)).await;
            continue;
        };
        let (mut news, mut apart) = (false, false);
        {
            let mut s = locked(&h.state);
            if s.round != round {
                return;
            }
            if !s.loaded {
                continue;
            }
            let s = &mut *s;
            for c in &update.changes {
                let i = &mut s.index;
                let r = &c.rows;
                for n in 0..r.len() {
                    news |= match c.view {
                        0 => {
                            let new = Row { url: r.text(n, 2).into(), title: r.text(n, 3).into(), visits: r.int(n, 4), last: r.real(n, 1), frecency: r.real(n, 5) };
                            // This device's own changes come back here, some already out of date: those have an
                            // earlier visit, or are put right by the next that comes back.
                            let gone = new.last <= s.cleared || s.gone.get(&new.url).is_some_and(|at| new.last <= *at);
                            let news = !gone
                                && i.get(&new.url).is_none_or(|old| new.last >= old.last && new != old);
                            if news {
                                i.put(new);
                            }
                            news
                        }
                        1 => {
                            let new = Pick { input: r.text(n, 2).into(), url: r.text(n, 3).into(), uses: r.real(n, 4), day: r.real(n, 1) };
                            let at = (new.input.clone(), new.url.clone());
                            let news = i.picks.get(&at).is_none_or(|old| new.day > old.day);
                            if news {
                                i.picks.insert(at, new);
                            }
                            news
                        }
                        _ => {
                            let new = Opening { site: r.text(n, 2).into(), slot: r.int(n, 3), after: r.text(n, 4).into(), uses: r.real(n, 5), day: r.real(n, 1) };
                            let at = (new.site.clone(), new.slot, new.after.clone());
                            let news = i.openings.get(&at).is_none_or(|old| new.day > old.day);
                            if news {
                                i.openings.insert(at, new);
                            }
                            news
                        }
                    };
                }
                let mine = [i.len(), i.picks.len(), i.openings.len()][c.view];
                apart |= c.total.is_some_and(|t| t as usize != mine);
            }
        }
        // More or fewer than here: a page erased elsewhere, a month of another device's, or only
        // this device's own writes on their way. Once those are in, the counts say which.
        if apart {
            tokio::time::sleep(std::time::Duration::from_millis(128)).await;
            let _ = sync.store().write(|_| Ok(())).await;
            let Ok(there) = sync.store().read(counts).await else { continue };
            let here = {
                let s = locked(&h.state);
                [s.index.len(), s.index.picks.len(), s.index.openings.len()]
            };
            // A full disk refuses writes: what memory has beyond the store is then the newest there is.
            if there != here && h.writing.load(SeqCst) == 0 {
                let _ = h.read(&sync, round).await;
                continue;
            }
        }
        if news {
            h.version.send_modify(|v| *v += 1);
        }
    }
}
