//! The space map owns directory totals and their contributions. Only unfinished
//! folders need in-memory state during traversal. Completed descendants are
//! folded into their parent and UI snapshots can be discarded after each tick.
use crate::parallel::{Batch, Observation, Record, Skip};
use crate::scheduler::{Pool, ROOT, STRIDE};
use crate::{rules, Progress, Result, Totals};
use rusqlite::{params, Connection, OptionalExtension, Statement};
use serde::Serialize;
use std::collections::HashMap;
use std::io::{self, Write};
use std::sync::mpsc::{Receiver, RecvTimeoutError};
use std::time::{Duration, Instant};

#[derive(Serialize, Clone)]
struct Large {
    path: String,
    bytes: i64,
}

#[derive(Serialize, Clone)]
struct Entry {
    id: i64,
    name: String,
    bytes: i64,
    files: i64,
    folder: bool,
    partial: bool,
    finished: bool,
    blocked: bool,
}

#[derive(Serialize, Clone)]
pub struct Frame {
    id: i64,
    path: String,
    finished: bool,
    partial: bool,
    blocked: bool,
    items: Vec<Entry>,
    more: bool,
    largest: Vec<Large>,
    historical: bool,
}

// Per-directory contributions are independent of its descendants. A shallow
// refresh replaces these numbers and propagates only the resulting delta.
#[derive(Default, Clone)]
pub struct Local {
    pub own: Totals,
    pub available: i64,
    pub eligible: i64,
    pub failures: u64,
    pub placeholders: u64,
    pub links: u64,
    pub duplicates: u64,
    pub mounts: u64,
    pub omitted: u64,
}
impl Local {
    pub fn apply(&self, progress: &mut Progress, eligible: &mut Totals, add: bool) -> Result<()> {
        fn adjust(n: &mut u64, amount: u64, add: bool) -> Result<()> {
            *n = if add {
                n.checked_add(amount)
            } else {
                n.checked_sub(amount)
            }
            .ok_or("invalid counters")?;
            Ok(())
        }
        adjust(&mut progress.failures, self.failures, add)?;
        adjust(&mut progress.placeholders, self.placeholders, add)?;
        adjust(&mut progress.links, self.links, add)?;
        adjust(&mut progress.duplicates, self.duplicates, add)?;
        adjust(&mut progress.mounts, self.mounts, add)?;
        adjust(&mut progress.omitted, self.omitted, add)?;
        let sign = if add { 1 } else { -1 };
        eligible.allocated += sign * self.available;
        eligible.files += sign * self.eligible;
        Ok(())
    }
}
struct Folder {
    record: Record,
    path: String,
    measured: Totals,
    local: Local,
    pending: usize,
    last: Option<i64>,
    partial: bool,
}

pub struct Index<'db> {
    db: &'db Connection,
    nodes: Statement<'db>,
    paths: Statement<'db>,
    regions: Statement<'db>,
    open: HashMap<i64, Folder>,
    pub progress: Progress,
    largest: Vec<Large>,
    pub eligible: Totals,
    pub max_id: i64,
    pub detail: Option<crate::catalog::Writer>,
    interactive: bool,
    batches: u64,
    region_count: usize,
    writer_time: Duration,
}

