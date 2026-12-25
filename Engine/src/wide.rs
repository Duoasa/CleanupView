//! Sparse updates for directories with many direct files. These contributions
//! belong to the space database. They never read the detail writer's database
//! and cannot be used to select or operate on a file.
use crate::fs::{Dir, DATALESS};
use crate::parallel::Record;
use crate::{rules::LOCKED, Request, Result};
use rusqlite::{params, Connection, OptionalExtension};
use std::collections::{HashMap, HashSet};

pub const MIN_FILES: i64 = 4096;
pub const MAX_FILES: i64 = 131_072;
const MAX_EDITS: usize = 2048;

// On APFS the directory link count is a cheap, saturating hint. Neither
// membership nor correctness depends on its accuracy.
pub fn candidate(dir: &Dir) -> bool {
    i64::from(dir.info.st_nlink) >= MIN_FILES
}

pub fn prepare(db: &Connection, request: &Request) -> Result<()> {
    db.execute_batch(
        "CREATE TABLE IF NOT EXISTS shares(
          parent INTEGER,name TEXT,id INTEGER,ino INTEGER,allocated INTEGER,logical INTEGER,eligible INTEGER,
          PRIMARY KEY(parent,name)) WITHOUT ROWID;
         CREATE TABLE IF NOT EXISTS share_generation(token TEXT);",
    )?;
    // An older worker can still open the v3 databases. If it advanced their
    // generation, discard only these optional hints before using the pair.
    let token: Option<String> = db
        .query_row("SELECT token FROM share_generation", [], |r| r.get(0))
        .optional()?;
    if token != request.previous {
        db.execute("DELETE FROM shares", [])?;
    }
    db.execute("DELETE FROM share_generation", [])?;
    db.execute("INSERT INTO share_generation VALUES(?)", [request.token()])?;
    Ok(())
}

pub fn remember(db: &Connection, record: &Record, bytes: i64, logical: i64) -> Result<()> {
    db.prepare_cached("INSERT INTO shares VALUES(?,?,?,?,?,?,?)")?
        .execute(params![
            record.parent,
            record.name,
            record.key,
            record.metadata.inode,
            bytes,
            logical,
            record.verdict.policy != LOCKED
        ])?;
    Ok(())
}

pub struct Share {
    pub key: i64,
    inode: u64,
    pub bytes: i64,
    pub logical: i64,
    pub eligible: bool,
}

pub struct Edit {
    pub name: String,
    pub before: Option<Share>,
    pub after: Option<libc::stat>,
}

// A full name/identity pass catches missed rename partners, case changes,
// replacements, and directory changes. Never mutate either database until
// this check has succeeded for the whole directory.
pub fn edits(
    db: &Connection,
    dir: &Dir,
    key: i64,
    count: i64,
    files: &[String],
) -> Result<Option<Vec<Edit>>> {
    if !(MIN_FILES..=MAX_FILES).contains(&count)
        || files.is_empty()
        || files.len() > MAX_EDITS
        || files
            .iter()
            .any(|n| n.is_empty() || matches!(n.as_str(), "." | "..") || n.contains(['/', '\0']))
    {
        return Ok(None);
    }
    if db
        .prepare_cached("SELECT 1 FROM hardlinks WHERE parent=? LIMIT 1")?
        .exists([key])?
    {
        return Ok(None);
    }
    let mut children = HashMap::new();
    let mut names = 0;
    {
        let mut stmt = db.prepare_cached("SELECT name,dev,inode FROM folders WHERE parent=?")?;
        let mut rows = stmt.query([key])?;
        while let Some(r) = rows.next()? {
            let name: String = r.get(0)?;
            names += name.len();
            if children.len() >= 4096
                || names > 8 * 1024 * 1024
                || r.get::<_, i64>(1)? != dir.info.st_dev as u32 as i64
            {
                return Ok(None);
            }
            children.insert(name, r.get::<_, i64>(2)? as u64);
        }
    }
    let mut old = HashMap::with_capacity(count as usize);
    {
        let mut stmt = db.prepare_cached(
            "SELECT name,id,ino,allocated,logical,eligible FROM shares WHERE parent=?",
        )?;
        let mut rows = stmt.query([key])?;
        while let Some(r) = rows.next()? {
            let name: String = r.get(0)?;
            names += name.len();
            if names > 8 * 1024 * 1024 || old.len() >= count as usize {
                return Ok(None);
            }
            old.insert(
                name,
                Share {
                    key: r.get(1)?,
                    inode: r.get::<_, i64>(2)? as u64,
                    bytes: r.get(3)?,
                    logical: r.get(4)?,
                    eligible: r.get(5)?,
                },
            );
        }
    }
    if old.len() != count as usize {
        return Ok(None);
    }
    let mut targets: HashSet<_> = files.iter().map(String::as_str).collect();
    let mut edits = Vec::new();
    let ok = dir.names(|name, ino, kind| {
        if kind == libc::DT_DIR {
            return children.remove(name) == Some(ino) && !targets.contains(name);
        }
        if kind != libc::DT_REG {
            return false;
        }
        let before = old.remove(name);
        // A name can appear between the event barrier and readdir. Verify
        // new or replaced files exactly as if they had been named in the log.
        if !targets.remove(name) && before.as_ref().is_some_and(|s| s.inode == ino) {
            return true;
        }
        if edits.len() >= MAX_EDITS {
            return false;
        }
        let Ok(st) = dir.file_info(name) else {
            return false;
        };
        if st.st_dev != dir.info.st_dev
            || st.st_ino != ino
            || st.st_nlink != 1
            || st.st_mode & libc::S_IFMT != libc::S_IFREG
            || st.st_flags & DATALESS != 0
        {
            return false;
        }
        edits.push(Edit {
            name: name.to_owned(),
            before,
            after: Some(st),
        });
        true
    });
    if !matches!(ok, Ok(true)) || !children.is_empty() || old.len() + edits.len() > MAX_EDITS {
        return Ok(None);
    }
    // Only a confirmed ENOENT permits subtracting a missing name. In
    // particular, an alias with different normalization must not be counted twice.
    for name in targets {
        if !old.contains_key(name)
            && !matches!(dir.file_info(name), Err(e) if e.kind()==std::io::ErrorKind::NotFound)
        {
            return Ok(None);
        }
    }
    for (name, before) in old {
        if !matches!(dir.file_info(&name), Err(e) if e.kind()==std::io::ErrorKind::NotFound) {
            return Ok(None);
        }
        edits.push(Edit {
            name,
            before: Some(before),
            after: None,
        });
    }
    let after = dir.file_info(".")?;
    if (
        after.st_mtime,
        after.st_mtime_nsec,
        after.st_ctime,
        after.st_ctime_nsec,
    ) != (
        dir.info.st_mtime,
        dir.info.st_mtime_nsec,
        dir.info.st_ctime,
        dir.info.st_ctime_nsec,
    ) {
        return Ok(None);
    }
    Ok(Some(edits))
}
