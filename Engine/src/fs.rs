//! A directory stream owns its descriptor. Children are opened relative to that
//! descriptor and checked against the entry seen by the parent.
use std::ffi::{CStr, CString};
use std::io::{self, Error};
use std::mem::MaybeUninit;
use std::os::fd::RawFd;
use std::ptr::NonNull;

pub const DATALESS: u32 = 0x4000_0000; // SF_DATALESS in Darwin's sys/stat.h
pub type Id = (libc::dev_t, libc::ino_t);
pub fn id(s: &libc::stat) -> Id {
    (s.st_dev, s.st_ino)
}

pub struct Dir {
    stream: Option<NonNull<libc::DIR>>,
    batch: Option<crate::bulk::Batch>,
    fd: RawFd,
    pub info: libc::stat,
}
impl Drop for Dir {
    fn drop(&mut self) {
        unsafe {
            if let Some(stream) = self.stream {
                libc::closedir(stream.as_ptr());
            } else {
                libc::close(self.fd);
            }
        }
    }
}
impl Dir {
    pub fn root(path: &str) -> io::Result<Self> {
        let dir = Self::open(libc::AT_FDCWD, &CString::new(path)?)?;
        let mut v = MaybeUninit::uninit();
        if unsafe { libc::fstatfs(dir.fd, v.as_mut_ptr()) } != 0 {
            return Err(Error::last_os_error());
        }
        if unsafe { v.assume_init().f_flags } & libc::MNT_LOCAL as u32 == 0 {
            return Err(Error::from_raw_os_error(libc::ENOTSUP));
        }
        Ok(dir)
    }

    fn open(parent: RawFd, name: &CStr) -> io::Result<Self> {
        let flags = libc::O_RDONLY
            | libc::O_DIRECTORY
            | libc::O_CLOEXEC
            | libc::O_NOFOLLOW_ANY
            | libc::O_NONBLOCK;
        let fd = unsafe { libc::openat(parent, name.as_ptr(), flags) };
        if fd < 0 {
            return Err(Error::last_os_error());
        }
        let mut info = MaybeUninit::uninit();
        if unsafe { libc::fstat(fd, info.as_mut_ptr()) } != 0 {
            let err = Error::last_os_error();
            unsafe {
                libc::close(fd);
            }
            return Err(err);
        }
        Ok(Self {
            stream: None,
            batch: None,
            fd,
            info: unsafe { info.assume_init() },
        })
    }

    pub fn reopen(path: &str, expected: Id) -> io::Result<Self> {
        let dir = Self::open(libc::AT_FDCWD, &CString::new(path)?)?;
        if id(&dir.info) != expected {
            return Err(Error::from_raw_os_error(libc::ESTALE));
        }
        Ok(dir)
    }

    pub fn child(&self, name: &str, expected: Id) -> io::Result<Self> {
        let dir = Self::open(self.fd, &CString::new(name)?)?;
        if id(&dir.info) != expected {
            return Err(Error::from_raw_os_error(libc::ESTALE));
        }
        Ok(dir)
    }

    pub fn file_info(&self, name: &str) -> io::Result<libc::stat> {
        metadata(self.fd, &CString::new(name)?)
    }

    // Verify membership without asking the filesystem for the attributes of
    // every file. Use an independent stream so a failed check can fall back
    // to normal enumeration starting at the first entry.
    pub fn names(&self, mut visit: impl FnMut(&str, u64, u8) -> bool) -> io::Result<bool> {
        let mut copy = Self::open(self.fd, c".")?;
        let stream =
            NonNull::new(unsafe { libc::fdopendir(copy.fd) }).ok_or_else(Error::last_os_error)?;
        copy.stream = Some(stream);
        loop {
            // The name and fields are borrowed only until the next readdir.
            unsafe {
                *libc::__error() = 0;
                let entry = libc::readdir(stream.as_ptr());
                if entry.is_null() {
                    return Ok(*libc::__error() == 0);
                }
                let raw = CStr::from_ptr((*entry).d_name.as_ptr());
                let Ok(name) = raw.to_str() else {
                    return Ok(false);
                };
                if name != "." && name != ".." && !visit(name, (*entry).d_ino, (*entry).d_type) {
                    return Ok(false);
                }
            }
        }
    }

    // A readdir error ends this directory. An individual unreadable entry does not.
    pub fn next(
        &mut self,
        use_bulk: bool,
        mut exclude: impl FnMut(&[u8]) -> bool,
    ) -> io::Result<Option<io::Result<(String, libc::stat)>>> {
        if use_bulk && self.stream.is_none() {
            let batch = self.batch.get_or_insert_with(crate::bulk::Batch::new);
            match batch.next(self.fd) {
                Err(e)
                    if !batch.started
                        && matches!(
                            e.raw_os_error(),
                            Some(libc::ENOTSUP | libc::ENOSYS | libc::EINVAL | libc::EOPNOTSUPP)
                        ) =>
                {
                    // Never mix the two enumeration interfaces on the same fd.
                    *self = Self::open(self.fd, c".")?;
                }
                other => return other,
            }
        }
        let stream = match self.stream {
            Some(stream) => stream,
            None => {
                let stream = NonNull::new(unsafe { libc::fdopendir(self.fd) })
                    .ok_or_else(Error::last_os_error)?;
                self.stream = Some(stream);
                stream
            }
        };
        loop {
            unsafe {
                *libc::__error() = 0;
                let p = libc::readdir(stream.as_ptr());
                if p.is_null() {
                    if *libc::__error() != 0 {
                        return Err(Error::last_os_error());
                    }
                    return Ok(None);
                }
                let name = CStr::from_ptr((*p).d_name.as_ptr());
                if matches!(name.to_bytes(), b"." | b"..") || exclude(name.to_bytes()) {
                    continue;
                }
                return Ok(Some(
                    name.to_str()
                        .map_err(|_| Error::from_raw_os_error(libc::EILSEQ))
                        .and_then(|n| metadata(self.fd, name).map(|st| (n.to_owned(), st))),
                ));
            }
        }
    }
}

pub fn metadata(fd: RawFd, name: &CStr) -> io::Result<libc::stat> {
    let mut info = MaybeUninit::uninit();
    if unsafe {
        libc::fstatat(
            fd,
            name.as_ptr(),
            info.as_mut_ptr(),
            libc::AT_SYMLINK_NOFOLLOW,
        )
    } != 0
    {
        return Err(Error::last_os_error());
    }
    Ok(unsafe { info.assume_init() })
}