impl<'db> Index<'db> {
    pub fn new(db: &'db Connection, record: Record, request: &crate::Request) -> Result<Self> {
        db.execute_batch(
            "CREATE TABLE folders(
                id INTEGER PRIMARY KEY, parent INTEGER NOT NULL, name TEXT NOT NULL,
                last INTEGER,allocated INTEGER,logical INTEGER,files INTEGER,
                modified INTEGER,accessed INTEGER,dev INTEGER,inode INTEGER,owner INTEGER,
                reason TEXT,partial INTEGER,
                own_bytes INTEGER,own_logical INTEGER,own_files INTEGER,available INTEGER,eligible INTEGER,
                failures INTEGER,placeholders INTEGER,links INTEGER,duplicates INTEGER,mounts INTEGER,omitted INTEGER,
                folder INTEGER AS (1) VIRTUAL,category TEXT AS ('files') VIRTUAL,
                policy INTEGER AS (0) VIRTUAL,picked INTEGER AS (0) VIRTUAL,
                changed INTEGER AS (0) VIRTUAL,nanos INTEGER AS (0) VIRTUAL);
             CREATE INDEX children ON folders(parent,allocated DESC);
             CREATE UNIQUE INDEX names ON folders(parent,name);
             CREATE UNIQUE INDEX identities ON folders(dev,inode);
             CREATE TABLE dirs(id INTEGER PRIMARY KEY,path TEXT);
             CREATE TABLE summary(category TEXT PRIMARY KEY,allocated INTEGER,available INTEGER,files INTEGER,eligible INTEGER);
             CREATE TABLE issues(path TEXT,code INTEGER,owner INTEGER);
             CREATE TABLE regions(ancestor INTEGER NOT NULL,lo INTEGER NOT NULL,hi INTEGER NOT NULL,
                PRIMARY KEY(ancestor,lo)) WITHOUT ROWID;
             CREATE TABLE patches(parent INTEGER PRIMARY KEY,lo INTEGER NOT NULL);
             CREATE TABLE hardlinks(parent INTEGER NOT NULL,name TEXT NOT NULL,dev INTEGER,ino INTEGER,counted INTEGER,
                PRIMARY KEY(parent,name)) WITHOUT ROWID;
             CREATE INDEX shared_by ON hardlinks(dev,ino);
             CREATE TABLE counters(directories,failures,placeholders,links,duplicates,mounts,omitted);"
        )?;
        let mut index = Self::attach(db, request)?;
        let path = record.name.clone();
        index.enter(record, path)?;
        Ok(index)
    }

    pub fn attach(db: &'db Connection, request: &crate::Request) -> Result<Self> {
        crate::wide::prepare(db, request)?;
        Ok(Self {
            db,
            nodes: db.prepare(
                "INSERT INTO folders VALUES
                (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
            )?,
            paths: db.prepare("INSERT INTO dirs VALUES (?,?)")?,
            regions: db.prepare("INSERT INTO regions VALUES (?,?,?)")?,
            open: HashMap::new(),
            progress: Progress::default(),
            largest: Vec::new(),
            eligible: Totals::default(),
            max_id: ROOT,
            interactive: request.interactive,
            detail: Some(crate::catalog::Writer::start(request)),
            batches: 0,
            region_count: 0,
            writer_time: Duration::ZERO,
        })
    }

    fn enter(&mut self, record: Record, path: String) -> Result<()> {
        if record.parent != 0 {
            self.open
                .get_mut(&record.parent)
                .ok_or("missing parent directory")?
                .pending += 1;
        }
        self.progress.directories += 1;
        self.paths.execute(params![record.key, path])?;
        self.max_id = self.max_id.max(record.key);
        self.open.insert(
            record.key,
            Folder {
                record,
                path,
                measured: Totals::default(),
                local: Local::default(),
                pending: 0,
                last: None,
                partial: false,
            },
        );
        Ok(())
    }

    pub fn insert(
        &mut self,
        record: &Record,
        usage: &Totals,
        local: &Local,
        last: i64,
        partial: bool,
    ) -> Result<()> {
        let meta = &record.metadata;
        self.nodes.execute(params![
            record.key,
            record.parent,
            record.name,
            last,
            usage.allocated,
            usage.logical,
            usage.files,
            meta.modified,
            meta.accessed,
            meta.device,
            meta.inode,
            meta.owner,
            record.verdict.reason,
            partial,
            local.own.allocated,
            local.own.logical,
            local.own.files,
            local.available,
            local.eligible,
            local.failures,
            local.placeholders,
            local.links,
            local.duplicates,
            local.mounts,
            local.omitted
        ])?;
        Ok(())
    }

    pub fn hardlink(
        &self,
        parent: i64,
        key: crate::fs::Id,
        name: &str,
        counted: bool,
    ) -> Result<()> {
        self.db
            .prepare_cached("INSERT INTO hardlinks VALUES (?,?,?,?,?)")?
            .execute(params![
                parent,
                name,
                key.0 as u32 as i64,
                key.1 as i64,
                counted
            ])?;
        Ok(())
    }

    fn file(&mut self, record: Record, allocated: i64, logical: i64) -> Result<()> {
        let parent = self
            .open
            .get_mut(&record.parent)
            .ok_or("file without parent")?;
        if self.interactive
            && allocated >= 10_000_000
            && (self.largest.len() < 50
                || self
                    .largest
                    .last()
                    .is_some_and(|tail| allocated > tail.bytes))
        {
            let path = format!("{}/{}", parent.path.trim_end_matches('/'), record.name);
            // Bound a frame even for unusually deep directories. The full
            // result retains every name, even if it won't fit in a preview.
            if path.len() <= 4096 {
                self.largest.push(Large {
                    path,
                    bytes: allocated,
                });
                self.largest.sort_by_key(|v| std::cmp::Reverse(v.bytes));
                self.largest.truncate(50);
            }
        }
        let usage = Totals {
            allocated,
            logical,
            files: 1,
        };
        parent.measured.add(&usage);
        parent.local.own.add(&usage);
        self.progress.totals.add(&usage);
        if record.verdict.policy != rules::LOCKED {
            parent.local.available += allocated;
            parent.local.eligible += 1;
            self.eligible.add(&usage);
        }
        self.max_id = self.max_id.max(record.key);
        self.detail
            .as_mut()
            .unwrap()
            .file(record, allocated, logical);
        Ok(())
    }

    fn close(&mut self, mut key: i64, last: i64, blocked: Option<&'static str>) -> Result<()> {
        let folder = self.open.get_mut(&key).ok_or("unknown directory")?;
        folder.last = Some(last);
        if let Some(reason) = blocked {
            self.progress.directories = self.progress.directories.saturating_sub(1);
            folder.record.verdict.reason = reason;
            folder.partial = true;
        }
        // A parent can finish enumerating long before a delegated child. Only
        // collapse it when both the enumeration and every child have finished.
        while key != 0 {
            let entry = self.open.get(&key).ok_or("missing directory")?;
            if entry.pending != 0 || entry.last.is_none() {
                break;
            }
            let entry = self.open.remove(&key).unwrap();
            let end = if key == ROOT {
                self.max_id
            } else {
                entry.last.unwrap()
            };
            let parent = entry.record.parent;
            if key != ROOT && key % STRIDE == 1 {
                self.region_count += 1;
                let mut ancestor = parent;
                while ancestor > ROOT {
                    self.regions.execute(params![ancestor, key, end])?;
                    ancestor = self
                        .open
                        .get(&ancestor)
                        .ok_or("missing ancestor")?
                        .record
                        .parent;
                }
            }
            self.insert(
                &entry.record,
                &entry.measured,
                &entry.local,
                end,
                entry.partial,
            )?;
            if parent != 0 {
                let owner = self.open.get_mut(&parent).ok_or("child without parent")?;
                owner.measured.add(&entry.measured);
                owner.partial |= entry.partial;
                owner.pending = owner.pending.checked_sub(1).ok_or("extra child")?;
            } else if entry.measured.allocated != self.progress.totals.allocated
                || entry.measured.files != self.progress.totals.files
                || entry.measured.logical != self.progress.totals.logical
            {
                return Err("partial inventory".into());
            }
            key = parent;
        }
        Ok(())
    }

    fn consume_batch(&mut self, batch: Batch) -> Result<()> {
        for row in batch {
            match row {
                Observation::Enter(record, path) => self.enter(record, path)?,
                Observation::File(record, allocated, logical, wide) => {
                    if wide {
                        crate::wide::remember(self.db, &record, allocated, logical)?;
                    }
                    self.file(record, allocated, logical)?
                }
                Observation::Close { key, last, blocked } => self.close(key, last, blocked)?,
                Observation::HardLink(parent, key, name, counted) => {
                    self.hardlink(parent, key, &name, counted)?
                }
                Observation::Issue(key, path, code) => {
                    self.progress.failures += 1;
                    let f = self.open.get_mut(&key).ok_or("orphan issue")?;
                    f.partial = true;
                    f.local.failures += 1;
                    if self.progress.failures <= 128 {
                        self.db.execute(
                            "INSERT INTO issues VALUES (?,?,?)",
                            params![path, code, key],
                        )?;
                    }
                }
                Observation::Skipped(key, reason) => {
                    let local = &mut self.open.get_mut(&key).ok_or("orphan skip")?.local;
                    match reason {
                        Skip::Link => {
                            self.progress.links += 1;
                            local.links += 1;
                        }
                        Skip::Duplicate => {
                            self.progress.duplicates += 1;
                            local.duplicates += 1;
                        }
                        Skip::Namespace => {
                            self.progress.omitted += 1;
                            local.omitted += 1;
                        }
                        Skip::Cloud => {
                            self.progress.placeholders += 1;
                            local.placeholders += 1;
                        }
                        Skip::Mount => {
                            self.progress.mounts += 1;
                            local.mounts += 1;
                        }
                    }
                    if matches!(reason, Skip::Cloud | Skip::Mount) {
                        self.open.get_mut(&key).ok_or("orphan skip")?.partial = true;
                    }
                }
            }
        }
        Ok(())
    }

    fn visible(&self, id: i64) -> Result<Vec<Entry>> {
        let mut rows = self
            .db
            .prepare_cached(
                "SELECT id,name,allocated,files,folder,partial,reason IN ('denied','unavailable')
             FROM folders INDEXED BY children WHERE parent=?
             ORDER BY allocated DESC,id LIMIT 101",
            )?
            .query_map([id], |r| {
                Ok(Entry {
                    id: r.get(0)?,
                    name: r.get(1)?,
                    bytes: r.get(2)?,
                    files: r.get(3)?,
                    folder: r.get(4)?,
                    partial: r.get(5)?,
                    blocked: r.get(6)?,
                    finished: true,
                })
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        // Only unfinished descendants remain in 'open'. Their direct counters
        // include completed children already, so each file contributes once.
        let mut live = HashMap::<i64, Entry>::new();
        for folder in self.open.values() {
            let mut edge = folder;
            while edge.record.parent != 0 && edge.record.parent != id {
                edge = self
                    .open
                    .get(&edge.record.parent)
                    .ok_or("missing live ancestor")?;
            }
            if edge.record.parent != id {
                continue;
            }
            let row = live.entry(edge.record.key).or_insert_with(|| Entry {
                id: edge.record.key,
                name: edge.record.name.clone(),
                bytes: 0,
                files: 0,
                folder: true,
                partial: false,
                blocked: false,
                finished: false,
            });
            row.bytes = row.bytes.saturating_add(folder.measured.allocated);
            row.files += folder.measured.files;
            row.partial |= folder.partial;
        }
        rows.extend(live.into_values());
        // A compact direct-file tile keeps the map exact even if the file
        // database does not exist yet. Its negative id cannot authorize a visit.
        let direct = if let Some(active) = self.open.get(&id) {
            (active.local.own.allocated, active.local.own.files, false)
        } else {
            self.db.query_row(
                "SELECT own_bytes,own_files FROM folders WHERE id=?",
                [id],
                |r| Ok((r.get(0)?, r.get(1)?, true)),
            )?
        };
        if direct.1 > 0 {
            rows.push(Entry {
                id: -id,
                name: "本目录文件".into(),
                bytes: direct.0,
                files: direct.1,
                folder: false,
                blocked: false,
                partial: false,
                finished: direct.2,
            });
        }
        rows.sort_unstable_by_key(|e| (std::cmp::Reverse(e.bytes), !e.folder, e.id));
        Ok(rows)
    }

    pub fn snapshot(&mut self, pool: Option<&Pool>, historical: bool) -> Result<()> {
        let mut rows = self.visible(ROOT)?;
        self.progress.current = rows.iter().find(|e| !e.finished).map(|e| e.name.clone());
        self.progress.largest = rows
            .iter()
            .take(8)
            .map(|e| (e.name.clone(), e.bytes))
            .collect();
        if self.interactive {
            let mut id = pool.map_or(ROOT, Pool::target);
            // A user may enter an announced directory before a worker tries
            // opening it. Report the current state, including any later error.
            let (path, finished, partial, blocked) = loop {
                if let Some(node) = self.open.get(&id) {
                    break (node.path.clone(), false, node.partial, false);
                }
                if let Some(state) = self
                    .db
                    .query_row(
                        "SELECT d.path,n.partial,n.reason IN ('denied','unavailable')
                     FROM folders n JOIN dirs d ON d.id=n.id WHERE n.id=?",
                        [id],
                        |row| Ok((row.get::<_, String>(0)?, true, row.get(1)?, row.get(2)?)),
                    )
                    .optional()?
                {
                    break state;
                }
                if id == ROOT {
                    return Err("missing root".into());
                }
                id = ROOT;
            };
            if id != ROOT {
                rows = self.visible(id)?;
            }
            if let Some(pool) = pool {
                pool.prioritize(if id == ROOT { "" } else { &path });
            }
            let more = rows.len() > 100;
            rows.truncate(100);
            self.progress.live = Some(Frame {
                id,
                path,
                finished,
                partial: partial || rows.iter().any(|entry| entry.partial),
                blocked,
                items: rows,
                more,
                largest: self.largest.clone(),
                historical,
            });
        }
        self.publish()
    }

    pub fn publish(&mut self) -> Result<()> {
        if self.progress.totals.files > 0 {
            self.progress
                .groups
                .insert("files", self.progress.totals.clone());
        }
        let mut bytes = serde_json::to_vec(&self.progress)?;
        // Only the preview is shortened on a pathological escaped pathname.
        while bytes.len() > 480 * 1024 {
            let frame = self.progress.live.as_mut().ok_or("oversized frame")?;
            if frame.largest.pop().is_none() {
                frame.items.pop().ok_or("oversized frame")?;
                frame.more = true;
            }
            bytes = serde_json::to_vec(&self.progress)?;
        }
        bytes.push(b'\n');
        let mut output = io::stdout().lock();
        output.write_all(&bytes)?;
        output.flush()?;
        Ok(())
    }

    pub fn consume(&mut self, rx: Receiver<Batch>, pool: &Pool) -> Result<()> {
        self.snapshot(Some(pool), false)?;
        let mut first = false;
        let mut listed = false;
        let mut current = ROOT;
        let mut tick = Instant::now();
        let mut root_deadline = tick + Duration::from_millis(25);
        loop {
            match rx.recv_timeout(Duration::from_millis(35)) {
                Ok(batch) => {
                    let t = Instant::now();
                    self.consume_batch(batch)?;
                    self.batches += 1;
                    self.writer_time += t.elapsed();
                }
                Err(RecvTimeoutError::Timeout) => (),
                Err(RecvTimeoutError::Disconnected) => break,
            }
            if pool.stopped() {
                return Err("stopped before completion".into());
            }
            let target = pool.target();
            if current != target
                || tick.elapsed() >= Duration::from_millis(140)
                || (!first && self.progress.totals.files > 0)
                || (!listed && self.progress.directories > 1 && Instant::now() >= root_deadline)
            {
                self.snapshot(Some(pool), false)?;
                tick = Instant::now();
                root_deadline = tick + Duration::from_millis(25);
                first |= self.progress.totals.files > 0;
                listed |= self.progress.directories > 1;
                current = target;
            }
        }
        if !self.open.is_empty() {
            return Err("unfinished directory at end of stream".into());
        }
        self.progress.refreshed = self.progress.directories;
        Ok(())
    }

    pub fn finish(
        mut self,
        start: Instant,
        size: usize,
        request: &crate::Request,
        pool: Option<&Pool>,
    ) -> Result<()> {
        let t = Instant::now();
        let p = &self.progress;
        self.db
            .execute_batch("DELETE FROM summary;DELETE FROM counters;")?;
        self.db.execute(
            "INSERT INTO counters VALUES(?,?,?,?,?,?,?)",
            params![
                p.directories,
                p.failures,
                p.placeholders,
                p.links,
                p.duplicates,
                p.mounts,
                p.omitted
            ],
        )?;
        if p.totals.files > 0 {
            self.db.execute(
                "INSERT INTO summary VALUES('files',?,?,?,?)",
                params![
                    p.totals.allocated,
                    self.eligible.allocated,
                    p.totals.files,
                    self.eligible.files
                ],
            )?;
        }
        crate::commit(self.db, request.token())?;
        self.progress.space_ready = true;
        self.progress.indexing = true;
        // Preserve a root preview even if the user is looking at a child
        // when the traversal finishes. This does not change the pool's focus.
        if request.cache.is_some() && pool.is_some_and(|p| p.target() != ROOT) {
            self.snapshot(None, false)?;
        }
        self.snapshot(pool, false)?;
        let space = start.elapsed();
        let writer = self.detail.take().and_then(|detail| detail.finish());
        let mut target = pool.map_or(ROOT, Pool::target);
        if let Some(worker) = &writer {
            while !worker.is_finished() {
                std::thread::sleep(Duration::from_millis(4));
                let id = pool.map_or(ROOT, Pool::target);
                if id != target {
                    self.snapshot(pool, false)?;
                    target = id;
                }
            }
        }
        let duration = writer.and_then(|w| w.join().ok().flatten());
        self.progress.indexing = false;
        self.progress.completed = true;
        self.progress.current = None;
        if request.profile {
            eprintln!(
                "{}",
                serde_json::json!({
                   "workers":size,"batches":self.batches,"delegated":self.region_count,
                   "space_ready_us":space.as_micros(),"space_writer_us":self.writer_time.as_micros(),
                   "detail_writer_us":duration.map(|d|d.as_micros()),"finalization_us":t.elapsed().as_micros(),
                   "total_us":start.elapsed().as_micros(),"refreshed":self.progress.refreshed,
                   "incremental":self.progress.incremental
                })
            );
        }
        if duration.is_none() {
            self.progress.detail_unavailable = true;
            return self.snapshot(None, false);
        }
        self.progress.live = None;
        self.publish()
    }
}
