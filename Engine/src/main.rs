//! Offline, one-shot filesystem inventory. No code paths for modifying scanned files.
mod bulk;
mod catalog;
mod delta;
mod fs;
mod live;
mod parallel;
mod rules;
mod scheduler;
mod startup;
mod wide;

use fs::{id, Dir, Id};
use rules::{Rules, Scope, Source, Verdict};
use rusqlite::{params, Connection, Statement};
use serde::{Deserialize, Serialize};
use startup::{Seen, Startup};
use std::collections::BTreeMap;
use std::fs::OpenOptions;
use std::io::{self, BufRead, Read, Write};
use std::os::unix::fs::OpenOptionsExt;
use std::path::Path;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;

#[derive(Deserialize)]
struct Request {
    database: String,
    roots: Vec<Root>,
    active: Vec<String>,
    pins: Vec<String>,
    home: Option<String>,
    #[serde(default)]
    interactive: bool,
    #[serde(default)]
    profile: bool,
    #[serde(default, rename = "reducedLoad")]
    reduced_load: bool,
    generation: Option<String>,
    previous: Option<String>,
    changes: Option<Vec<delta::Change>>,
    cache: Option<String>,
}
impl Request {
    fn token(&self) -> &str {
        self.generation.as_deref().unwrap_or("transient")
    }
}

#[derive(Deserialize)]
struct Root {
    path: String,
    source: Source,
    optional: bool,
    categories: Option<Vec<String>>,
}

#[derive(Default, Serialize, Clone)]
struct Totals {
    allocated: i64,
    files: i64,
    logical: i64,
}
impl Totals {
    fn add(&mut self, v: &Totals) {
        self.allocated = self.allocated.saturating_add(v.allocated);
        self.logical = self.logical.saturating_add(v.logical);
        self.files += v.files;
    }
}

#[derive(Serialize, Default, Clone)]
struct Progress {
    totals: Totals,
    directories: u64,
    failures: u64,
    placeholders: u64,
    links: u64,
    duplicates: u64,
    mounts: u64,
    omitted: u64,
    current: Option<String>,
    completed: bool,
    indexing: bool,
    incremental: bool,
    refreshed: u64,
    #[serde(rename = "reusedFiles", skip_serializing_if = "is_zero")]
    reused_files: u64,
    #[serde(rename = "spaceReady")]
    space_ready: bool,
    #[serde(rename = "detailUnavailable")]
    detail_unavailable: bool,
    // The private progress pipe only carries bounded snapshots.
    groups: BTreeMap<&'static str, Totals>,
    largest: Vec<(String, i64)>,
    #[serde(skip_serializing_if = "Option::is_none")]
    live: Option<live::Frame>,
}

fn is_zero(value: &u64) -> bool {
    *value == 0
}

struct Walk<'a> {
    rules: Rules,
    cache_categories: Option<Vec<String>>,
    eligible: BTreeMap<&'static str, Totals>,
    seen_dirs: Seen,
    links: Seen,
    scratch: Option<Id>,
    database: Option<Id>,
    current_base: i64,
    next_id: i64,
    tick: Instant,
    progress: Progress,
    nodes: Statement<'a>,
    paths: Statement<'a>,
    issues: Statement<'a>,
}

