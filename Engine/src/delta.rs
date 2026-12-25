//! Reconcile a private copy of the last completed pair. File events update
//! their parent or just the changed files in a verified wide directory.
//! New subtrees are discovered top down. Ancestor deltas roll up once.
use crate::fs::{id, Dir, Id, DATALESS};
use crate::live::{Index, Local};
use crate::parallel::Record;
use crate::rules::{Rules, Scope, Source, Verdict, LOCKED};
use crate::scheduler::{Pool, ROOT, STRIDE};
use crate::startup::{Area, Startup, DATA};
use crate::{Request, Result, Root, Totals};
use rusqlite::{params, Connection, OptionalExtension};
use std::collections::{HashMap, VecDeque};
use std::time::Instant;

#[derive(serde::Deserialize)]
pub struct Change {
    path: String,
    recursive: bool,
    files: Option<Vec<String>>,
}

struct Node {
    key: i64,
    parent: i64,
    name: String,
    path: String,
    expected: Id,
    owner: u32,
    blocked: bool,
    local: Local,
    totals: Totals,
    partial: bool,
}

struct Child {
    key: i64,
    expected: Id,
    owner: u32,
}

#[derive(Default)]
struct Adjustment {
    bytes: Totals,
    check_partial: bool,
}

impl Adjustment {
    fn merge(&mut self, other: &Adjustment) {
        self.bytes.add(&other.bytes);
        self.check_partial |= other.check_partial;
    }
}

fn locally_partial(local: &Local) -> bool {
    local.failures != 0 || local.mounts != 0 || local.placeholders != 0
}

struct Refresh<'a> {
    db: &'a Connection,
    disk: &'a Startup,
    rules: &'a Rules,
    index: Index<'a>,
    excluded: [Option<Id>; 3],
    todo: VecDeque<(i64, bool)>,
    visited: HashMap<i64, bool>,
    dirty: HashMap<i64, Adjustment>,
    new_links: HashMap<Id, u64>,
    hints: HashMap<i64, Option<Vec<String>>>,
}

