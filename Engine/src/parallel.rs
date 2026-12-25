//! Startup inventory. Workers transfer batches of verified observations to a
//! single SQLite owner. No thread other than the owner reads or writes the DB.
use crate::fs::{self, id, Dir, Id};
use crate::live;
use crate::rules::{Rules, Source, Verdict};
use crate::scheduler::{worker_count, Job, Pool, ROOT, STRIDE};
use crate::startup::{self, Area, Seen, Startup};
use crate::{Result, Root};
use rusqlite::Connection;
use std::io;
use std::sync::{mpsc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

const DEPTH: usize = 160;
const BATCH: usize = 192;
const STRIPES: usize = 32;

#[derive(Default)]
struct Identities([Mutex<Seen>; STRIPES]);
impl Identities {
    fn claim(&self, key: Id) -> bool {
        let stripe = (key.1 ^ (key.1 >> 32)) as usize % STRIPES;
        self.0[stripe].lock().unwrap().insert(key)
    }
}

// Carry only fields required by the final read-only snapshot.
#[derive(serde::Deserialize, serde::Serialize)]
pub struct Metadata {
    pub modified: i64,
    pub accessed: i64,
    pub device: i64,
    pub inode: i64,
    pub changed: i64,
    pub nanos: i64,
    pub owner: u32,
}
impl From<&libc::stat> for Metadata {
    fn from(st: &libc::stat) -> Self {
        Self {
            modified: st.st_mtime,
            accessed: st.st_atime,
            device: st.st_dev as u32 as i64,
            inode: st.st_ino as i64,
            changed: st.st_ctime,
            nanos: st.st_ctime_nsec,
            owner: st.st_uid,
        }
    }
}

pub struct Record {
    pub key: i64,
    pub parent: i64,
    pub name: String,
    pub metadata: Metadata,
    pub verdict: Verdict,
}

pub enum Skip {
    Link,
    Duplicate,
    Cloud,
    Mount,
    Namespace,
}

pub enum Observation {
    Enter(Record, String),
    File(Record, i64, i64, bool),
    Close {
        key: i64,
        last: i64,
        blocked: Option<&'static str>,
    },
    HardLink(i64, Id, String, bool),
    Skipped(i64, Skip),
    Issue(i64, String, i32),
}

pub type Batch = Vec<Observation>;

struct Shared<'a> {
    disk: &'a Startup,
    rules: &'a Rules,
    pool: Pool,
    dirs: Identities,
    links: Identities,
    excluded: [Option<Id>; 3],
}

struct Worker<'a> {
    shared: &'a Shared<'a>,
    tx: mpsc::SyncSender<Batch>,
    rows: Batch,
    last: i64,
    tick: Instant,
    since_fork: usize,
}

type Work = std::result::Result<(), ()>;