impl Walk<'_> {
    fn begin_branch(&mut self, name: &str) {
        self.current_base = self.progress.totals.allocated;
        self.progress.current = Some(name.to_owned());
    }

    fn finish_branch(&mut self, name: String, allocated: i64) {
        self.progress.current = None;
        let top = &mut self.progress.largest;
        if top.len() < 8 || allocated > top.last().unwrap().1 {
            top.push((name, allocated));
            top.sort_unstable_by_key(|v| std::cmp::Reverse(v.1));
            top.truncate(8);
        }
    }

    fn pulse(&mut self, force: bool) -> Result<()> {
        if force || self.tick.elapsed() >= Duration::from_millis(140) {
            let mut out = io::stdout().lock();
            if let Some(name) = &self.progress.current {
                let mut preview = self.progress.clone();
                preview
                    .largest
                    .push((name.clone(), preview.totals.allocated - self.current_base));
                preview
                    .largest
                    .sort_unstable_by_key(|v| std::cmp::Reverse(v.1));
                preview.largest.truncate(8);
                serde_json::to_writer(&mut out, &preview)?;
            } else {
                serde_json::to_writer(&mut out, &self.progress)?;
            }
            out.write_all(b"\n")?;
            out.flush()?;
            self.tick = Instant::now();
        }
        Ok(())
    }

    fn issue(&mut self, path: &str, code: i32) -> Result<()> {
        self.progress.failures += 1;
        if self.progress.failures <= 128 {
            self.issues.execute(params![path, code])?;
        }
        Ok(())
    }

    fn includes(&self, category: &str) -> bool {
        self.cache_categories
            .as_ref()
            .is_none_or(|set| set.iter().any(|s| s == category))
    }

    fn run(&mut self, roots: &[Root]) -> Result<()> {
        self.pulse(true)?;
        for root in roots {
            self.cache_categories = root.categories.clone();
            match Dir::root(&root.path) {
                Ok(dir) => {
                    self.directory(dir, &root.path, &root.path, 0, self.rules.root(root), 0)?;
                }
                Err(e) if root.optional && e.raw_os_error() == Some(libc::ENOENT) => continue,
                Err(e) => self.issue(&root.path, e.raw_os_error().unwrap_or(-1))?,
            }
        }
        Ok(())
    }

    // Preorder ids make each subtree a continuous range, so a global search,
    // a folder drill-down and cross-folder review all use the same index.
    fn directory(
        &mut self,
        mut dir: Dir,
        path: &str,
        name: &str,
        parent: i64,
        scope: Scope,
        depth: usize,
    ) -> Result<Totals> {
        if dir.info.st_flags & fs::DATALESS != 0 {
            self.progress.placeholders += 1;
            return Ok(Totals::default());
        }
        if !self.seen_dirs.insert(id(&dir.info)) {
            self.progress.duplicates += 1;
            return Ok(Totals::default());
        }
        self.progress.directories += 1;
        self.next_id += 1;
        let current = self.next_id;
        let mut sum = Totals::default();
        let before = self.progress.failures + self.progress.placeholders + self.progress.mounts;
        self.paths.execute(params![current, path])?;
        if self.progress.directories % 64 == 1 {
            self.pulse(false)?;
        }
        loop {
            let (child, st) = match dir.next(false, |_| false) {
                Ok(Some(Ok(item))) => item,
                Ok(None) => break,
                Ok(Some(Err(e))) => {
                    self.issue(path, e.raw_os_error().unwrap_or(-1))?;
                    continue;
                }
                Err(e) => {
                    self.issue(path, e.raw_os_error().unwrap_or(-1))?;
                    break;
                }
            };
            if self.scratch == Some(id(&st)) || self.database == Some(id(&st)) {
                continue;
            }
            if st.st_dev != dir.info.st_dev {
                self.progress.mounts += 1;
                continue;
            }
            if st.st_flags & fs::DATALESS != 0 {
                self.progress.placeholders += 1;
                continue;
            }
            let totals = match st.st_mode & libc::S_IFMT {
                libc::S_IFLNK => {
                    self.progress.links += 1;
                    continue;
                }
                // Do not recursively probe unrelated projects, cloud folders or
                // partial downloads just to find old installers on the desktop.
                libc::S_IFDIR if scope.source == Source::Installers => continue,
                libc::S_IFDIR => {
                    let subpath = format!("{}/{}", path.trim_end_matches('/'), child);
                    if depth >= 160 {
                        self.issue(&subpath, libc::ELOOP)?;
                        continue;
                    }
                    let next = self.rules.descend(&scope, &child);
                    if depth == 0 && !self.includes(next.category) {
                        continue;
                    }
                    match dir.child(&child, id(&st)) {
                        Ok(child_dir) => {
                            if depth == 0 && scope.source == Source::Analysis {
                                self.begin_branch(&child);
                            }
                            self.directory(child_dir, &subpath, &child, current, next, depth + 1)?
                        }
                        Err(e) => {
                            self.issue(&subpath, e.raw_os_error().unwrap_or(-1))?;
                            continue;
                        }
                    }
                }
                libc::S_IFREG => {
                    if depth == 0 && !self.includes(scope.category) {
                        continue;
                    }
                    let Some(verdict) = self.rules.file(&scope, &child, &st) else {
                        continue;
                    };
                    if st.st_nlink > 1 && !self.links.insert(id(&st)) {
                        self.progress.duplicates += 1;
                        continue;
                    }
                    let usage = Totals {
                        allocated: st.st_blocks.max(0).saturating_mul(512),
                        files: 1,
                        logical: st.st_size.max(0),
                    };
                    self.progress.totals.add(&usage);
                    if verdict.policy != rules::LOCKED {
                        self.eligible
                            .entry(verdict.category)
                            .or_default()
                            .add(&usage);
                    }
                    self.progress
                        .groups
                        .entry(verdict.category)
                        .or_default()
                        .add(&usage);
                    self.next_id += 1;
                    self.insert(
                        self.next_id,
                        current,
                        &child,
                        &st,
                        &usage,
                        &verdict,
                        false,
                        false,
                    )?;
                    if self.progress.totals.files % 256 == 1 {
                        self.pulse(self.progress.totals.files == 1)?;
                    }
                    usage
                }
                _ => continue,
            };
            if depth == 0 && scope.source == Source::Analysis {
                self.finish_branch(child, totals.allocated);
            }
            sum.add(&totals);
        }
        let partial =
            before != self.progress.failures + self.progress.placeholders + self.progress.mounts;
        let verdict = Verdict {
            category: scope.category,
            policy: rules::LOCKED,
            reason: scope.lock,
        };
        self.insert(
            current, parent, name, &dir.info, &sum, &verdict, true, partial,
        )?;
        Ok(sum)
    }

    #[allow(clippy::too_many_arguments)]
    fn insert(
        &mut self,
        key: i64,
        parent: i64,
        name: &str,
        st: &libc::stat,
        sum: &Totals,
        verdict: &Verdict,
        folder: bool,
        partial: bool,
    ) -> Result<()> {
        self.nodes.execute(params![
            key,
            parent,
            name,
            folder,
            self.next_id,
            sum.allocated,
            sum.logical,
            sum.files,
            st.st_mtime,
            st.st_atime,
            st.st_dev as u32 as i64,
            st.st_ino as i64,
            st.st_ctime,
            st.st_ctime_nsec,
            verdict.category,
            verdict.policy,
            verdict.reason,
            partial,
            verdict.policy == rules::SUGGEST
        ])?;
        Ok(())
    }
}

