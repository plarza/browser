//! History in memory, for answers within the keystroke: every page's address and title, in the
//! order of their frecency.
//!
//! **Frecency**, as Firefox has it: every visit adds its weight to a page's score, and the score
//! halves every 30 days. What's kept is the day (since 1970) the score falls to 1,
//! `day + ln(score) / FADE`, so pages sort by it directly, with nothing to work out again as time
//! passes.

use std::collections::{HashMap, HashSet};

use memchr::memmem;

pub(crate) const FADE: f64 = std::f64::consts::LN_2 / 30.0;
/// A reload's weight, and that of a page which only sent on to another.
pub(crate) const LOW: f64 = 0.25;
/// Points in a page's rank per day of frecency: twice the score is 30 days, 15 points.
const POINTS: f64 = 0.5;

/// Picks grow and fade as Firefox's do: each adds 1 to nine tenths of what was there, so it climbs
/// towards 10 and stops; unused it loses 2.5% a day, and under a tenth (about 90 days) it's
/// forgotten.
pub(crate) mod picks {
    pub const MOST: f64 = 10.0;
    pub const CARRIED: f64 = 0.9;
    pub const FADE: f64 = 0.975;
    pub const FORGOTTEN: f64 = 0.1;
}

/// Which sites are gone to on purpose, at what hour and from which site. A site's score today is
/// lifted by two habits: how much of its openings fell at this hour of the same kind of day (the
/// hours either side count half), and how much of what was opened from the site showing went to
/// it. Each share is smoothed, so one opening makes no habit. They fade by 1% a day.
pub(crate) mod openings {
    pub const FADE: f64 = 0.99;
    pub const FORGOTTEN: f64 = 0.1;
    pub const HOUR: f64 = 3.0;
    pub const AFTER: f64 = 4.0;
    pub const DOUBT: f64 = 2.0;