impl Worker<'_> {
    fn send(&mut self, item: Observation) -> Work {
        self.rows.push(item);
        if self.rows.len() == BATCH
            || (self.rows.len().is_multiple_of(8)
                && self.tick.elapsed() >= Duration::from_millis(40))
        {
            self.flush()?;
        }
        Ok(())
    }

    fn flush(&mut self) -> Work {
        if !self.rows.is_empty() {
            let batch = std::mem::take(&mut self.rows);
            self.tx.send(batch).map_err(|_| ())?;
            self.tick = Instant::now();
        }
        Ok(())
    }

    fn next_id(&mut self) -> std::result::Result<i64, ()> {
        self.last += 1;
        // Never spill a region into a neighbouring worker's id space.
        if self.last % STRIDE == 0 {
            return Err(());
        }
        Ok(self.last)
    }

    fn run(&mut self) -> Work {
        let pool = &self.shared.pool;
        while let Some(job) = pool.take() {
            self.last = job.key;
            let dir = Dir::reopen(&job.path, job.expected);
            self.visit(dir, &job)?;
            self.flush()?;
            pool.finish(job.slow);
        }
        Ok(())
    }

    fn visit(&mut self, opened: io::Result<Dir>, job: &Job) -> Work {
        let key = job.key;
        let mut dir = match opened {
            Ok(dir) if dir.info.st_flags & fs::DATALESS == 0 => dir,
            Ok(_) => {
                self.send(Observation::Skipped(key, Skip::Cloud))?;
                return self.send(Observation::Close {
                    key,
                    last: self.last,
                    blocked: Some("unavailable"),
                });
            }
            Err(err) => {
                self.send(Observation::Issue(
                    key,
                    job.path.clone(),
                    err.raw_os_error().unwrap_or(-1),
                ))?;
                return self.send(Observation::Close {
                    key,
                    last: self.last,
                    blocked: Some(if err.kind() == io::ErrorKind::PermissionDenied {
                        "denied"
                    } else {
                        "unavailable"
                    }),
                });
            }
        };
        let area = self.shared.disk.area(&job.path);
        let wide = area == Area::Ordinary && crate::wide::candidate(&dir);
        let mut omitted = 0;
        self.since_fork += 1;
        loop {
            let item = dir.next(area == Area::Ordinary, |name| {
                let skip = area.exclude(name);
                if skip {
                    omitted += 1;
                }
                skip
            });
            let (name, st) = match item {
                Ok(Some(Ok(pair))) => pair,
                Ok(None) => break,
                Ok(Some(Err(e))) => {
                    self.send(Observation::Issue(
                        key,
                        job.path.clone(),
                        e.raw_os_error().unwrap_or(-1),
                    ))?;
                    continue;
                }
                Err(e) => {
                    self.send(Observation::Issue(
                        key,
                        job.path.clone(),
                        e.raw_os_error().unwrap_or(-1),
                    ))?;
                    break;
                }
            };
            let identity = id(&st);
            if self.shared.excluded.contains(&Some(identity)) {
                continue;
            }
            if st.st_dev != dir.info.st_dev && !self.shared.disk.data_device(st.st_dev) {
                self.send(Observation::Skipped(key, Skip::Mount))?;
            } else if st.st_flags & fs::DATALESS != 0 {
                self.send(Observation::Skipped(key, Skip::Cloud))?;
            } else {
                match st.st_mode & libc::S_IFMT {
                    libc::S_IFLNK => self.send(Observation::Skipped(key, Skip::Link))?,
                    libc::S_IFDIR => self.descend(&dir, job, name, &st, false)?,
                    libc::S_IFREG => {
                        if st.st_nlink > 1 {
                            let counted = self.shared.links.claim(identity);
                            self.send(Observation::HardLink(key, identity, name.clone(), counted))?;
                            if !counted {
                                self.send(Observation::Skipped(key, Skip::Duplicate))?;
                                continue;
                            }
                        }
                        let Some(verdict) = self.shared.rules.file(&job.scope, &name, &st) else {
                            continue;
                        };
                        let record = Record {
                            key: self.next_id()?,
                            parent: key,
                            name,
                            metadata: (&st).into(),
                            verdict,
                        };
                        self.send(Observation::File(
                            record,
                            st.st_blocks.max(0).saturating_mul(512),
                            st.st_size.max(0),
                            wide,
                        ))?;
                    }
                    _ => {}
                }
            }
        }
        for _ in 0..omitted {
            self.send(Observation::Skipped(key, Skip::Namespace))?;
        }
        if area == Area::Root {
            let disk = self.shared.disk;
            if let Some(st) = &disk.data {
                self.descend(&dir, job, startup::DATA.into(), st, true)?;
            } else if let Some(code) = disk.data_error {
                self.send(Observation::Issue(key, disk.data_path.clone(), code))?;
            }
        }
        self.send(Observation::Close {
            key,
            last: self.last,
            blocked: None,
        })
    }

    fn descend(
        &mut self,
        dir: &Dir,
        parent: &Job,
        name: String,
        st: &libc::stat,
        extra: bool,
    ) -> Work {
        let path = format!("{}/{}", parent.path.trim_end_matches('/'), name);
        if parent.depth >= DEPTH {
            return self.send(Observation::Issue(parent.key, path, libc::ELOOP));
        }
        if !self.shared.dirs.claim(id(st)) {
            return self.send(Observation::Skipped(parent.key, Skip::Duplicate));
        }
        let scope = self
            .shared
            .disk
            .scope(self.shared.rules, &parent.scope, &name, &path, st);
        let slow = parent.slow || is_cloud(&name);
        let pool = &self.shared.pool;
        // Split wide upper levels immediately. Deeper walkers donate work as
        // their peers drain the queue, rather than allocating a job per folder.
        let urgent = extra
            || parent.depth < 2
            || (slow && !parent.slow)
            || parent.key == pool.target()
            || parent.path == self.shared.disk.home_path()
            // Split the large Library branches before walking any one of
            // them inline. Otherwise Application Support, Caches and Developer
            // can all sit behind one deep traversal on the same thread.
            || (parent.depth <= 3 && parent.path.ends_with("/Library"));
        let waiting = pool.waiting();
        let donate = if waiting < pool.size { 4 } else { 12 };
        let split = if extra {
            Some(pool.reserve_extra().ok_or(())?)
        } else if path.len() < libc::PATH_MAX as usize
            && (urgent || (pool.size > 1 && self.since_fork >= donate && waiting < pool.size * 3))
        {
            pool.reserve(urgent)
        } else {
            None
        };
        let key = match split {
            Some(seq) => seq,
            None => self.next_id()?,
        };
        let verdict = Verdict {
            category: "files",
            policy: crate::rules::LOCKED,
            reason: scope.lock,
        };
        let job = Job {
            key,
            path,
            expected: id(st),
            scope,
            depth: parent.depth + 1,
            slow,
        };
        let child = if split.is_none() {
            Some(dir.child(&name, id(st)))
        } else {
            None
        };
        let record = Record {
            key,
            parent: parent.key,
            name,
            metadata: st.into(),
            verdict,
        };
        self.send(Observation::Enter(record, job.path.clone()))?;
        if let Some(opened) = child {
            self.visit(opened, &job)
        } else {
            self.flush()?;
            self.since_fork = 0;
            pool.push(job, extra);
            Ok(())
        }
    }
}