// Resumed writes are allowed only on private, disposable copies produced
// by the host. There is no API for opening the persistent store for writing.
fn open_inventory(path: &Path, previous: Option<&str>) -> Result<Connection> {
    if previous.is_some() {
        use std::os::unix::fs::MetadataExt;
        let m = std::fs::symlink_metadata(path)?;
        let parent = path.parent().ok_or("missing scratch")?;
        let d = std::fs::symlink_metadata(parent)?;
        if path
            .file_name()
            .and_then(|s| s.to_str())
            .is_none_or(|s| !matches!(s, "space.sqlite" | "inventory.sqlite"))
            || !parent
                .file_name()
                .and_then(|s| s.to_str())
                .is_some_and(|s| s.starts_with("CleanupView-"))
            || !m.is_file()
            || m.nlink() != 1
            || m.mode() & 0o077 != 0
            || !d.is_dir()
            || d.mode() & 0o077 != 0
            || m.uid() != unsafe { libc::geteuid() }
            || d.uid() != m.uid()
        {
            return Err("unsafe scratch".into());
        }
    } else {
        OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .open(path)?;
    }
    let db = Connection::open_with_flags(
        path,
        rusqlite::OpenFlags::SQLITE_OPEN_READ_WRITE
            | rusqlite::OpenFlags::SQLITE_OPEN_NO_MUTEX
            | rusqlite::OpenFlags::SQLITE_OPEN_NOFOLLOW,
    )?;
    // Keep a reserve for other applications. Also cap the database under sustained scanning.
    let database = std::ffi::CString::new(path.as_os_str().as_encoded_bytes())?;
    let mut volume = std::mem::MaybeUninit::uninit();
    if unsafe { libc::statfs(database.as_ptr(), volume.as_mut_ptr()) } != 0 {
        return Err(io::Error::last_os_error().into());
    }
    let volume = unsafe { volume.assume_init() };
    let available = volume.f_bavail.saturating_mul(volume.f_bsize as u64);
    let budget = available.saturating_sub(128 * 1024 * 1024) / 2;
    if budget < 1024 * 1024 {
        return Err(io::Error::from_raw_os_error(libc::ENOSPC).into());
    }
    let page_size: u64 = db.pragma_query_value(None, "page_size", |row| row.get(0))?;
    db.pragma_update(
        None,
        "max_page_count",
        (budget / page_size).min(1_073_741_824),
    )?;
    // A cancelled scan is discarded as a unit. No recovery journal is needed for this index.
    db.execute_batch(
        "PRAGMA journal_mode=OFF; PRAGMA synchronous=OFF; PRAGMA temp_store=FILE;
        PRAGMA cache_size=-4096; PRAGMA main.cache_spill=1024;
        PRAGMA temp.cache_size=-2048; PRAGMA temp.cache_spill=512;
        PRAGMA mmap_size=0; PRAGMA threads=1;
        PRAGMA trusted_schema=OFF; BEGIN;",
    )?;

    if let Some(token) = previous {
        let version: i32 = db.pragma_query_value(None, "user_version", |r| r.get(0))?;
        if version != 3
            || db.query_row("SELECT token FROM stamp", [], |row| row.get::<_, String>(0))? != token
        {
            return Err("stale or mismatched clone".into());
        }
    }
    Ok(db)
}