impl Refresh<'_> {
    fn node(&self, key: i64) -> Result<Option<Node>> {
        const NODE: &str = "SELECT f.parent,f.name,d.path,dev,inode,owner,
            reason IN ('denied','unavailable'),own_bytes,own_logical,own_files,
            available,eligible,failures,placeholders,links,duplicates,mounts,omitted,allocated,logical,files,partial
            FROM folders f JOIN dirs d ON d.id=f.id WHERE f.id=?";
        let mut statement = self.db.prepare_cached(NODE)?;
        Ok(statement
            .query_row([key], |row| {
                let own = Totals {
                    allocated: row.get(7)?,
                    logical: row.get(8)?,
                    files: row.get(9)?,
                };
                let local = Local {
                    own,
                    available: row.get(10)?,
                    eligible: row.get(11)?,
                    failures: row.get(12)?,
                    placeholders: row.get(13)?,
                    links: row.get(14)?,
                    duplicates: row.get(15)?,
                    mounts: row.get(16)?,
                    omitted: row.get(17)?,
                };
                Ok(Node {
                    key,
                    parent: row.get(0)?,
                    name: row.get(1)?,
                    path: row.get(2)?,
                    expected: (row.get::<_, i64>(3)? as _, row.get::<_, i64>(4)? as _),
                    owner: row.get(5)?,
                    blocked: row.get(6)?,
                    local,
                    totals: Totals {
                        allocated: row.get(18)?,
                        logical: row.get(19)?,
                        files: row.get(20)?,
                    },
                    partial: row.get(21)?,
                })
            })
            .optional()?)
    }

    fn child(&self, parent: i64, name: &str) -> Result<Option<i64>> {
        Ok(self
            .db
            .prepare_cached("SELECT id FROM folders WHERE parent=? AND name=?")?
            .query_row(params![parent, name], |r| r.get(0))
            .optional()?)
    }

    fn queue(&mut self, key: i64, exact: bool, change: &Change) {
        self.todo.push_back((key, change.recursive && exact));
        let files = if exact && !change.recursive {
            change.files.clone()
        } else {
            None
        };
        // Two volume aliases resolving to the same key require a full check.
        self.hints
            .entry(key)
            .and_modify(|hint| *hint = None)
            .or_insert(files);
    }

    fn plan(&mut self, change: &Change) -> Result<()> {
        let base = self.disk.root.trim_end_matches('/');
        let path = change
            .path
            .strip_prefix(base)
            .filter(|p| p.is_empty() || p.starts_with('/'))
            .ok_or("outside root")?;
        let physical = path == "/System/Volumes/Data" || path.starts_with("/System/Volumes/Data/");
        let relative = if physical {
            &path[DATA.len() + 1..]
        } else {
            path
        };
        let parts: Vec<_> = relative.split('/').filter(|s| !s.is_empty()).collect();
        if parts
            .iter()
            .any(|s| matches!(*s, "." | "..") || s.contains('\0'))
        {
            return Err("invalid change".into());
        }
        let first = parts.first().copied().unwrap_or("");
        if Area::Root.exclude(first.as_bytes()) {
            return Ok(());
        }
        let mirror = Area::Data.exclude(first.as_bytes());
        let extra = self.child(ROOT, DATA)?;
        // Some Data subtrees (notably System and usr) are only partially
        // projected into /. Resolve the two sides separately, without ever
        // recursing into the excluded mount namespace in the System tree.
        if !physical || mirror {
            if let Some((key, exact)) = self.resolve(ROOT, &parts)? {
                self.queue(key, exact, change);
            }
        }
        if let Some(data) = extra.filter(|_| !mirror) {
            if let Some((key, exact)) = self.resolve(data, &parts)? {
                self.queue(key, exact, change);
            }
        }
        Ok(())
    }

    fn resolve(&self, root: i64, parts: &[&str]) -> Result<Option<(i64, bool)>> {
        let mut key = root;
        for (i, name) in parts.iter().enumerate() {
            if root == ROOT && i == 1 && parts[0] == "System" && *name == "Volumes" {
                return Ok(None);
            }
            if let Some(next) = self.child(key, name)? {
                key = next;
                continue;
            }
            // A device-relative path may exist only on the other side.
            if i == 0 && !Area::Data.exclude(name.as_bytes()) {
                let parent = self.node(key)?.ok_or("missing volume")?;
                let child = format!("{}/{}", parent.path.trim_end_matches('/'), name);
                if matches!(std::fs::symlink_metadata(&child), Err(e) if e.kind()==std::io::ErrorKind::NotFound)
                {
                    return Ok(None);
                }
            }
            return Ok(Some((key, false)));
        }
        Ok(Some((key, true)))
    }

    fn ancestors(&self, mut key: i64) -> Result<Vec<i64>> {
        let mut ids = Vec::new();
        let mut parent = self
            .db
            .prepare_cached("SELECT parent FROM folders WHERE id=?")?;
        while key > 0 {
            if ids.len() > 161 {
                return Err("cyclic ancestry".into());
            }
            ids.push(key);
            key = parent.query_row([key], |r| r.get(0))?;
        }
        if ids.last() != Some(&ROOT) {
            return Err("broken ancestry".into());
        }
        Ok(ids)
    }

    // Keep changes local until reconciliation is complete. Removing a subtree
    // then discards its pending edits and subtracts its prior total just once.
    fn adjust(&mut self, key: i64, old: &Totals, new: &Totals, check_partial: bool) {
        if !check_partial
            && old.files == new.files
            && old.allocated == new.allocated
            && old.logical == new.logical
        {
            return;
        }
        self.dirty.entry(key).or_default().merge(&Adjustment {
            bytes: Totals {
                allocated: new.allocated - old.allocated,
                logical: new.logical - old.logical,
                files: new.files - old.files,
            },
            check_partial,
        });
    }

    fn scope(&self, node: &Node) -> Result<Scope> {
        let mut scope = self.rules.root(&Root {
            source: Source::StartupDisk,
            path: self.disk.root.clone(),
            optional: false,
            categories: None,
        });
        let mut path = self.disk.root.trim_end_matches('/').to_owned();
        for id in self.ancestors(node.key)?.into_iter().rev().skip(1) {
            let item = self.node(id)?.ok_or("lost parent")?;
            path.push('/');
            path.push_str(&item.name);
            if item.path != path
                || (item.name.contains('/') && !(item.parent == ROOT && item.name == DATA))
                || matches!(item.name.as_str(), "." | ".." | "")
            {
                return Err("inconsistent path".into());
            }
            if path == self.disk.home_path() {
                let home = Dir::reopen(&path, item.expected)?;
                scope = self
                    .disk
                    .scope(self.rules, &scope, &item.name, &path, &home.info);
            } else {
                scope = self.rules.descend(&scope, &item.name);
            }
        }
        Ok(scope)
    }

    // Keep stable ids for unchanged rows. Allocate a disjoint region for a
    // new folder or a parent's replacement file batch. Later edits of the
    // same parent reuse that batch, even if it previously became empty.
    fn allocate(&mut self) -> Result<i64> {
        let lo = (self.index.max_id / STRIDE + 1)
            .checked_mul(STRIDE)
            .and_then(|v| v.checked_add(1))
            .ok_or("id limit")?;
        self.index.max_id = lo;
        Ok(lo)
    }
    fn region(&self, key: i64, lo: i64, hi: Option<i64>) -> Result<()> {
        for ancestor in self.ancestors(key)? {
            if ancestor == ROOT {
                break;
            }
            if let Some(end) = hi {
                self.db
                    .prepare_cached(
                        "INSERT INTO regions VALUES(?,?,?)
                     ON CONFLICT(ancestor,lo) DO UPDATE SET hi=excluded.hi",
                    )?
                    .execute([ancestor, lo, end])?;
            } else {
                self.db
                    .prepare_cached("DELETE FROM regions WHERE ancestor=? AND lo=?")?
                    .execute([ancestor, lo])?;
            }
        }
        Ok(())
    }
    fn patch(&self, key: i64) -> Result<Option<i64>> {
        Ok(self
            .db
            .prepare_cached("SELECT lo FROM patches WHERE parent=?")?
            .query_row([key], |r| r.get(0))
            .optional()?)
    }
    fn subtract(&mut self, node: &Node) -> Result<()> {
        node.local
            .apply(&mut self.index.progress, &mut self.index.eligible, false)?;
        if node.local.failures > 0 {
            self.db
                .prepare_cached("DELETE FROM issues WHERE owner=?")?
                .execute([node.key])?;
        }
        self.db
            .prepare_cached("DELETE FROM shares WHERE parent=?")?
            .execute([node.key])?;
        if node.local.own.files > 0 {
            self.index.detail.as_mut().unwrap().remove(node.key);
        }
        Ok(())
    }
    // Fetch identities in one pass. Unchanged siblings require neither an
    // individual name lookup nor a join against the path table.
    fn child_identities(&self, key: i64) -> Result<HashMap<String, Child>> {
        let mut statement = self
            .db
            .prepare_cached("SELECT name,id,dev,inode,owner FROM folders WHERE parent=?")?;
        let mut rows = statement.query([key])?;
        let mut result = HashMap::new();
        while let Some(row) = rows.next()? {
            if result.len() >= 100_000 {
                return Err("directory exceeds refresh budget".into());
            }
            result.insert(
                row.get(0)?,
                Child {
                    key: row.get(1)?,
                    expected: (row.get::<_, i64>(2)? as _, row.get::<_, i64>(3)? as _),
                    owner: row.get(4)?,
                },
            );
        }
        Ok(result)
    }

    fn children(&self, key: i64) -> Result<Vec<i64>> {
        Ok(self
            .db
            .prepare_cached("SELECT id FROM folders WHERE parent=?")?
            .query_map([key], |row| row.get(0))?
            .collect::<rusqlite::Result<Vec<_>>>()?)
    }
    fn remove(&mut self, key: i64, depth: usize) -> Result<()> {
        if key <= ROOT || depth > 161 {
            return Err("unexpected subtree".into());
        }
        let Some(node) = self.node(key)? else {
            return Ok(());
        };
        for child in self.children(key)? {
            self.remove(child, depth + 1)?;
        }
        if self
            .db
            .prepare_cached("DELETE FROM hardlinks WHERE parent=?")?
            .execute([key])?
            > 0
        {
            return Err("removed hardlink group".into());
        }
        if let Some(lo) = self.patch(key)? {
            self.region(key, lo, None)?;
        }
        if key % STRIDE == 1 {
            self.region(node.parent, key, None)?;
        }
        self.subtract(&node)?;
        if !node.blocked {
            self.index.progress.directories = self
                .index
                .progress
                .directories
                .checked_sub(1)
                .ok_or("directory count")?;
        }
        for sql in [
            "DELETE FROM patches WHERE parent=?",
            "DELETE FROM regions WHERE ancestor=?",
            "DELETE FROM dirs WHERE id=?",
            "DELETE FROM folders WHERE id=?",
        ] {
            self.db.prepare_cached(sql)?.execute([key])?;
        }
        self.dirty.remove(&key);
        if depth == 0 {
            self.adjust(node.parent, &node.totals, &Totals::default(), node.partial);
        }
        Ok(())
    }

    fn directory(
        &mut self,
        parent: &Node,
        scope: &Scope,
        name: String,
        st: &libc::stat,
        recursive: bool,
        cached: Option<Child>,
    ) -> Result<Option<i64>> {
        if let Some(existing) = cached {
            let key = existing.key;
            if existing.expected == id(st) {
                if recursive || existing.owner != st.st_uid {
                    self.todo.push_back((key, true));
                }
                return Ok(Some(key));
            }
            self.remove(key, 0)?;
        }
        let other: Option<i64> = self
            .db
            .prepare_cached("SELECT id FROM folders WHERE dev=? AND inode=?")?
            .query_row(params![st.st_dev as u32 as i64, st.st_ino as i64], |r| {
                r.get(0)
            })
            .optional()?;
        if let Some(key) = other {
            let old = self.node(key)?.ok_or("missing alias")?;
            if old.parent == parent.key && old.name != name {
                // Case-only renames still open under their old spelling on
                // most APFS volumes. Rebuild paths using the listed spelling.
                self.remove(key, 0)?;
            } else {
                match Dir::reopen(&old.path, old.expected) {
                    Ok(_) => return Ok(None), // APFS alias
                    Err(e)
                        if matches!(
                            e.raw_os_error(),
                            Some(libc::ENOENT | libc::ESTALE | libc::ENOTDIR)
                        ) =>
                    {
                        self.remove(key, 0)?
                    }
                    Err(e) => return Err(e.into()),
                }
            }
        }
        let path = format!("{}/{}", parent.path.trim_end_matches('/'), name);
        let key = self.allocate()?;
        let child = self.disk.scope(self.rules, scope, &name, &path, st);
        let record = Record {
            key,
            parent: parent.key,
            name,
            metadata: st.into(),
            verdict: Verdict {
                category: "files",
                policy: LOCKED,
                reason: child.lock,
            },
        };
        self.index
            .insert(&record, &Totals::default(), &Local::default(), key, false)?;
        self.db
            .prepare_cached("INSERT INTO dirs VALUES(?,?)")?
            .execute(params![key, path])?;
        self.index.progress.directories += 1;
        self.region(parent.key, key, Some(key))?;
        self.todo.push_back((key, true));
        Ok(Some(key))
    }

    // Existing files keep their IDs. Append new ones to this parent's
    // private patch, never filling a gap in another worker's ID range.
    fn sparse(
        &mut self,
        node: &Node,
        dir: &Dir,
        scope: &Scope,
        changes: Vec<crate::wide::Edit>,
    ) -> Result<()> {
        let key = node.key;
        let mut local = node.local.clone();
        let mut reused = local.own.files;
        let mut append = None;
        for edit in changes {
            let existing = edit.before.as_ref().map(|s| s.key);
            if let Some(old) = edit.before {
                reused -= 1;
                local.own.files -= 1;
                local.own.allocated -= old.bytes;
                local.own.logical -= old.logical;
                if old.eligible {
                    local.available -= old.bytes;
                    local.eligible -= 1;
                }
                self.db
                    .prepare_cached("DELETE FROM shares WHERE parent=? AND name=?")?
                    .execute(params![key, edit.name])?;
                self.index
                    .detail
                    .as_mut()
                    .unwrap()
                    .remove_file(old.key, key, edit.name.clone());
            }
            let Some(st) = edit.after else { continue };
            let file = if let Some(id) = existing {
                id
            } else {
                let (lo, hi) = match append {
                    Some(pair) => pair,
                    None => match self.patch(key)? {
                        Some(lo) => {
                            let hi = self
                                .db
                                .query_row(
                                    "SELECT hi FROM regions WHERE ancestor=? AND lo=?",
                                    [key, lo],
                                    |r| r.get::<_, i64>(0),
                                )
                                .optional()?
                                .unwrap_or(lo - 1);
                            (lo, hi)
                        }
                        None => {
                            let lo = self.allocate()?;
                            self.db
                                .prepare_cached("INSERT INTO patches VALUES(?,?)")?
                                .execute([key, lo])?;
                            (lo, lo - 1)
                        }
                    },
                };
                let next = hi.checked_add(1).ok_or("file limit")?;
                if next < lo || next / STRIDE != lo / STRIDE {
                    return Err("invalid file interval".into());
                }
                append = Some((lo, next));
                self.index.max_id = self.index.max_id.max(next);
                next
            };
            let bytes = st.st_blocks.max(0).saturating_mul(512);
            let logical = st.st_size.max(0);
            let verdict = self
                .rules
                .file(scope, &edit.name, &st)
                .ok_or("unexpected filter")?;
            if verdict.policy != LOCKED {
                local.available += bytes;
                local.eligible += 1;
            }
            local.own.add(&Totals {
                allocated: bytes,
                logical,
                files: 1,
            });
            let record = Record {
                key: file,
                parent: key,
                name: edit.name,
                metadata: (&st).into(),
                verdict,
            };
            crate::wide::remember(self.db, &record, bytes, logical)?;
            self.index
                .detail
                .as_mut()
                .unwrap()
                .file(record, bytes, logical);
        }
        if let Some((lo, hi)) = append {
            self.region(key, lo, Some(hi))?;
        }
        if local.own.allocated < 0
            || local.own.logical < 0
            || local.available < 0
            || local.available > local.own.allocated
            || local.eligible < 0
            || local.eligible > local.own.files
        {
            return Err("inconsistent shares".into());
        }
        self.index.progress.reused_files += reused as u64;
        node.local
            .apply(&mut self.index.progress, &mut self.index.eligible, false)?;
        self.apply_local(node, dir, scope, &local)
    }

    fn measure(&mut self, key: i64, recursive: bool) -> Result<()> {
        let Some(node) = self.node(key)? else {
            return Ok(());
        };
        if node.key == ROOT && node.path != self.disk.root {
            return Err("wrong root".into());
        }
        let scope = self.scope(&node)?;
        let mut dir = match Dir::reopen(&node.path, node.expected) {
            Ok(dir) if dir.info.st_flags & DATALESS == 0 => dir,
            Err(e)
                if key != ROOT
                    && matches!(
                        e.raw_os_error(),
                        Some(libc::ENOENT | libc::ESTALE | libc::ENOTDIR | libc::ELOOP)
                    ) =>
            {
                self.remove(key, 0)?;
                self.todo.push_back((node.parent, false));
                return Ok(());
            }
            Err(e) if key != ROOT && e.kind() == std::io::ErrorKind::PermissionDenied => {
                if !node.blocked {
                    for child in self.children(key)? {
                        self.remove(child, 0)?;
                    }
                    self.subtract(&node)?;
                    if self
                        .db
                        .prepare_cached("DELETE FROM hardlinks WHERE parent=?")?
                        .execute([key])?
                        > 0
                    {
                        return Err("hardlink permissions".into());
                    }
                    self.index.progress.directories -= 1;
                    self.index.progress.failures += 1;
                    self.db.execute("UPDATE folders SET reason='denied', own_bytes=0,own_logical=0,own_files=0,
                        available=0,eligible=0,failures=1,placeholders=0,links=0,duplicates=0,mounts=0,omitted=0 WHERE id=?",[key])?;
                    if self.index.progress.failures <= 128 {
                        self.db.execute(
                            "INSERT INTO issues VALUES(?,?,?)",
                            params![node.path, e.raw_os_error().unwrap_or(-1), key],
                        )?;
                    }
                    self.adjust(key, &node.local.own, &Totals::default(), true);
                }
                return Ok(());
            }
            _ => return Err("directory state changed".into()),
        };
        self.index.progress.refreshed += 1;
        if node.blocked {
            self.index.progress.directories += 1;
        }
        let area = self.disk.area(&node.path);
        let complete = recursive || node.blocked || node.owner != dir.info.st_uid;
        if !complete
            && area == Area::Ordinary
            && !locally_partial(&node.local)
            && node.local.links == 0
            && node.local.duplicates == 0
            && node.local.omitted == 0
        {
            if let Some(Some(files)) = self.hints.remove(&key) {
                if let Some(edits) =
                    crate::wide::edits(self.db, &dir, key, node.local.own.files, &files)?
                {
                    return self.sparse(&node, &dir, &scope, edits);
                }
            }
        }
        self.subtract(&node)?;
        let wide = area == Area::Ordinary && crate::wide::candidate(&dir);
        let mut remaining = self.child_identities(key)?;
        let mut aliases = self
            .db
            .prepare_cached("SELECT name,dev,ino,counted FROM hardlinks WHERE parent=?")?
            .query_map([key], |row| {
                Ok((
                    row.get::<_, String>(0)?,
                    (
                        (row.get::<_, i64>(1)? as _, row.get::<_, i64>(2)? as _),
                        row.get::<_, bool>(3)?,
                    ),
                ))
            })?
            .collect::<rusqlite::Result<HashMap<_, _>>>()?;
        let mut local = Local::default();
        let mut region = self.patch(key)?;
        let recursive = complete;
        while let Some(entry) = dir.next(area == Area::Ordinary, |name| {
            let omit = area.exclude(name);
            local.omitted += omit as u64;
            omit
        })? {
            let (name, st) = match entry {
                Ok(v) => v,
                Err(e) if e.kind() == std::io::ErrorKind::NotFound => continue,
                Err(e) => return Err(e.into()),
            };
            let identity = id(&st);
            if self.excluded.contains(&Some(identity)) {
                continue;
            }
            if st.st_dev != dir.info.st_dev && !self.disk.data_device(st.st_dev) {
                local.mounts += 1;
                continue;
            }
            if st.st_flags & DATALESS != 0 {
                local.placeholders += 1;
                continue;
            }
            match st.st_mode & libc::S_IFMT {
                libc::S_IFLNK => local.links += 1,
                libc::S_IFDIR => {
                    let cached = remaining.remove(&name);
                    if self
                        .directory(&node, &scope, name, &st, recursive, cached)?
                        .is_none()
                    {
                        local.duplicates += 1;
                    }
                }
                libc::S_IFREG => {
                    if st.st_nlink > 1 {
                        let counted = if let Some((old, winner)) = aliases.remove(&name) {
                            if identity != old {
                                return Err("hardlink replaced".into());
                            }
                            winner
                        } else {
                            let count: i64 = self
                                .db
                                .prepare_cached(
                                    "SELECT count(*) FROM hardlinks WHERE dev=? AND ino=?",
                                )?
                                .query_row(
                                    params![st.st_dev as u32 as i64, st.st_ino as i64],
                                    |r| r.get(0),
                                )?;
                            if count == 0 {
                                self.new_links.insert(identity, st.st_nlink as u64);
                            }
                            self.index.hardlink(key, identity, &name, count == 0)?;
                            count == 0
                        };
                        if !counted {
                            let winner: i64 = self.db.prepare_cached(
                                "SELECT parent FROM hardlinks WHERE dev=? AND ino=? AND counted=1",
                            )?
                                .query_row(params![st.st_dev as u32 as i64,st.st_ino as i64],|r|r.get(0))?;
                            if winner != key {
                                self.todo.push_back((winner, false));
                            }
                            local.duplicates += 1;
                            continue;
                        }
                    }
                    let Some(verdict) = self.rules.file(&scope, &name, &st) else {
                        continue;
                    };
                    let start = match region {
                        Some(lo) => lo,
                        None => {
                            let lo = self.allocate()?;
                            self.db
                                .prepare_cached("INSERT INTO patches VALUES(?,?)")?
                                .execute([key, lo])?;
                            region = Some(lo);
                            lo
                        }
                    };
                    let file = start.checked_add(local.own.files).ok_or("file limit")?;
                    if file / STRIDE != start / STRIDE {
                        return Err("region exhausted".into());
                    }
                    self.index.max_id = self.index.max_id.max(file);
                    let bytes = st.st_blocks.max(0).saturating_mul(512);
                    let logical = st.st_size.max(0);
                    if verdict.policy != LOCKED {
                        local.available += bytes;
                        local.eligible += 1;
                    }
                    local.own.add(&Totals {
                        allocated: bytes,
                        logical,
                        files: 1,
                    });
                    let record = Record {
                        key: file,
                        parent: key,
                        name,
                        metadata: (&st).into(),
                        verdict,
                    };
                    if wide {
                        crate::wide::remember(self.db, &record, bytes, logical)?;
                    }
                    self.index
                        .detail
                        .as_mut()
                        .unwrap()
                        .file(record, bytes, logical);
                }
                _ => {}
            }
        }
        if !aliases.is_empty() {
            return Err("hardlink removed".into());
        }
        if area == Area::Root {
            if let Some(data) = &self.disk.data {
                self.directory(
                    &node,
                    &scope,
                    DATA.into(),
                    data,
                    recursive,
                    remaining.remove(DATA),
                )?
                .ok_or("missing Data")?;
            } else if self.disk.data_error.is_some() {
                return Err("Data unavailable".into());
            }
        }
        for child in remaining.into_values() {
            self.remove(child.key, 0)?;
        }
        // A sparse update may have left holes above the new file count.
        // A full directory enumeration compacts that interval again.
        if let Some(lo) = region {
            self.region(
                key,
                lo,
                (local.own.files > 0).then_some(lo + local.own.files - 1),
            )?;
        }
        self.apply_local(&node, &dir, &scope, &local)
    }

    fn apply_local(&mut self, node: &Node, dir: &Dir, scope: &Scope, local: &Local) -> Result<()> {
        let key = node.key;
        self.adjust(
            key,
            &node.local.own,
            &local.own,
            locally_partial(&node.local) != locally_partial(local),
        );
        local.apply(&mut self.index.progress, &mut self.index.eligible, true)?;
        const UPDATE: &str = "UPDATE folders SET modified=?,accessed=?,owner=?,reason=?,
            own_bytes=?,own_logical=?,own_files=?,available=?,eligible=?,failures=?,
            placeholders=?,links=?,duplicates=?,mounts=?,omitted=? WHERE id=?";
        self.db.prepare_cached(UPDATE)?.execute(params![
            dir.info.st_mtime,
            dir.info.st_atime,
            dir.info.st_uid,
            scope.lock,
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
            local.omitted,
            key
        ])?;
        Ok(())
    }

    fn rollup(&mut self) -> Result<()> {
        for (&(dev, ino), count) in &self.new_links {
            let observed: u64 = self
                .db
                .prepare_cached("SELECT count(*) FROM hardlinks WHERE dev=? AND ino=?")?
                .query_row(params![dev as u32 as i64, ino as i64], |r| r.get(0))?;
            // An existing singleton outside the dirty set might already be counted.
            if observed != *count {
                return Err("incomplete hardlink group".into());
            }
        }
        // Roll up only changed contributions. Parent partial flags depend
        // on descendants, so consult siblings if that status may have changed.
        let mut paths = HashMap::new();
        for &key in self.dirty.keys() {
            let mut parent = 0;
            for (depth, id) in self.ancestors(key)?.into_iter().rev().enumerate() {
                paths.insert(id, (depth, parent));
                parent = id;
            }
        }
        let mut work: Vec<_> = paths.into_iter().collect();
        work.sort_unstable_by_key(|(_, (depth, _))| std::cmp::Reverse(*depth));
        let mut statement = self.db.prepare(
            "UPDATE folders AS f SET allocated=allocated+?,logical=logical+?,files=files+?,
             partial=CASE WHEN ? THEN (failures+placeholders+mounts>0 OR
                EXISTS(SELECT 1 FROM folders c WHERE c.parent=f.id AND c.partial=1))
                ELSE partial END WHERE id=?",
        )?;
        for (key, (_, parent)) in work {
            let delta = self.dirty.remove(&key).ok_or("missing adjustment")?;
            let bytes = &delta.bytes;
            if statement.execute(params![
                bytes.allocated,
                bytes.logical,
                bytes.files,
                delta.check_partial,
                key
            ])? != 1
            {
                return Err("missing aggregate".into());
            }
            if parent > 0 {
                self.dirty.entry(parent).or_default().merge(&delta);
            }
        }
        self.db.execute(
            "UPDATE folders SET last=?1 WHERE id=1 AND last<>?1",
            [self.index.max_id],
        )?;
        self.index.progress.totals = root_totals(self.db)?;
        self.index.progress.groups.clear();
        if self.index.eligible.files < 0
            || self.index.eligible.files > self.index.progress.totals.files
            || self.index.eligible.allocated < 0
            || self.index.eligible.allocated > self.index.progress.totals.allocated
        {
            return Err("bad aggregate".into());
        }
        Ok(())
    }
}

