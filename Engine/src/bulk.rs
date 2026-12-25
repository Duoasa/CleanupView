//! Darwin walks a directory in one or more batches of metadata. No file
//! content or extended attribute value is requested. The wire layout follows
//! getattrlistbulk(2) with FSOPT_PACK_INVAL_ATTRS on 64-bit macOS.
use std::cell::RefCell;
use std::ffi::CStr;
use std::io::{self, Error};
use std::os::fd::RawFd;

const ATTR_CMN_ERROR: u32 = 0x2000_0000;
const SF_FIRMLINK: u32 = 0x0080_0000;
const COMMON: u32 = libc::ATTR_CMN_RETURNED_ATTRS
    | ATTR_CMN_ERROR
    | libc::ATTR_CMN_NAME
    | libc::ATTR_CMN_DEVID
    | libc::ATTR_CMN_OBJTYPE
    | libc::ATTR_CMN_MODTIME
    | libc::ATTR_CMN_CHGTIME
    | libc::ATTR_CMN_ACCTIME
    | libc::ATTR_CMN_OWNERID
    | libc::ATTR_CMN_FLAGS
    | libc::ATTR_CMN_FILEID;
const FILE: u32 =
    libc::ATTR_FILE_LINKCOUNT | libc::ATTR_FILE_ALLOCSIZE | libc::ATTR_FILE_DATALENGTH;
const DIR: u32 = libc::ATTR_DIR_MOUNTSTATUS;
const VREG: u32 = 1;
const VDIR: u32 = 2;
const VLNK: u32 = 5;

// Reuse page-aligned-sized allocations within each traversal thread. Deep
// or pathological trees cannot make the retained free list grow unboundedly.
thread_local! {
    static SPARE: RefCell<Vec<Box<[u8]>>> = const { RefCell::new(Vec::new()) };
}

pub struct Batch {
    // Heap allocation keeps the recursion stack small, even for very deep trees.
    buffer: Box<[u8]>,
    offset: usize,
    remaining: usize,
    pub started: bool,
    exhausted: bool,
}

impl Drop for Batch {
    fn drop(&mut self) {
        let _ = SPARE.try_with(|spare| {
            let mut pool = spare.borrow_mut();
            if pool.len() < 12 {
                pool.push(std::mem::take(&mut self.buffer));
            }
        });
    }
}

impl Batch {
    pub fn new() -> Self {
        Self {
            buffer: SPARE
                .with(|s| s.borrow_mut().pop())
                .unwrap_or_else(|| vec![0; 16 * 1024].into_boxed_slice()),
            offset: 0,
            remaining: 0,
            started: false,
            exhausted: false,
        }
    }

    pub fn fill(&mut self, fd: RawFd) -> io::Result<()> {
        if self.remaining == 0 && !self.exhausted {
            let mut list = libc::attrlist {
                bitmapcount: libc::ATTR_BIT_MAP_COUNT,
                reserved: 0,
                commonattr: COMMON,
                volattr: 0,
                dirattr: DIR,
                fileattr: FILE,
                forkattr: 0,
            };
            let count = unsafe {
                libc::getattrlistbulk(
                    fd,
                    (&mut list as *mut libc::attrlist).cast(),
                    self.buffer.as_mut_ptr().cast(),
                    self.buffer.len(),
                    libc::FSOPT_PACK_INVAL_ATTRS as u64,
                )
            };
            if count < 0 {
                return Err(Error::last_os_error());
            }
            self.exhausted = count == 0;
            self.started = true;
            self.offset = 0;
            self.remaining = count as usize;
        }
        Ok(())
    }

    pub fn next(&mut self, fd: RawFd) -> io::Result<Option<io::Result<(String, libc::stat)>>> {
        self.fill(fd)?;
        if self.exhausted {
            return Ok(None);
        }
        let raw = self.buffer.get(self.offset..).ok_or_else(invalid)?;
        let len = u32_at(raw, 0)? as usize;
        let record = raw.get(..len).filter(|_| len >= 24).ok_or_else(invalid)?;
        self.offset += len;
        self.remaining -= 1;
        Ok(Some(decode(fd, record)))
    }
}

fn invalid() -> Error {
    Error::from_raw_os_error(libc::EIO)
}

