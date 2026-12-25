//! Turning a part's syncing off and on, and moving to another account.
//!
//! Off: what the part holds is copied apart, and a note is kept of what it held then. On again:
//! what changed here since is taken from the difference, so a visit counts once and what another
//! device did meanwhile stays.

use std::collections::HashMap;
use std::path::Path;

use aza_store::Db;
use aza_store::rusqlite::params;
use aza_sync::{Error, Result, Sync, SyncTx, Value};
use serde_json::Value as Json;

use crate::records::{Records, here, set_here};
use crate::schema::Part;

type Row = Vec<Value>;

fn rows(db: &Db<'_>, collection: &str, fields: &[&str]) -> aza_store::Result<Vec<(String, Row)>> {
    let columns: String = fields.iter().map(|f| format!(", \"{f}\"")).collect();
    db.query(&format!("SELECT id{columns} FROM \"{collection}\""), (), |r| {
        Ok((r.get(0)?, (0..fields.len()).map(|n| r.get(n + 1)).collect::<aza_store::rusqlite::Result<Row>>()?))
    })
}

type All = Vec<(&'static str, &'static [&'static str], Vec<(String, Row)>)>;

async fn all(sync: &Sync, part: Part) -> Result<All> {
    let read = sync.store().read(move |db| part.collections().iter().map(|(c, f)| Ok((*c, *f, rows(db, c, f)?))).collect());
    Ok(read.await?)
}

fn number(v: &Value) -> i64 {
    v.as_int().unwrap_or(0)
}

fn note(row: &Row) -> String {
    let json = |v: &Value| match v {
        Value::Null => Json::Null,
        Value::Int(n) => (*n).into(),
        Value::Real(n) => serde_json::json!({ "r": n.to_bits().to_string() }),
        Value::Text(t) => t.as_str().into(),
        Value::Blob(_) => Json::Null,
    };
    Json::Array(row.iter().map(json).collect()).to_string()
}

fn noted(text: &str) -> Row {
    let value = |j: &Json| match j {
        Json::Number(n) => n.as_i64().map_or(Value::Null, Value::Int),
        Json::String(s) => Value::Text(s.clone()),
        Json::Object(o) => o["r"].as_str().and_then(|b| b.parse().ok()).map_or(Value::Null, |b| Value::Real(f64::from_bits(b))),
        _ => Value::Null,
    };
    serde_json::from_str::<Vec<Json>>(text).unwrap_or_default().iter().map(value).collect()
}

/// Writes a whole record, its count included.
fn insert(tx: &SyncTx<'_>, c: &str, fields: &[&str], id: &str, row: &Row) -> Result<()> {
    let counter = |f: &str| (c, f) == ("pages", "visits");
    tx.insert(c, id, fields.iter().zip(row).filter(|(f, _)| !counter(f)).map(|(f, v)| (*f, v.clone())))?;
    fields.iter().zip(row).filter(|(f, _)| counter(f)).try_for_each(|(f, v)| tx.add(c, id, f, number(v)).map(drop))
}

/// Files the rows name, from one store's folder to the other's.
async fn files(from: &Sync, to: &Sync, all: &All) -> Result<()> {
    for (_, fields, rows) in all.iter().filter(|(c, ..)| *c == "settings") {
        let at = fields.iter().position(|f| *f == "file");
        for hash in rows.iter().filter_map(|(_, r)| r[at?].as_text()) {
            if let Ok(path) = from.fetch(hash).await {
                to.add_file(&path).await?;
            }
        }
    }
    Ok(())
}

fn refill(tx: &SyncTx<'_>, all: &All) -> Result<()> {
    for (c, fields, rows) in all {
        tx.clear(c)?;
        rows.iter().try_for_each(|(id, row)| insert(tx, c, fields, id, row))?;
    }
    Ok(())
}

impl Records {
    /// `me`: this device among the tabs' devices.
    pub async fn turn(&self, part: Part, on: bool, me: &str) -> Result<()> {
        if self.is_on(part) == on {
            return Ok(());
        }
        let off = self.off_with(part, on);
        if on { self.turn_on(part, off).await? } else { self.turn_off(part, off, me.to_owned()).await? }
        self.mark(part, on);
        Ok(())
    }

    async fn turn_off(&self, part: Part, off: String, me: String) -> Result<()> {
        let (account, apart) = (self.account(), self.apart());
        if part == Part::Tabs {
            // The others stop showing this device's.
            return account
                .write(move |tx| {
                    tx.erase("devices", &me)?;
                    Ok(set_here(tx.store()?, "off", &off)?)
                })
                .await;
        }
        let held = all(&account, part).await?;
        files(&account, &apart, &held).await?;
        let copy = held.clone();
        // This first: stopped in between, the part is still on and this is written over next time.
        apart.write(move |tx| refill(tx, &copy)).await?;
        account
            .write(move |tx| {
                let store = tx.store()?;
                for (c, _, rows) in &held {
                    store.run("DELETE FROM apart WHERE c = ?1", [c])?;
                    for (id, row) in rows {
                        store.run("INSERT INTO apart (c, id, v) VALUES (?1, ?2, ?3)", params![c, id, note(row)])?;
                    }
                }
                Ok(set_here(store, "off", &off)?)
            })
            .await
    }

    async fn turn_on(&self, part: Part, off: String) -> Result<()> {
        let account = self.account();
        if part == Part::Tabs {
            return account.write(move |tx| Ok(set_here(tx.store()?, "off", &off)?)).await;
        }
        let apart = self.apart();
        let held = all(&apart, part).await?;
        files(&apart, &account, &held).await?;
        account
            .write(move |tx| {
                for (c, fields, rows) in &held {
                    let mut then: HashMap<String, Row> = tx
                        .store()?
                        .query("SELECT id, v FROM apart WHERE c = ?1", [c], |r| Ok((r.get(0)?, noted(&r.get::<_, String>(1)?))))?
                        .into_iter()
                        .collect();
                    for (id, row) in rows {
                        match then.remove(id) {
                            None => insert(tx, c, fields, id, row)?,
                            Some(old) if old == *row => {}
                            Some(old) => changed(tx, c, fields, id, &old, row)?,
                        }
                    }
                    // Taken out here since.
                    then.keys().try_for_each(|id| tx.erase(c, id).map(drop))?;
                    tx.store()?.run("DELETE FROM apart WHERE c = ?1", [c])?;
                }
                Ok(set_here(tx.store()?, "off", &off)?)
            })
            .await?;
        apart.write(move |tx| part.collections().iter().try_for_each(|(c, _)| tx.clear(c))).await?;
        Ok(apart.store().scrub().await?)
    }

    /// Before connecting: these records belong to `identity` from now on. Records that are
    /// another account's are copied to a new store first, which this one then holds. True if so,
    /// and whoever holds the old engine takes the new one.
    pub async fn belong_to(&self, identity: &str) -> Result<bool> {
        let held = self.here("identity").await?;
        let Some(folder) = self.folder.clone().filter(|_| held.is_some_and(|h| h != identity)) else {
            self.set_here_now("identity", identity.into())?;
            return Ok(false);
        };
        let account = self.account();
        let next = folder.join("Records.next");
        let _ = std::fs::remove_dir_all(&next);
        let new = Records::fresh(&next);
        for part in Part::ALL {
            let held = all(&account, part).await?;
            files(&account, &new, &held).await?;
            new.write(move |tx| refill(tx, &held)).await?;
        }
        let own = account.store().read(|db| {
            let table = |t: &str, n: usize| {
                db.query(&format!("SELECT * FROM {t}"), (), |r| (0..n).map(|c| r.get::<_, Value>(c)).collect::<aza_store::rusqlite::Result<Row>>())
            };
            Ok([("here", table("here", 2)?), ("apart", table("apart", 3)?), ("downloads", table("downloads", 6)?)])
        });
        let (own, identity) = (own.await?, identity.to_owned());
        let write = new.store().write(move |tx| {
            for (t, rows) in &own {
                for row in rows {
                    let marks = vec!["?"; row.len()].join(", ");
                    tx.run(&format!("INSERT OR REPLACE INTO {t} VALUES ({marks})"), aza_store::rusqlite::params_from_iter(row))?;
                }
            }
            set_here(tx, "identity", &identity)?;
            // Said last: a copy without it was cut short.
            set_here(tx, "whole", "1")
        });
        write.await?;
        new.store().close().await?;
        account.store().close().await?;
        settle(&folder);
        self.replace_account(&folder);
        self.account().ready().await?;
        self.account().importer(crate::import::item).await?;
        Ok(true)
    }
}

fn changed(tx: &SyncTx<'_>, c: &str, fields: &[&str], id: &str, old: &Row, new: &Row) -> Result<()> {
    if tx.store()?.one(&format!("SELECT 1 FROM \"{c}\" WHERE id = ?1"), [id], |_| Ok(()))?.is_none() {
        // Erased by another device meanwhile, and used here since.
        return insert(tx, c, fields, id, new);
    }
    for ((f, a), b) in fields.iter().zip(old).zip(new).filter(|((_, a), b)| a != b) {
        if (c, *f) == ("pages", "visits") {
            tx.add(c, id, f, number(b) - number(a))?;
        } else {
            tx.set(c, id, f, b.clone())?;
        }
    }
    Ok(())
}

/// Finishes a move to another account that was cut short: the new store takes the old one's
/// place if it was whole, and goes if it wasn't.
pub(crate) fn settle(folder: &Path) {
    let (now, next, old) = (folder.join("Records"), folder.join("Records.next"), folder.join("Records.old"));
    if next.exists() {
        if whole(&next).unwrap_or(false) {
            if now.exists() {
                let _ = std::fs::remove_dir_all(&old);
                let _ = std::fs::rename(&now, &old);
            }
            let _ = std::fs::rename(&next, &now);
        } else {
            let _ = std::fs::remove_dir_all(&next);
        }
    }
    if old.exists() && now.exists() {
        let _ = std::fs::remove_dir_all(&old);
    }
}

fn whole(folder: &Path) -> Result<bool> {
    let store = Records::fresh(folder);
    let is = store.store().read(|db| here(db, "whole")).wait().map_err(Error::from);
    store.store().close().wait()?;
    Ok(is?.is_some())
}
