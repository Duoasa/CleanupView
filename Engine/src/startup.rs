//! The macOS startup disk is presented as one logical hierarchy. Walk the
//! normal paths first. Only then look at Data entries without mirrored roots.
use crate::fs::{id, Dir, Id};
use crate::rules::{Rules, Scope, Source};
use crate::Root;
use std::collections::{HashMap, HashSet};

/// Store the device only once per set. A startup scan can visit millions of
/// directories, most of which share a single device number.
#[derive(Default)]
pub struct Seen(HashMap<libc::dev_t, HashSet<libc::ino_t>>);

impl Seen {
    pub fn insert(&mut self, (device, inode): Id) -> bool {
        self.0.entry(device).or_default().insert(inode)
    }
}

pub const DATA: &str = "System/Volumes/Data";

pub struct Startup {
    pub root: String,
    pub data_path: String,
    pub data: Option<libc::stat>,
    pub data_error: Option<i32>,
    data_device: Option<libc::dev_t>,
    system: String,
    home: Option<String>,
}

impl Startup {
    pub fn new(root: &str, home: Option<String>) -> Self {
        let base = root.trim_end_matches('/');
        let data_path = format!("{base}/{DATA}");
        let (data, data_error) = match Dir::root(&data_path) {
            Ok(dir) => (Some(dir.info), None),
            Err(error) if error.raw_os_error() == Some(libc::ENOENT) => (None, None),
            Err(error) => (None, Some(error.raw_os_error().unwrap_or(-1))),
        };
        // A restricted process may be allowed to read normal user paths
        // without being allowed to enumerate the backing Data root itself.
        let data_device = data.as_ref().map(|d| d.st_dev).or_else(|| {
            if root == "/" && matches!(data_error, Some(libc::EPERM | libc::EACCES)) {
                let private = identity(std::path::Path::new("/private"))?.0;
                let library = identity(std::path::Path::new("/Library"))?.0;
                (private == library).then_some(private)
            } else {
                None
            }
        });
        let users = format!("{base}/Users/");
        let home = home.filter(|path| {
            path.strip_prefix(&users).is_some_and(|name| {
                !name.is_empty()
                    && !name.starts_with('.')
                    && !name.contains('/')
                    && !name.eq_ignore_ascii_case("shared")
            })
        });
        Self {
            root: root.to_owned(),
            system: format!("{base}/System"),
            data_path,
            data,
            data_error,
            data_device,
            home,
        }
    }

    pub fn home_path(&self) -> &str {
        self.home.as_deref().unwrap_or("")
    }

    pub fn area(&self, path: &str) -> Area {
        if path == self.root {
            Area::Root
        } else if path == self.system {
            Area::System
        } else if path == self.data_path {
            Area::Data
        } else {
            Area::Ordinary
        }
    }

    pub fn data_device(&self, device: libc::dev_t) -> bool {
        self.data_device == Some(device)
    }

    /// Only the exact, user-owned home in the logical Users tree can switch
    /// from the read-only disk policy to normal manual file review.
    pub fn scope(
        &self,
        rules: &Rules,
        parent: &Scope,
        name: &str,
        path: &str,
        st: &libc::stat,
    ) -> Scope {
        if parent.source == Source::StartupDisk
            && self.home.as_deref() == Some(path)
            && st.st_uid == rules.uid
            && st.st_mode & libc::S_IFMT == libc::S_IFDIR
        {
            return rules.root(&Root {
                path: path.to_owned(),
                source: Source::Analysis,
                optional: false,
                categories: None,
            });
        }
        rules.descend(parent, name)
    }
}

#[derive(Clone, Copy, PartialEq)]
pub enum Area {
    Root,
    System,
    Data,
    Ordinary,
}

impl Area {
    // Reject mount namespaces, automounters and APFS aliases before stat.
    // Specifically keep System/Applications, /private, /usr/local and /opt.
    pub fn exclude(self, name: &[u8]) -> bool {
        match self {
            Self::Ordinary => false,
            Self::Root => matches!(
                name,
                b"Volumes"
                    | b"dev"
                    | b"home"
                    | b"net"
                    | b"Network"
                    | b".vol"
                    | b".file"
                    | b".resolve"
                    | b".nofollow"
            ),
            Self::System => name == b"Volumes",
            // Only parts of System and usr are mirrored. Traverse their
            // other branches and let Seen skip known aliases.
            Self::Data => matches!(
                name,
                b"Users"
                    | b"Library"
                    | b"Applications"
                    | b"Volumes"
                    | b"opt"
                    | b"private"
                    | b"pkg"
                    | b"cores"
                    | b"AppleInternal"
                    | b"dev"
                    | b"home"
                    | b"net"
                    | b"Network"
                    | b"mnt"
            ),
        }
    }
}

pub fn identity(path: &std::path::Path) -> Option<Id> {
    let mut stat = std::mem::MaybeUninit::uninit();
    let path = std::ffi::CString::new(path.as_os_str().as_encoded_bytes()).ok()?;
    if unsafe { libc::lstat(path.as_ptr(), stat.as_mut_ptr()) } != 0 {
        return None;
    }
    Some(id(&unsafe { stat.assume_init() }))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn avoids_aliases_without_hiding_normal_directories() {
        assert!(Area::Root.exclude(b"Volumes"));
        assert!(Area::System.exclude(b"Volumes"));
        assert!(Area::Data.exclude(b"Users"));
        assert!(!Area::Root.exclude(b"Users"));
        assert!(!Area::Root.exclude(b"System"));
        assert!(!Area::System.exclude(b"Library"));
        assert!(!Area::Data.exclude(b".Spotlight-V100"));
        assert!(!Area::Data.exclude(b"usr"));
        assert!(!Area::Data.exclude(b"System"));
        assert!(!Area::Ordinary.exclude(b"Volumes"));
    }
    #[test]
    fn identities_include_device() {
        let mut seen = Seen::default();
        assert!(seen.insert((1, 30)));
        assert!(seen.insert((2, 30)));
        assert!(!seen.insert((1, 30)));
    }
}