    /// Slots are 0–23 on a weekday, 24–47 at the weekend.
    pub fn nearness(slot: i64, now: i64) -> f64 {
        if slot / 24 != now / 24 {
            return 0.0;
        }
        let apart = (slot % 24 - now % 24).abs();
        match apart.min(24 - apart) {
            0 => 1.0,
            1 => 0.5,
            _ => 0.0,
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
#[cfg_attr(feature = "swift", derive(uniffi::Record))]
pub struct Visit {
    pub url: String,
    pub title: String,
    pub visits: i64,
    /// Seconds since 1970.
    pub last: f64,
}

#[derive(Clone, Debug, Default, PartialEq)]
#[cfg_attr(feature = "swift", derive(uniffi::Record))]
pub struct Completion {
    /// The whole site name or address to fill in, if any.
    pub fill: Option<String>,
    /// Best first.
    pub pages: Vec<Visit>,
}

/// A page as its record has it.
#[derive(Clone, Debug, PartialEq)]
pub(crate) struct Row {
    pub url: String,
    pub title: String,
    pub visits: i64,
    pub last: f64,
    pub frecency: f64,
}

struct Page {
    /// Address, then title.
    text: Box<str>,
    url: u32,
    /// Where its lower case text is in `Index::lower`: the bare address, a line end, and the title.
    from: u32,
    to: u32,
    /// Which site it's of, in `Index::sites`.
    site: u32,
    /// Another for every page put in: one place with the same number still holds the same address and title.
    stamp: u32,
    visits: i64,
    last: f64,
    frecency: f64,
}

impl Page {
    fn url(&self) -> &str {
        &self.text[..self.url as usize]
    }
    fn title(&self) -> &str {
        &self.text[self.url as usize..]
    }
    fn visit(&self) -> Visit {
        Visit { url: self.url().into(), title: self.title().into(), visits: self.visits, last: self.last }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub(crate) struct Pick {
    pub input: String,
    pub url: String,
    pub uses: f64,
    pub day: f64,
}

#[derive(Clone, Debug, PartialEq)]
pub(crate) struct Opening {
    pub site: String,
    pub slot: i64,
    pub after: String,
    pub uses: f64,
    pub day: f64,
}

#[derive(Default)]
pub(crate) struct Index {
    /// A page keeps its place here until it goes, and the next one takes it.
    pages: Vec<Option<Page>>,
    free: Vec<u32>,
    place: HashMap<Box<str>, u32>,
    /// Every page's text in lower case, in one piece, for looking through all of it at once.
    lower: String,
    /// Where each piece of it starts and whose it is, in order. Those of pages gone are blank.
    starts: Vec<(u32, u32)>,
    blank: usize,
    stamp: u32,
    /// Places in `pages`, the most frecent first.
    order: Vec<(f64, u32)>,
    /// Every site there was, and how many pages it has now.
    sites: Vec<(Box<str>, u32)>,
    site_of: HashMap<Box<str>, u32>,
    pub picks: HashMap<(String, String), Pick>,
    pub openings: HashMap<(String, i64, String), Opening>,
}

/// An address without its scheme and `www.`, as the field shows and matches it.
pub(crate) fn bare(url: &str) -> &str {
    let b = ["https://", "http://"].iter().find_map(|s| url.strip_prefix(s)).unwrap_or(url);
    b.strip_prefix("www.").unwrap_or(b)
}

/// The host of an address, in lower case; empty if it has none.
pub(crate) fn host(url: &str) -> String {
    let Some((_, rest)) = url.split_once("://") else { return String::new() };
    let end = rest.find(['/', '?', '#']).unwrap_or(rest.len());
    let authority = rest[..end].rsplit('@').next().unwrap_or("");
    let host = match authority.strip_prefix('[') {
        Some(v6) => v6.split(']').next().unwrap_or(""),
        None => authority.split(':').next().unwrap_or(""),
    };
    host.to_lowercase()
}

/// A host without `www.`.
pub(crate) fn site(host: &str) -> &str {
    host.strip_prefix("www.").unwrap_or(host)
}

fn before(a: &(f64, u32), b: &(f64, u32)) -> std::cmp::Ordering {
    b.0.total_cmp(&a.0).then(a.1.cmp(&b.1))
}

/// So many matches are worth looking up one by one. A word in more pages than that is a common
/// one, and the most frecent pages soon answer it.
const FEW: usize = 512;

/// Whether a word of the text starts where `at` is.
fn starts_word(text: &str, at: usize, word: &str) -> bool {
    !word.starts_with(char::is_alphanumeric) || !text[..at].ends_with(char::is_alphanumeric)
}

impl Index {
    pub fn len(&self) -> usize {
        self.place.len()
    }

    pub fn from(rows: impl IntoIterator<Item = Row>) -> Index {
        let mut i = Index::default();
        for r in rows {
            let frecency = r.frecency;
            let at = i.add(r);
            i.order.push((frecency, at));
        }
        i.order.sort_unstable_by(before);
        i
    }

    /// Puts a page everywhere but in the order.
    fn add(&mut self, r: Row) -> u32 {
        let name = host(&r.url);
        let name = site(&name);
        let n = match self.site_of.get(name) {
            Some(n) => *n,
            None => {
                self.sites.push((name.into(), 0));
                self.site_of.insert(name.into(), self.sites.len() as u32 - 1);
                self.sites.len() as u32 - 1
            }
        };
        self.sites[n as usize].1 += 1;
        let from = self.lower.len() as u32;
        self.lower += &bare(&r.url).to_lowercase();
        self.lower.push('\n');
        self.lower += &r.title.to_lowercase();
        self.stamp = self.stamp.wrapping_add(1);
        let page = Page {
            text: [r.url.as_str(), &r.title].concat().into(),
            url: r.url.len() as u32,
            from,
            to: self.lower.len() as u32,
            site: n,
            stamp: self.stamp,
            visits: r.visits,
            last: r.last,
            frecency: r.frecency,
        };
        self.lower.push('\n');
        let at = match self.free.pop() {
            Some(at) => {
                self.pages[at as usize] = Some(page);
                at
            }
            None => {
                self.pages.push(Some(page));
                self.pages.len() as u32 - 1
            }
        };
        self.starts.push((from, at));
        self.place.insert(r.url.into(), at);
        at
    }

    fn page(&self, url: &str) -> Option<&Page> {
        self.pages[*self.place.get(url)? as usize].as_ref()
    }

    fn low(&self, p: &Page) -> &str {
        &self.lower[p.from as usize..p.to as usize]
    }

    fn all(&self) -> impl Iterator<Item = &Page> {
        self.pages.iter().flatten()
    }

    pub fn get(&self, url: &str) -> Option<Row> {
        self.page(url).map(|p| Row { url: p.url().into(), title: p.title().into(), visits: p.visits, last: p.last, frecency: p.frecency })
    }

    /// Whether any page is of this host, `www.` aside.
    pub fn knows(&self, host: &str) -> bool {
        self.site_of.get(site(host)).is_some_and(|n| self.sites[*n as usize].1 > 0)
    }

    pub fn put(&mut self, r: Row) {
        // A visit changes numbers only, and most changes are visits.
        if let Some(at) = self.place.get(r.url.as_str()).copied()
            && let Some(p) = &mut self.pages[at as usize]
            && p.title() == r.title
        {
            let old = std::mem::replace(&mut p.frecency, r.frecency);
            (p.visits, p.last) = (r.visits, r.last);
            self.unorder(old, at);
            return self.reorder(r.frecency, at);
        }
        self.take(&r.url);
        let frecency = r.frecency;
        let at = self.add(r);
        self.reorder(frecency, at);
    }

    fn reorder(&mut self, frecency: f64, at: u32) {
        let place = (frecency, at);
        let i = self.order.partition_point(|o| before(o, &place).is_lt());
        self.order.insert(i, place);
    }

    fn unorder(&mut self, frecency: f64, at: u32) {
        if let Ok(i) = self.order.binary_search_by(|o| before(o, &(frecency, at))) {
            self.order.remove(i);
        }
    }

    pub fn take(&mut self, url: &str) -> bool {
        let Some(at) = self.place.remove(url) else { return false };
        let Some(p) = self.pages[at as usize].take() else { return false };
        self.free.push(at);
        self.sites[p.site as usize].1 -= 1;
        self.unorder(p.frecency, at);
        // Nothing of it stays, here either.
        let (from, to) = (p.from as usize, p.to as usize);
        self.lower.replace_range(from..to, &"\n".repeat(to - from));
        self.blank += to - from;
        if self.blank > self.lower.len() / 2 {
            self.pack();
        }
        true
    }

    /// The text without its blanks.
    fn pack(&mut self) {
        let old = std::mem::take(&mut self.lower);
        self.blank = 0;
        self.starts.clear();
        for (at, p) in (0u32..).zip(&mut self.pages) {
            let Some(p) = p else { continue };
            let from = self.lower.len() as u32;
            self.lower += &old[p.from as usize..p.to as usize];
            (p.from, p.to) = (from, self.lower.len() as u32);
            self.lower.push('\n');
            self.starts.push((from, at));
        }
    }

    fn by_frecency(&self) -> impl Iterator<Item = &Page> {
        self.order.iter().filter_map(|(_, at)| self.pages[*at as usize].as_ref())
    }

    /// The pages with this in them, the most frecent first, if they're few.
    fn few(&self, find: &memmem::Finder) -> Option<Vec<&Page>> {
        let (mut found, mut from): (Vec<&Page>, usize) = (vec![], 0);
        while let Some(at) = find.find(&self.lower.as_bytes()[from..]).map(|i| i + from) {
            let i = self.starts.partition_point(|s| s.0 as usize <= at).checked_sub(1)?;
            // On from the next page: one match is enough to look at it.
            from = self.starts.get(i + 1).map_or(self.lower.len(), |s| s.0 as usize);
            // A match over a page's end is no page's.
            found.extend(self.pages[self.starts[i].1 as usize].as_ref().filter(|p| p.from == self.starts[i].0));
            if found.len() > FEW {
                return None;
            }
        }
        found.sort_by(|a, b| b.frecency.total_cmp(&a.frecency));
        Some(found)
    }

    // MARK: The address field

    pub fn complete(&self, typed: &str, limit: usize, today: f64) -> Completion {
        Completion { fill: self.fill(typed, today), pages: self.matching(typed, limit, today) }
    }

    /// As Chrome and Safari do, a site you've been to whose name starts with what you typed (`git`
    /// → `github.com`), the most frecent one; once there's a `/`, a whole address that does.
    fn fill(&self, typed: &str, today: f64) -> Option<String> {
        let typed = typed.to_lowercase();
        let typed = bare(&typed);
        if typed.is_empty() || typed.contains(' ') {
            return None;
        }
        if typed.contains('/') {
            let is = |p: &&Page| self.low(p).split('\n').next().is_some_and(|b| b.len() > typed.len() && b.starts_with(typed));
            let found = match self.few(&memmem::Finder::new(typed)) {
                Some(few) => few.into_iter().find(is),
                None => self.by_frecency().find(is),
            };
            return found.map(|p| bare(p.url()).into());
        }
        let mut score: HashMap<u32, f64> =
            (0u32..).zip(&self.sites).filter(|(_, (name, n))| *n > 0 && name.len() > typed.len() && name.starts_with(typed)).map(|(i, _)| (i, 0.0)).collect();
        if score.is_empty() {
            return None;
        }
        // A site's score is the sum of its pages' scores today.
        for p in self.all() {
            if let Some(s) = score.get_mut(&p.site) {
                *s += (FADE * (p.frecency - today)).exp();
            }
        }
        let name = |i: u32| &*self.sites[i as usize].0;
        score
            .into_iter()
            .max_by(|a, b| a.1.total_cmp(&b.1).then_with(|| name(b.0).len().cmp(&name(a.0).len())).then_with(|| name(b.0).cmp(name(a.0))))
            .map(|(i, _)| {
                // With its port, where it has one: without, it's another site, or none.
                let page = self.by_frecency().find(|p| p.site == i).map_or("", |p| bare(p.url()));
                let authority = page[..page.find(['/', '?', '#']).unwrap_or(page.len())].to_lowercase();
                if authority.strip_prefix(name(i)).is_some_and(|port| port.starts_with(':')) { authority } else { name(i).into() }
            })
    }

    /// Pages picked before after typing this, or more, come first. The rest go by how early in
    /// their address or title the words match (the start of the address best, then the start of
    /// any word, then anywhere), and by frecency.
    fn matching(&self, typed: &str, limit: usize, today: f64) -> Vec<Visit> {
        let lower = typed.to_lowercase();
        let words: Vec<&str> = lower.split_whitespace().collect();
        if words.is_empty() || limit == 0 {
            return vec![];
        }
        // At most half the list, so the rest still shows.
        let picked = self.picked(&words.join(" "), limit.div_ceil(2), today);
        let mut out: Vec<Visit> = picked.iter().map(|p| p.visit()).collect();
        let room = limit - out.len();
        let find: Vec<(&str, memmem::Finder)> = words.iter().map(|w| (*w, memmem::Finder::new(w.as_bytes()))).collect();
        // Read in the order of frecency: once the best match a page could have can't lift it past
        // the last of the best so far, no page after it does better.
        let most = 100.0 * words.len() as f64;
        let mut best: Vec<(f64, &Page)> = Vec::with_capacity(room + 1);
        // The longest word is the likeliest to be in few pages.
        let few = find.iter().max_by_key(|(w, _)| w.len()).and_then(|(_, f)| self.few(f));
        let looked: Box<dyn Iterator<Item = &Page>> = match few {
            Some(few) => Box::new(few.into_iter()),
            None => Box::new(self.by_frecency()),
        };
        for p in looked {
            let frecency = POINTS * p.frecency;
            if best.len() == room && best.last().is_none_or(|b| frecency + most <= b.0) {
                break;
            }
            let Some(points) = points(self.low(p), &find) else { continue };
            let rank = frecency + points;
            if best.len() == room && rank <= best[room - 1].0 || picked.iter().any(|q| std::ptr::eq(*q, p)) {
                continue;
            }
            let at = best.partition_point(|b| b.0 >= rank);
            best.insert(at, (rank, p));
            best.truncate(room);
        }
        out.extend(best.into_iter().map(|(_, p)| p.visit()));
        out
    }

    /// The most used first. A pick for exactly this counts double.
    fn picked(&self, typed: &str, limit: usize, today: f64) -> Vec<&Page> {
        let mut rank: HashMap<&str, f64> = HashMap::new();
        for p in self.picks.values().filter(|p| p.input.starts_with(typed)) {
            let uses = p.uses * picks::FADE.powf(today - p.day) * if p.input == typed { 2.0 } else { 1.0 };
            let r = rank.entry(&p.url).or_default();
            *r = r.max(uses);
        }
        let mut all: Vec<(f64, &Page)> =
            rank.into_iter().filter(|(_, r)| *r >= picks::FORGOTTEN).filter_map(|(url, r)| Some((r, self.page(url)?))).collect();
        all.sort_by(|a, b| b.0.total_cmp(&a.0).then_with(|| b.1.frecency.total_cmp(&a.1.frecency)));
        all.truncate(limit);
        all.into_iter().map(|(_, p)| p).collect()
    }

    // MARK: A new tab

    /// The sites you're likeliest to go to next, from `after`, in `slot`, leaving out `besides`:
    /// each as its most frecent page.
    pub fn suggest(&self, after: &str, besides: &HashSet<String>, slot: i64, limit: usize, today: f64) -> Vec<Visit> {
        #[derive(Clone, Default)]
        struct Habits {
            opened: f64,
            hour: f64,
            here: f64,
        }
        let mut habits: HashMap<&str, Habits> = HashMap::new();
        let mut from_here = 0.0;
        for o in self.openings.values() {
            let uses = o.uses * openings::FADE.powf(today - o.day);
            let h = habits.entry(&o.site).or_default();
            h.opened += uses;
            h.hour += uses * openings::nearness(o.slot, slot);
            if !after.is_empty() && o.after == after {
                h.here += uses;
                from_here += uses;
            }
        }
        let mut score = vec![(0.0f64, None::<&Page>); self.sites.len()];
        for p in self.by_frecency() {
            let s = &mut score[p.site as usize];
            s.0 += (FADE * (p.frecency - today)).exp();
            s.1.get_or_insert(p);
        }
        let mut all: Vec<(f64, &str, &Page)> = score
            .into_iter()
            .zip(&self.sites)
            .filter_map(|((score, page), (name, _))| Some((score, &**name, page?)))
            .filter(|(_, name, _)| !name.is_empty() && !besides.contains(*name))
            .map(|(score, name, page)| {
                let h = habits.get(name).cloned().unwrap_or_default();
                let hour = h.hour / (h.opened + openings::DOUBT);
                let here = h.here / (from_here + openings::DOUBT);
                (score * (1.0 + openings::HOUR * hour) * (1.0 + openings::AFTER * here), name, page)
            })
            .collect();
        all.sort_by(|a, b| b.0.total_cmp(&a.0).then_with(|| a.1.cmp(b.1)));
        all.truncate(limit);
        all.into_iter().map(|(_, _, p)| p.visit()).collect()
    }

    // MARK: about://history

    /// Every page a search finds, however many, the latest first: each one's place, stamp and last visit, in 16
    /// bytes, little end first. What it says is asked for by its place (`at`) when it's about to be seen.
    pub fn listing(&self, query: &str) -> Vec<u8> {
        let query = query.to_lowercase();
        let find: Vec<memmem::Finder> = query.split_whitespace().map(|w| memmem::Finder::new(w.as_bytes())).collect();
        let pages = self.pages.iter().enumerate().filter_map(|(at, p)| Some((at as u32, p.as_ref()?)));
        let mut all: Vec<(f64, u32, u32)> =
            pages.filter(|(_, p)| find.iter().all(|f| f.find(self.low(p).as_bytes()).is_some())).map(|(at, p)| (p.last, at, p.stamp)).collect();
        all.sort_unstable_by(|a, b| b.0.total_cmp(&a.0).then(a.1.cmp(&b.1)));
        let mut out = Vec::with_capacity(all.len() * 16);
        for (last, at, stamp) in all {
            out.extend_from_slice(&at.to_le_bytes());
            out.extend_from_slice(&stamp.to_le_bytes());
            out.extend_from_slice(&last.to_le_bytes());
        }
        out
    }

    /// The page at a place of a listing.
    pub fn at(&self, place: u32) -> Option<Visit> {
        self.pages.get(place as usize)?.as_ref().map(Page::visit)
    }

    /// Every word, somewhere in the address or the title; the latest first.
    pub fn search(&self, query: &str, limit: usize) -> Vec<Visit> {
        let query = query.to_lowercase();
        let find: Vec<memmem::Finder> = query.split_whitespace().map(|w| memmem::Finder::new(w.as_bytes())).collect();
        let mut all: Vec<&Page> = self.all().filter(|p| find.iter().all(|f| f.find(self.low(p).as_bytes()).is_some())).collect();
        let later = |a: &&Page, b: &&Page| b.last.total_cmp(&a.last).then_with(|| a.url().cmp(b.url()));
        if all.len() > limit && limit > 0 {
            all.select_nth_unstable_by(limit - 1, later);
        }
        all.truncate(limit);
        all.sort_by(later);
        all.into_iter().map(Page::visit).collect()
    }
}

fn points(lower: &str, find: &[(&str, memmem::Finder)]) -> Option<f64> {
    let mut sum = 0.0;
    for (word, f) in find {
        let first = f.find(lower.as_bytes())?;
        sum += if first == 0 {
            100.0
        } else if starts_word(lower, first, word) || f.find_iter(lower.as_bytes()).skip(1).any(|at| starts_word(lower, at, word)) {
            50.0
        } else {
            10.0
        };
    }
    Some(sum)
}

#[cfg(test)]
mod tests {
    use super::*;

    const TODAY: f64 = 20_000.0;

    fn row(url: &str, title: &str, frecency: f64) -> Row {
        Row { url: url.into(), title: title.into(), visits: 1, last: frecency * 86_400.0, frecency }
    }
    fn urls(v: &[Visit]) -> Vec<&str> {
        v.iter().map(|v| v.url.as_str()).collect()
    }

    #[test]
    fn hosts_are_read_out_of_addresses() {
        for (url, h) in [
            ("https://www.Example.com/a?b", "www.example.com"),
            ("http://localhost:3000/x", "localhost"),
            ("https://me:secret@example.com#x", "example.com"),
            ("https://[::1]:80/", "::1"),
            ("about://history", "history"),
            ("nonsense", ""),
        ] {
            assert_eq!(host(url), h, "{url}");
        }
    }

    #[test]
    fn a_site_is_filled_in_and_the_best_match_is_first() {
        let i = Index::from([
            row("https://github.com/one", "One · GitHub", TODAY),
            row("https://github.com/two", "Two · GitHub", TODAY - 10.0),
            row("https://gitlab.com/", "GitLab", TODAY + 10.0),
            row("https://news.example/git", "All about git", TODAY + 40.0),
            row("https://legit.example/", "Legit", TODAY + 50.0),
        ]);
        let c = i.complete("Git", 8, TODAY);
        // Two pages together score more than one a little higher.
        assert_eq!(c.fill.as_deref(), Some("github.com"));
        assert_eq!(
            urls(&c.pages),
            ["https://gitlab.com/", "https://github.com/one", "https://github.com/two", "https://news.example/git", "https://legit.example/"]
        );
        assert_eq!(i.complete("https://www.github.com/t", 8, TODAY).fill.as_deref(), Some("github.com/two"));
        assert_eq!(urls(&i.complete("about git", 8, TODAY).pages), ["https://news.example/git"]);
        assert_eq!(i.complete("  ", 8, TODAY), Completion::default());
    }

    #[test]
    fn what_was_picked_before_comes_first_and_takes_half_at_most() {
        let mut i = Index::from((0..20).map(|n| row(&format!("https://a{n}.example/"), "", TODAY - f64::from(n))));
        for n in 10..18 {
            let url = format!("https://a{n}.example/");
            i.picks.insert(("a1".into(), url.clone()), Pick { input: "a1".into(), url, uses: f64::from(n), day: TODAY });
        }
        let c = i.complete("a", 8, TODAY);
        assert_eq!(urls(&c.pages)[..5], ["https://a17.example/", "https://a16.example/", "https://a15.example/", "https://a14.example/", "https://a0.example/"]);
        assert_eq!(c.pages.len(), 8);
    }

    #[test]
    fn a_page_put_and_taken_leaves_nothing() {
        let mut i = Index::from([row("https://a.example/", "A", 1.0)]);
        i.put(row("https://b.example/", "B", 2.0));
        i.put(row("https://a.example/", "A again", 3.0));
        assert_eq!((i.len(), i.order.len()), (2, 2));
        assert_eq!(urls(&i.complete("example", 8, 3.0).pages), ["https://a.example/", "https://b.example/"]);
        assert!(i.knows("www.a.example"));
        assert!(i.take("https://a.example/") && !i.take("https://a.example/"));
        assert!(!i.knows("a.example"));
        assert_eq!((i.len(), i.order.len()), (1, 1));
        assert!(i.search("again", 8).is_empty());
        assert!(!i.lower.contains("again") && !i.lower.contains("a.example"));
        // Many come and go, and what's left is still found.
        for n in 0..2000 {
            i.put(row(&format!("https://passing{n}.example/"), "Passing", 5.0));
            i.take(&format!("https://passing{n}.example/"));
        }
        assert!(i.lower.len() < 4096, "{}", i.lower.len());
        assert_eq!(urls(&i.complete("b.ex", 8, 3.0).pages), ["https://b.example/"]);
        assert!(i.complete("passing", 8, 3.0).pages.is_empty());
    }

    #[test]
    fn a_new_tab_offers_where_he_goes_at_this_hour() {
        let mut i = Index::from([row("https://mail.example/", "", TODAY), row("https://www.news.example/today", "", TODAY), row("https://open.example/", "", TODAY)]);
        i.openings.insert(("news.example".into(), 8, String::new()), Opening { site: "news.example".into(), slot: 8, after: String::new(), uses: 5.0, day: TODAY });
        let open = HashSet::from(["open.example".to_owned()]);
        assert_eq!(urls(&i.suggest("", &open, 9, 8, TODAY)), ["https://www.news.example/today", "https://mail.example/"]);
        assert_eq!(urls(&i.suggest("", &open, 20, 1, TODAY)), ["https://mail.example/"]);
    }

    #[test]
    fn letters_of_any_script_are_found() {
        let i = Index::from([row("https://x.example/", "Ärzte im Überblick — 東京の天気", TODAY)]);
        for q in ["ärzte", "überb", "東京", "天気 ärz"] {
            assert_eq!(i.complete(q, 8, TODAY).pages.len(), 1, "{q}");
            assert_eq!(i.search(q, 8).len(), 1, "{q}");
        }
    }

    #[test]
    fn a_listing_has_every_page_the_latest_first() {
        let mut i = Index::from((0..1000).map(|n| row(&format!("https://a{n}.example/"), if n % 2 == 0 { "Even" } else { "Odd" }, f64::from(n))));
        let read = |i: &Index, q: &str| -> Vec<(u32, u32, f64)> {
            let four = |b: &[u8]| u32::from_le_bytes(b.try_into().unwrap());
            i.listing(q).chunks(16).map(|b| (four(&b[..4]), four(&b[4..8]), f64::from_le_bytes(b[8..].try_into().unwrap()))).collect()
        };
        let all = read(&i, "");
        assert_eq!((all.len(), read(&i, "even").len()), (1000, 500));
        assert!(all.windows(2).all(|w| w[0].2 >= w[1].2));
        assert_eq!(i.at(all[0].0).unwrap().url, "https://a999.example/");
        // Another title, another stamp; a page gone has no place.
        i.put(row("https://a999.example/", "New", 999.0));
        assert_ne!(read(&i, "")[0].1, all[0].1);
        i.take("https://a998.example/");
        assert_eq!((read(&i, "").len(), i.at(all[1].0)), (999, None));
    }

    #[test]
    fn a_site_on_a_port_is_filled_in_with_it() {
        let i = Index::from([row("http://workshop.example:8080/plans", "Plans", 9.0), row("https://willow.example/a:b", "Willow", 9.0)]);
        assert_eq!(i.complete("work", 8, TODAY).fill.as_deref(), Some("workshop.example:8080"));
        assert_eq!(i.complete("wil", 8, TODAY).fill.as_deref(), Some("willow.example"));
    }
}
