//! File details have a different owner, database and lifetime from the space
//! map. A slow writer never holds up folder aggregation. Once the bounded
//! queue fills we preserve FIFO order by spilling subsequent batches into
//! an unlinked, private file and handing it off after the space commit.
use crate::parallel::{Metadata, Record};
use crate::{Request, Result};
use rusqlite::params;
use serde::{Deserialize, Serialize};
use std::fs::{File, OpenOptions};
use std::io::{BufReader, BufWriter, Seek, Write};
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};
use std::sync::mpsc::{self, SyncSender, TrySendError};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

#[derive(Serialize, Deserialize)]
enum Item {
    Remove(i64),
    RemoveFile(i64, i64, String),
    File {
        key: i64,
        parent: i64,
        name: String,
        meta: Metadata,
        policy: i32,
        detail: Option<String>,
        bytes: i64,
        logical: i64,
    },
}
enum Message {
    Batch(Vec<Item>),
    Done(Option<File>),
}

pub struct Writer {
    tx: SyncSender<Message>,
    thread: Option<JoinHandle<Option<Duration>>>,
    rows: Vec<Item>,
    spill: Option<BufWriter<File>>,
    path: PathBuf,
    failed: bool,
}

impl Writer {
    pub fn start(request: &Request) -> Self {
        let (tx, rx) = mpsc::sync_channel(64);
        let path = PathBuf::from(&request.database);
        let temporary = path.with_extension("buffer");
        let previous = request.previous.clone();
        let generation = request.token().to_owned();
        let thread = thread::Builder::new()
            .name("file index".into())
            .spawn(move || write_catalog(&path, previous.as_deref(), &generation, rx).ok())
            .ok();
        Self {
            tx,
            thread,
            rows: Vec::new(),
            spill: None,
            path: temporary,
            failed: false,
        }
    }

    pub fn file(&mut self, record: Record, bytes: i64, logical: i64) {
        let verdict = record.verdict;
        debug_assert_eq!(verdict.category, "files");
        self.push(Item::File {
            key: record.key,
            parent: record.parent,
            name: record.name,
            meta: record.metadata,
            policy: verdict.policy,
            detail: (verdict.reason != "protected").then(|| verdict.reason.to_owned()),
            bytes,
            logical,
        });
    }

    pub fn remove(&mut self, parent: i64) {
        self.push(Item::Remove(parent));
    }

    pub fn remove_file(&mut self, key: i64, parent: i64, name: String) {
        self.push(Item::RemoveFile(key, parent, name));
    }

    fn push(&mut self, row: Item) {
        if self.failed {
            return;
        }
        self.rows.push(row);
        if self.rows.len() == 256 && self.flush().is_err() {
            self.failed = true;
        }
    }

    fn flush(&mut self) -> Result<()> {
        if self.rows.is_empty() {
            return Ok(());
        }
        let rows = std::mem::take(&mut self.rows);
        let rows = if self.spill.is_none() {
            match self.tx.try_send(Message::Batch(rows)) {
                Ok(()) => return Ok(()),
                Err(TrySendError::Full(Message::Batch(rows))) => {
                    self.spill = Some(spool(&self.path)?);
                    rows
                }
                _ => return Err("writer exited".into()),
            }
        } else {
            rows
        };
        serde_json::to_writer(self.spill.as_mut().unwrap(), &rows)?;
        Ok(())
    }

    pub fn finish(mut self) -> Option<JoinHandle<Option<Duration>>> {
        if self.failed || self.flush().is_err() {
            return None;
        }
        let file = match self.spill.take() {
            Some(mut writer) => {
                writer.flush().ok()?;
                Some(writer.into_inner().ok()?)
            }
            None => None,
        };
        self.tx.send(Message::Done(file)).ok()?;
        self.thread.take()
    }
}

const SCHEMA: &str = "CREATE TABLE nodes(
    id INTEGER PRIMARY KEY,parent INTEGER,name TEXT,allocated INTEGER,logical INTEGER,
    modified INTEGER,accessed INTEGER,dev INTEGER,inode INTEGER,changed INTEGER,nanos INTEGER,
    policy INTEGER NOT NULL,detail TEXT,
    folder INTEGER AS (0) VIRTUAL,last INTEGER AS (id) VIRTUAL,
    files INTEGER AS (1) VIRTUAL,category TEXT AS ('files') VIRTUAL,
    reason TEXT AS (ifnull(detail,'protected')) VIRTUAL,
    partial INTEGER AS (0) VIRTUAL,picked INTEGER AS (0) VIRTUAL,
    CHECK(policy=0 OR (dev IS NOT NULL AND inode IS NOT NULL AND changed IS NOT NULL AND nanos IS NOT NULL)));
   CREATE INDEX children ON nodes(parent,allocated DESC);
   CREATE INDEX large_files ON nodes(allocated DESC,id) WHERE folder=0 AND allocated>=10000000;
   CREATE INDEX selection ON nodes(id) WHERE picked=1;";

fn write_catalog(
    path: &Path,
    previous: Option<&str>,
    generation: &str,
    rx: mpsc::Receiver<Message>,
) -> Result<Duration> {
    let db = crate::open_inventory(path, previous)?;
    if previous.is_none() {
        db.execute_batch(SCHEMA)?;
    }
    let mut insert = db.prepare("INSERT INTO nodes VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)")?;
    let mut remove = db.prepare("DELETE FROM nodes WHERE parent=?")?;
    let mut remove_file = db.prepare("DELETE FROM nodes WHERE id=? AND parent=? AND name=?")?;
    let mut write = |items: Vec<Item>| -> Result<()> {
        for row in items {
            match row {
                Item::Remove(parent) => {
                    remove.execute([parent])?;
                }
                Item::RemoveFile(key, parent, name) => {
                    if remove_file.execute(params![key, parent, name])? != 1 {
                        return Err("missing prior file".into());
                    }
                }
                Item::File {
                    key,
                    parent,
                    name,
                    meta,
                    policy,
                    detail,
                    bytes,
                    logical,
                } => {
                    let eligible = policy > 0;
                    let identity = eligible || parent == crate::scheduler::ROOT;
                    insert.execute(params![
                        key,
                        parent,
                        name,
                        bytes,
                        logical,
                        meta.modified,
                        meta.accessed,
                        identity.then_some(meta.device),
                        identity.then_some(meta.inode),
                        eligible.then_some(meta.changed),
                        eligible.then_some(meta.nanos),
                        policy,
                        detail
                    ])?;
                }
            }
        }
        Ok(())
    };

    let mut time = Duration::ZERO;
    loop {
        let message = rx.recv()?;
        let t = Instant::now();
        match message {
            Message::Batch(batch) => write(batch)?,
            Message::Done(file) => {
                if let Some(mut file) = file {
                    file.rewind()?;
                    let reader = BufReader::with_capacity(128 * 1024, file);
                    for rows in
                        serde_json::Deserializer::from_reader(reader).into_iter::<Vec<Item>>()
                    {
                        write(rows?)?;
                    }
                }
                crate::commit(&db, generation)?;
                return Ok(time + t.elapsed());
            }
        }
        time += t.elapsed();
    }
}

fn spool(path: &Path) -> Result<BufWriter<File>> {
    let f = OpenOptions::new()
        .create_new(true)
        .read(true)
        .write(true)
        .mode(0o600)
        .open(path)?;
    std::fs::remove_file(path)?;
    Ok(BufWriter::with_capacity(128 * 1024, f))
}