fn commit(db: &Connection, token: &str) -> Result<()> {
    db.execute_batch("CREATE TABLE IF NOT EXISTS stamp(token TEXT NOT NULL); DELETE FROM stamp;")?;
    db.execute("INSERT INTO stamp VALUES (?)", [token])?;
    db.execute_batch("PRAGMA user_version=3; COMMIT;")?;
    Ok(())
}

fn scan(input: Request) -> Result<()> {
    if input.roots.is_empty()
        || input.roots.iter().any(|r| {
            !Path::new(&r.path).is_absolute() || r.path.split('/').any(|s| s == ".." || s == ".")
        })
    {
        return Err("invalid roots".into());
    }
    let startup = if input.roots.iter().any(|r| r.source == Source::StartupDisk) {
        if input.roots.len() != 1 || input.roots[0].categories.is_some() {
            return Err("invalid startup disk request".into());
        }
        Some(Startup::new(&input.roots[0].path, input.home.clone()))
    } else {
        None
    };
    let rules = Rules {
        now: SystemTime::now().duration_since(UNIX_EPOCH)?.as_secs() as i64,
        uid: unsafe { libc::geteuid() },
        pins: input.pins.iter().map(|s| s.to_lowercase()).collect(),
        active: input
            .active
            .iter()
            .filter(|s| !s.is_empty())
            .map(|s| s.to_lowercase())
            .collect(),
    };
    let scratch = Path::new(&input.database)
        .parent()
        .filter(|p| {
            p.file_name()
                .and_then(|s| s.to_str())
                .is_some_and(|s| s.starts_with("CleanupView-"))
        })
        .and_then(startup::identity);
    if let Some(disk) = startup {
        if input.previous.is_some() != input.changes.is_some() {
            return Err("incomplete change plan".into());
        }
        let primary = Path::new(&input.database);
        let space = if primary.file_name().is_some_and(|s| s == "inventory.sqlite") {
            primary.with_file_name("space.sqlite")
        } else {
            primary.with_extension("space.sqlite")
        };
        let db = open_inventory(&space, input.previous.as_deref())?;
        let excluded = [
            scratch,
            startup::identity(&space),
            input
                .cache
                .as_ref()
                .and_then(|p| startup::identity(Path::new(p))),
        ];
        if let Some(changes) = &input.changes {
            return delta::scan(&db, &disk, &rules, &input, changes, excluded);
        }
        return parallel::scan(&db, &disk, &rules, excluded, &input);
    }
    if input.previous.is_some() || input.changes.is_some() {
        return Err("unexpected resume".into());
    }
    let db = open_inventory(Path::new(&input.database), None)?;
    let database = startup::identity(Path::new(&input.database));
    db.execute_batch("        CREATE TABLE dirs(id INTEGER PRIMARY KEY,path TEXT);
        CREATE TABLE summary(category TEXT PRIMARY KEY, allocated INTEGER,available INTEGER,files INTEGER,eligible INTEGER);
        CREATE TABLE issues(path TEXT,code INTEGER);")?;
    db.execute_batch(
        "CREATE TABLE nodes(id INTEGER PRIMARY KEY, parent INTEGER, name TEXT, folder INTEGER,
            last INTEGER, allocated INTEGER, logical INTEGER, files INTEGER, modified INTEGER, accessed INTEGER,
            dev INTEGER, inode INTEGER, changed INTEGER, nanos INTEGER, category TEXT, policy INTEGER,
            reason TEXT, partial INTEGER, picked INTEGER);"
    )?;
    let mut walk = Walk {
        rules,
        cache_categories: None,
        eligible: BTreeMap::new(),
        seen_dirs: Seen::default(),
        links: Seen::default(),
        current_base: 0,
        scratch,
        database,
        next_id: 0,
        tick: Instant::now(),
        progress: Progress::default(),
        nodes: db.prepare("INSERT INTO nodes VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)")?,
        paths: db.prepare("INSERT INTO dirs VALUES (?,?)")?,
        issues: db.prepare("INSERT INTO issues VALUES (?,?)")?,
    };
    walk.run(&input.roots)?;
    walk.seen_dirs = Seen::default();
    walk.links = Seen::default();
    for (category, measured) in &walk.progress.groups {
        let eligible = walk.eligible.entry(category).or_default();
        db.execute(
            "INSERT INTO summary VALUES(?,?,?,?,?)",
            params![
                category,
                measured.allocated,
                eligible.allocated,
                measured.files,
                eligible.files
            ],
        )?;
    }
    walk.progress.indexing = true;
    walk.pulse(true)?;
    db.execute_batch(
        "CREATE INDEX children ON nodes(parent,allocated DESC);
        CREATE INDEX selection ON nodes(id) WHERE picked=1;
        PRAGMA user_version=2; COMMIT;",
    )?;
    walk.progress.indexing = false;
    walk.progress.completed = true;
    walk.pulse(true)
}

fn main() {
    // Supply no privileges or capabilities to the worker. Large jobs remain at background QoS.
    unsafe {
        libc::setpriority(libc::PRIO_PROCESS, 0, 10);
    }
    let result = (|| -> Result<()> {
        // One bounded request, terminated by newline or EOF. Interactive
        // startup scans can continue receiving numeric focus ids on stdin.
        const LIMIT: u64 = 4 * 1024 * 1024;
        let mut bytes = Vec::new();
        io::stdin()
            .lock()
            .take(LIMIT + 1)
            .read_until(b'\n', &mut bytes)?;
        if bytes.len() > LIMIT as usize {
            return Err("oversized request".into());
        }
        let input = serde_json::from_slice(&bytes)?;
        drop(bytes);
        scan(input)
    })();
    if let Err(err) = result {
        let full = matches!(err.downcast_ref::<rusqlite::Error>(),
            Some(rusqlite::Error::SqliteFailure(e,_)) if e.code == rusqlite::ErrorCode::DiskFull)
            || err
                .downcast_ref::<io::Error>()
                .and_then(io::Error::raw_os_error)
                == Some(libc::ENOSPC);
        eprintln!("Scan failed: {err}");
        std::process::exit(if full { 2 } else { 1 });
    }
}