fn root_totals(db: &Connection) -> Result<Totals> {
    Ok(db.query_row(
        "SELECT allocated,logical,files FROM folders WHERE id=1",
        [],
        |row| {
            Ok(Totals {
                allocated: row.get(0)?,
                logical: row.get(1)?,
                files: row.get(2)?,
            })
        },
    )?)
}

pub fn scan(
    db: &Connection,
    disk: &Startup,
    rules: &Rules,
    input: &Request,
    changes: &[Change],
    excluded: [Option<Id>; 3],
) -> Result<()> {
    let start = Instant::now();
    db.set_prepared_statement_cache_capacity(48);
    let mut index = Index::attach(db, input)?;
    index.max_id = db.query_row("SELECT last FROM folders WHERE id=1", [], |r| r.get(0))?;
    index.progress.totals = root_totals(db)?;
    index.progress.incremental = true;
    let p = &mut index.progress;
    db.query_row(
        "SELECT directories,failures,placeholders,links,duplicates,mounts,omitted FROM counters",
        [],
        |r| {
            p.directories = r.get(0)?;
            p.failures = r.get(1)?;
            p.placeholders = r.get(2)?;
            p.links = r.get(3)?;
            p.duplicates = r.get(4)?;
            p.mounts = r.get(5)?;
            p.omitted = r.get(6)?;
            Ok(())
        },
    )?;
    if p.totals.files > 0 {
        (index.eligible.allocated, index.eligible.files) = db.query_row(
            "SELECT available,eligible FROM summary WHERE category='files'",
            [],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )?;
    }
    let mut refresh = Refresh {
        db,
        disk,
        rules,
        index,
        excluded,
        todo: VecDeque::new(),
        visited: HashMap::new(),
        dirty: HashMap::new(),
        new_links: HashMap::new(),
        hints: HashMap::new(),
    };
    let root = refresh.node(ROOT)?.ok_or("missing startup root")?;
    if root.path != disk.root
        || root.parent != 0
        || root.name != disk.root
        || root.expected != id(&Dir::root(&disk.root)?.info)
    {
        return Err("startup identity changed".into());
    }
    let viewer = Pool::viewer(input.interactive);
    refresh.index.snapshot(None, true)?;
    for change in changes {
        refresh.plan(change)?;
    }
    let mut tick = Instant::now();
    while let Some((key, recursive)) = refresh.todo.pop_front() {
        if let Some(&already) = refresh.visited.get(&key) {
            if recursive && !already {
                refresh.visited.insert(key, true);
                for child in refresh.children(key)? {
                    refresh.todo.push_back((child, true));
                }
            }
            continue;
        }
        // A bulk restore or change to a volume-sized tree is faster with
        // the parallel full scanner. Bound retained per-directory state.
        if refresh.visited.len() + refresh.todo.len() > 100_000 {
            return Err("change set exceeds refresh budget".into());
        }
        refresh.visited.insert(key, recursive);
        refresh.measure(key, recursive)?;
        if tick.elapsed().as_millis() > 180 {
            // Retain the previous map until every changed branch agrees.
            refresh.index.publish()?;
            tick = Instant::now();
        }
    }
    refresh.rollup()?;
    refresh.index.finish(start, 1, input, Some(&viewer))
}