fn is_cloud(name: &str) -> bool {
    matches!(
        name,
        "CloudStorage" | "Mobile Documents" | "Dropbox" | "Google Drive" | "OneDrive"
    ) || name.starts_with("OneDrive - ")
        || name.starts_with("Dropbox (")
}

pub fn scan(
    db: &Connection,
    disk: &Startup,
    rules: &Rules,
    excluded: [Option<Id>; 3],
    request: &crate::Request,
) -> Result<()> {
    let start = Instant::now();
    let size = worker_count(request.reduced_load);
    let root = Dir::root(&disk.root)?;
    let expected = id(&root.info);
    let scope = rules.root(&Root {
        path: disk.root.clone(),
        source: Source::StartupDisk,
        optional: false,
        categories: None,
    });
    let job = Job {
        key: ROOT,
        path: disk.root.clone(),
        expected,
        scope,
        depth: 0,
        slow: false,
    };
    let shared = Shared {
        disk,
        rules,
        pool: Pool::new(job, request.interactive, size),
        dirs: Identities::default(),
        links: Identities::default(),
        excluded,
    };
    shared.dirs.claim(expected);
    let record = Record {
        key: ROOT,
        parent: 0,
        name: disk.root.clone(),
        metadata: (&root.info).into(),
        verdict: Verdict {
            category: "files",
            policy: crate::rules::LOCKED,
            reason: "protected",
        },
    };
    drop(root);
    let mut index = live::Index::new(db, record, request)?;
    let (send, receive) = mpsc::sync_channel::<Batch>((size * 3).max(8));
    thread::scope(|scope| -> Result<()> {
        let mut workers = Vec::new();
        for _ in 0..size {
            let shared = &shared;
            let tx = send.clone();
            let spawned = thread::Builder::new()
                .name("subtree".into())
                .stack_size(6 * 1024 * 1024)
                .spawn_scoped(scope, move || {
                    let result = std::panic::catch_unwind(|| {
                        Worker {
                            shared,
                            tx,
                            rows: Vec::new(),
                            last: ROOT,
                            tick: Instant::now(),
                            since_fork: 0,
                        }
                        .run()
                    });
                    if !matches!(result, Ok(Ok(()))) {
                        shared.pool.abort();
                    }
                });
            if let Ok(worker) = spawned {
                workers.push(worker);
            }
        }
        drop(send);
        if workers.is_empty() {
            return Err("could not start walker".into());
        }
        let written = index.consume(receive, &shared.pool);
        if written.is_err() {
            shared.pool.abort();
        }
        for worker in workers {
            worker.join().map_err(|_| "worker failed")?;
        }
        written?;
        if shared.pool.stopped() {
            return Err("incomplete traversal".into());
        }
        Ok(())
    })?;
    index.finish(start, size, request, Some(&shared.pool))
}