// Attribute groups are packed at 4-byte boundaries, including unaligned
// 64-bit fields. Use checked slices rather than casting them to a C struct.
fn bytes<const N: usize>(record: &[u8], offset: usize) -> io::Result<[u8; N]> {
    record
        .get(offset..offset + N)
        .and_then(|s| s.try_into().ok())
        .ok_or_else(invalid)
}
fn u32_at(record: &[u8], offset: usize) -> io::Result<u32> {
    Ok(u32::from_ne_bytes(bytes(record, offset)?))
}
fn i64_at(record: &[u8], offset: usize) -> io::Result<i64> {
    Ok(i64::from_ne_bytes(bytes(record, offset)?))
}

fn decode(fd: RawFd, record: &[u8]) -> io::Result<(String, libc::stat)> {
    // Length + attribute_set_t, then error, then the relative name reference.
    let common = u32_at(record, 4)?;
    let error = u32_at(record, 24)?;
    if common & ATTR_CMN_ERROR != 0 && error != 0 {
        return Err(Error::from_raw_os_error(error as i32));
    }
    if common & libc::ATTR_CMN_NAME == 0 {
        return Err(invalid());
    }
    let start = 28 + u32_at(record, 28)? as usize;
    let end = start + u32_at(record, 32)? as usize;
    let raw = record
        .get(start..end)
        .filter(|_| start >= 36)
        .and_then(|s| CStr::from_bytes_with_nul(s).ok())
        .ok_or_else(invalid)?;
    let name = raw
        .to_str()
        .map_err(|_| Error::from_raw_os_error(libc::EILSEQ))?;
    if name.is_empty() || matches!(name, "." | "..") || name.contains('/') {
        return Err(invalid());
    }
    let fallback = || super::fs::metadata(fd, raw).map(|s| (name.to_owned(), s));
    if common & COMMON != COMMON || start < 108 {
        return fallback();
    }
    let kind = u32_at(record, 40)?;
    let flags = u32_at(record, 96)?;
    // The kernel reports the placeholder inode of a firmlink, and the
    // underlying directory at a mount point. Resolve these through fstatat.
    if flags & SF_FIRMLINK != 0 {
        return fallback();
    }
    let mut st: libc::stat = unsafe { std::mem::zeroed() };
    st.st_mode = match kind {
        VDIR => {
            if start < 112
                || u32_at(record, 12)? & DIR != DIR
                || u32_at(record, 108)? & libc::DIR_MNTSTATUS_MNTPOINT != 0
            {
                return fallback();
            }
            libc::S_IFDIR
        }
        VREG => {
            if start < 128 || u32_at(record, 16)? & FILE != FILE || flags & libc::UF_COMPRESSED != 0
            {
                return fallback();
            }
            let count = u32_at(record, 108)?;
            let allocated = i64_at(record, 112)?;
            st.st_size = i64_at(record, 120)?;
            if count == 0
                || count > u16::MAX as u32
                || allocated < 0
                || allocated % 512 != 0
                || st.st_size < 0
            {
                return fallback();
            }
            st.st_nlink = count as libc::nlink_t;
            st.st_blocks = allocated / 512;
            libc::S_IFREG
        }
        VLNK => libc::S_IFLNK,
        _ => return fallback(),
    };
    st.st_dev = u32_at(record, 36)? as libc::dev_t;
    st.st_mtime = i64_at(record, 44)?;
    st.st_mtime_nsec = i64_at(record, 52)?;
    st.st_ctime = i64_at(record, 60)?;
    st.st_ctime_nsec = i64_at(record, 68)?;
    st.st_atime = i64_at(record, 76)?;
    st.st_atime_nsec = i64_at(record, 84)?;
    st.st_uid = u32_at(record, 92)?;
    st.st_flags = flags;
    st.st_ino = u64::from_ne_bytes(bytes(record, 100)?);
    if st.st_ino == 0 || !(0..1_000_000_000).contains(&st.st_ctime_nsec) {
        return fallback();
    }
    Ok((name.to_owned(), st))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn invalid_offsets_and_truncated_records_are_rejected() {
        for len in 0..40 {
            assert!(decode(-1, &vec![0u8; len]).is_err());
        }
        let mut record = [0; 140];
        record[4..8].copy_from_slice(&COMMON.to_ne_bytes());
        record[28..32].copy_from_slice(&u32::MAX.to_ne_bytes());
        record[32..36].copy_from_slice(&8u32.to_ne_bytes());
        assert!(decode(-1, &record).is_err());
    }
}
