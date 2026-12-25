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
    /// Address, title, and both in lower case, the address bare: one piece of memory a page.
    text: Box<str>,
    url: u32,
    title: u32,
    bare: u32,
    /// Which site it's of, in `Index::sites`.
    site: u32,
    visits: i64,
    last: f64,
    frecency: f64,
}

impl Page {
    fn url(&self) -> &str {
        &self.text[..self.url as usize]
    }
    fn title(&self) -> &str {
        &self.text[self.url as usize..self.title as usize]
    }
    fn bare(&self) -> &str {
        &self.text[self.title as usize..self.bare as usize]
    }
    /// The bare address, a line end, and the title, in lower case.
    fn lower(&self) -> &str {
        &self.text[self.title as usize..]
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
    pages: HashMap<Box<str>, Page>,
    /// The addresses' keys in `pages`, the most frecent first.
    order: Vec<(f64, Box<str>)>,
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

fn before(a: &(f64, Box<str>), b: &(f64, Box<str>)) -> std::cmp::Ordering {
    b.0.total_cmp(&a.0).then_with(|| a.1.cmp(&b.1))
}

/// Whether a word of the text starts where `at` is.
fn starts_word(text: &str, at: usize, word: &str) -> bool {
    !word.starts_with(char::is_alphanumeric) || !text[..at].ends_with(char::is_alphanumeric)
}

impl Index {
    pub fn len(&self) -> usize {
        self.pages.len()
    }

    pub fn from(rows: impl IntoIterator<Item = Row>) -> Index {
        let mut i = Index::default();
        for r in rows {
            let key: Box<str> = r.url.as_str().into();
            let page = i.page(r);
            i.order.push((page.frecency, key.clone()));
            i.pages.insert(key, page);
        }
        i.order.sort_by(before);
        i
    }

    fn page(&mut self, r: Row) -> Page {
        let lower = bare(&r.url).to_lowercase();
        let title = r.title.to_lowercase();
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
        let url = r.url.len();
        let shown = url + r.title.len();
        let end = shown + lower.len();
        Page {
            text: [r.url.as_str(), &r.title, &lower, "\n", &title].concat().into(),
            url: url as u32,
            title: shown as u32,
            bare: end as u32,
            site: n,
            visits: r.visits,
            last: r.last,
            frecency: r.frecency,
        }
    }

    pub fn get(&self, url: &str) -> Option<Row> {
        self.pages.get(url).map(|p| Row { url: p.url().into(), title: p.title().into(), visits: p.visits, last: p.last, frecency: p.frecency })
    }

    pub fn title(&self, url: &str) -> Option<&str> {
        self.pages.get(url).map(Page::title).filter(|t| !t.is_empty())
    }

    /// Whether any page is of this host, `www.` aside.
    pub fn knows(&self, host: &str) -> bool {
        self.site_of.get(site(host)).is_some_and(|n| self.sites[*n as usize].1 > 0)
    }

    pub fn put(&mut self, r: Row) {
        self.take(&r.url.clone());
        let key: Box<str> = r.url.as_str().into();
        let page = self.page(r);
        let place = (page.frecency, key.clone());
        let at = self.order.partition_point(|o| before(o, &place).is_lt());
        self.order.insert(at, place);
        self.pages.insert(key, page);
    }

    pub fn take(&mut self, url: &str) -> bool {
        let Some(p) = self.pages.remove(url) else { return false };
        self.sites[p.site as usize].1 -= 1;
        let place = (p.frecency, url.into());
        if let Ok(at) = self.order.binary_search_by(|o| before(o, &place)) {
            self.order.remove(at);
        }
        true
    }

    fn by_frecency(&self) -> impl Iterator<Item = &Page> {
        self.order.iter().filter_map(|(_, url)| self.pages.get(url))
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
            return self.by_frecency().find(|p| p.bare().len() > typed.len() && p.bare().starts_with(typed)).map(|p| bare(p.url()).into());
        }
        let mut score: HashMap<u32, f64> =
            (0u32..).zip(&self.sites).filter(|(_, (name, n))| *n > 0 && name.len() > typed.len() && name.starts_with(typed)).map(|(i, _)| (i, 0.0)).collect();
        if score.is_empty() {
            return None;
        }
        // A site's score is the sum of its pages' scores today.
        for p in self.pages.values() {
            if let Some(s) = score.get_mut(&p.site) {
                *s += (FADE * (p.frecency - today)).exp();
            }
        }
        let name = |i: u32| &*self.sites[i as usize].0;
        score
            .into_iter()
            .max_by(|a, b| a.1.total_cmp(&b.1).then_with(|| name(b.0).len().cmp(&name(a.0).len())).then_with(|| name(b.0).cmp(name(a.0))))
            .map(|(i, _)| name(i).into())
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
        for p in self.by_frecency() {
            let frecency = POINTS * p.frecency;
            if best.len() == room && best.last().is_none_or(|b| frecency + most <= b.0) {
                break;
            }
            let Some(points) = points(p, &find) else { continue };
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
            rank.into_iter().filter(|(_, r)| *r >= picks::FORGOTTEN).filter_map(|(url, r)| Some((r, self.pages.get(url)?))).collect();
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

    /// Every word, somewhere in the address or the title; the latest first.
    pub fn search(&self, query: &str, limit: usize) -> Vec<Visit> {
        let query = query.to_lowercase();
        let find: Vec<memmem::Finder> = query.split_whitespace().map(|w| memmem::Finder::new(w.as_bytes())).collect();
        let mut all: Vec<&Page> = self.pages.values().filter(|p| find.iter().all(|f| f.find(p.lower().as_bytes()).is_some())).collect();
        let later = |a: &&Page, b: &&Page| b.last.total_cmp(&a.last).then_with(|| a.url().cmp(b.url()));
        if all.len() > limit && limit > 0 {
            all.select_nth_unstable_by(limit - 1, later);
        }
        all.truncate(limit);
        all.sort_by(later);
        all.into_iter().map(Page::visit).collect()
    }
}

fn points(p: &Page, find: &[(&str, memmem::Finder)]) -> Option<f64> {
    let (lower, mut sum) = (p.lower(), 0.0);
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
}
