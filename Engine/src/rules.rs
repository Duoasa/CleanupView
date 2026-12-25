//! Eligibility only controls review. The host separately checks every move.
use crate::Root;
use serde::Deserialize;
use std::collections::HashSet;

#[derive(Clone, Copy, PartialEq, Deserialize, Debug)]
#[serde(rename_all = "camelCase")]
pub enum Source {
    Analysis,
    StartupDisk,
    Cache,
    Logs,
    Installers,
    Browser,
    Developer,
    Derived,
    Agent,
    Session,
    Models,
    Backups,
    Project,
    System,
}

pub const LOCKED: i32 = 0;
pub const MANUAL: i32 = 1;
pub const SUGGEST: i32 = 2;
const DAY: i64 = 86_400;
pub struct Verdict {
    pub category: &'static str,
    pub policy: i32,
    pub reason: &'static str,
}

pub struct Rules {
    pub now: i64,
    pub uid: u32,
    pub pins: HashSet<String>,
    pub active: HashSet<String>,
}

#[derive(Clone)]
pub struct Scope {
    pub category: &'static str,
    pub lock: &'static str,
    pub source: Source,
    pub path: String,
    pub generated: bool,
    at_root: bool,
}

fn protected(name: &str) -> bool {
    matches!(
        name,
        "backup"
            | "backups"
            | "backups.backupdb"
            | "timemachine"
            | "keychains"
            | "mail"
            | "messages"
            | "cookies"
            | "service worker"
            | "sessions"
            | "archived_sessions"
            | "secrets"
            | "attachments"
            | "generated_images"
            | "configuration"
            | "private keys"
            | "releaseprep"
            | "approved"
            | "deliverables"
            | "worktrees"
            | "credentials"
            | "config"
            | "memories"
            | "conversations"
            | "blobs"
            | "indexeddb"
            | "extensions"
            | "local storage"
            | "session storage"
            | "mobile documents"
            | "cloudstorage"
            | "icloud drive"
            | "workspaces"
            | "models"
            | "archives"
            | "node_modules"
            | "pods"
    ) || ["dropbox", "onedrive", "google drive"]
        .iter()
        .any(|prefix| name.starts_with(prefix))
        || [
            ".app",
            ".photoslibrary",
            ".framework",
            ".bundle",
            ".xpc",
            ".sparsebundle",
            ".pvm",
            ".appex",
            ".vmwarevm",
            ".xcarchive",
            ".xcodeproj",
            ".xcworkspace",
            ".backupdb",
            ".rtfd",
            ".download",
            ".mbox",
            ".plugin",
            ".playground",
        ]
        .iter()
        .any(|ext| name.ends_with(ext))
}

fn source_category(source: Source) -> &'static str {
    match source {
        Source::Analysis | Source::StartupDisk => "files",
        Source::Cache => "cache",
        Source::Browser => "browser",
        Source::Logs => "logs",
        Source::Installers => "installers",
        Source::Developer | Source::Derived => "developer",
        Source::Agent => "agent",
        Source::Session => "sessions",
        Source::Models => "models",
        Source::Backups => "backups",
        Source::Project => "projects",
        Source::System => "system",
    }
}

impl Rules {
    pub fn pinned(&self, path: &str) -> bool {
        self.pins.iter().any(|p| {
            p == "/" || path == p || path.strip_prefix(p).is_some_and(|s| s.starts_with('/'))
        })
    }

    pub fn root(&self, root: &Root) -> Scope {
        let path = root.path.to_lowercase();
        let lock = if self.pinned(&path) {
            "pinned"
        } else if root.source == Source::StartupDisk
            || (root.source == Source::Analysis
                && (path == "/"
                    || path
                        .split('/')
                        .any(|s| s.starts_with('.') || protected(s) || s == "library")
                    || [
                        "system",
                        "usr",
                        "bin",
                        "sbin",
                        "etc",
                        "opt",
                        "dev",
                        "cores",
                        "applications",
                        "network",
                    ]
                    .contains(&path.split('/').nth(1).unwrap_or(""))
                    || (path.starts_with("/private/")
                        && !path.starts_with("/private/tmp/")
                        && !path.starts_with("/private/var/folders/"))))
        {
            "protected"
        } else if matches!(
            root.source,
            Source::Session | Source::Models | Source::Backups | Source::System | Source::Project
        ) {
            "separate"
        } else if self.active.iter().any(|a| path.split('/').any(|s| s == a)) {
            "running"
        } else {
            ""
        };
        Scope {
            path,
            category: source_category(root.source),
            source: root.source,
            lock,
            generated: false,
            at_root: true,
        }
    }

    pub fn descend(&self, scope: &Scope, name: &str) -> Scope {
        // In a locked analysis branch every descendant inherits its policy.
        // The startup walker checks the exact owner home independently.
        if matches!(scope.source, Source::StartupDisk | Source::Analysis) && !scope.lock.is_empty()
        {
            return Scope {
                path: String::new(),
                source: scope.source,
                category: scope.category,
                lock: scope.lock,
                generated: false,
                at_root: false,
            };
        }
        let lower = name.to_lowercase();
        let mut next = scope.clone();
        next.at_root = false;
        next.path = format!("{}/{}", scope.path.trim_end_matches('/'), lower);
        if scope.source == Source::Project {
            next.generated |= matches!(
                lower.as_str(),
                "node_modules"
                    | ".build"
                    | "deriveddata"
                    | "target"
                    | "dist"
                    | "build"
                    | "__pycache__"
                    | ".venv"
                    | ".next"
                    | "pods"
                    | ".gradle"
                    | "out"
            );
        }
        if scope.source == Source::Derived
            && lower == "intermediates.noindex"
            && scope.path.ends_with("/build")
        {
            next.generated = true;
        }
        if scope.source == Source::Cache && scope.at_root {
            if [
                "com.google.chrome",
                "firefox",
                "org.mozilla.firefox",
                "com.microsoft.edgemac",
                "com.apple.safari",
                "bravesoftware",
                "google",
                "com.brave.browser",
                "chromium",
                "com.tinyspeck.slackmacgap",
                "com.hnc.discord",
                "us.zoom.xos",
                "com.figma.desktop",
                "com.spotify.client",
                "notion.id",
            ]
            .contains(&lower.as_str())
            {
                next.category = "browser";
            }
            if [
                "com.openai.codex",
                "com.anthropic.claudefordesktop",
                "com.google.antigravity",
                "claude",
                "codex",
                "cursor",
            ]
            .contains(&lower.as_str())
            {
                next.category = "agent";
            }
            if [
                "homebrew",
                "pip",
                "yarn",
                "org.swift.swiftpm",
                "com.apple.dt.xcode",
                "cocoapods",
                "go-build",
                "uv",
            ]
            .contains(&lower.as_str())
            {
                next.category = "developer";
            }
        }
        if next.lock.is_empty() {
            next.lock = if self.pins.contains(&next.path) {
                "pinned"
            } else if self.active.contains(&lower) {
                "running"
            } else if lower.starts_with('.')
                || protected(&lower)
                || (scope.source == Source::Analysis && lower == "library")
            {
                "protected"
            } else {
                ""
            };
        }
        next
    }

    pub fn file(&self, s: &Scope, name: &str, st: &libc::stat) -> Option<Verdict> {
        use Source::*;
        if s.source == Project && !s.generated {
            return None;
        }
        let mut result = Verdict {
            category: s.category,
            policy: LOCKED,
            reason: s.lock,
        };
        if !s.lock.is_empty() && s.source != Installers {
            return Some(result);
        }
        let lower = name.to_lowercase();
        let ext = lower.rsplit_once('.').map_or("", |(_, ext)| ext);
        let age = self.now.saturating_sub(st.st_mtime);
        if s.source == Installers && (!matches!(ext, "dmg" | "pkg") || age < 14 * DAY) {
            return None;
        }
        if !s.lock.is_empty() {
            return Some(result);
        }
        let (policy, reason) = if st.st_nlink > 1 {
            (LOCKED, "shared")
        } else if st.st_uid != self.uid
            || st.st_flags
                & (libc::UF_IMMUTABLE
                    | libc::SF_IMMUTABLE
                    | libc::UF_APPEND
                    | libc::SF_APPEND
                    | 0x0008_0000 // SF_RESTRICTED
                    | 0x0010_0000 // SF_NOUNLINK
                    | 0x0080_0000 // SF_FIRMLINK
                    | 0x80) // UF_DATAVAULT
                != 0
        {
            (LOCKED, "protected")
        } else if !self.pins.is_empty() && self.pins.contains(&format!("{}/{}", s.path, lower)) {
            (LOCKED, "pinned")
        } else if name.starts_with('.')
            || matches!(
                ext,
                "key"
                    | "pem"
                    | "p12"
                    | "pfx"
                    | "mobileprovision"
                    | "download"
                    | "part"
                    | "crdownload"
                    | "icloud"
                    | "keychain-db"
                    | "keychain"
                    | "sqlite"
                    | "sqlite3"
                    | "db"
                    | "ssh"
                    | "cert"
                    | "kdbx"
                    | "lock"
                    | "wal"
                    | "shm"
            )
            || lower.contains("password")
            || lower.contains("credential")
            || lower.contains("secret.")
            || lower.contains("token.")
            || lower.ends_with("-wal")
            || lower.ends_with("-shm")
            || lower.ends_with("-journal")
            || matches!(
                lower.as_str(),
                "token"
                    | "login data"
                    | "secret"
                    | "id_rsa"
                    | "id_ed25519"
                    | "history"
                    | "key"
                    | "cookies"
                    | "preferences"
                    | "local state"
                    | "web data"
                    | "manifest"
                    | "current"
                    | "lock"
                    | "auth.json"
                    | "id_dsa"
                    | "id_ecdsa"
                    | "credentials.json"
            )
        {
            (LOCKED, "protected")
        } else if s.source == Analysis {
            (MANUAL, "manual")
        } else if age < DAY {
            (LOCKED, "recent")
        } else {
            match s.source {
                Installers => (MANUAL, "installer"),
                Logs if matches!(ext, "log" | "xcactivitylog" | "crash" | "ips") => {
                    if age >= 30 * DAY {
                        (SUGGEST, "oldLog")
                    } else {
                        (MANUAL, "log")
                    }
                }
                Derived
                    if s.generated
                        && matches!(ext, "o" | "pcm" | "d" | "dia" | "swiftdeps" | "bc") =>
                {
                    (MANUAL, "rebuild")
                }
                Cache | Browser | Agent | Developer
                    if matches!(
                        ext,
                        "cache"
                            | "cached"
                            | "tmp"
                            | "blob"
                            | "dat"
                            | "data"
                            | "bin"
                            | ""
                            | "crate"
                            | "whl"
                    ) =>
                {
                    if age >= 14 * DAY
                        && matches!(ext, "cache" | "cached" | "tmp")
                        && s.category == "cache"
                    {
                        (SUGGEST, "oldCache")
                    } else if matches!(s.category, "developer" | "agent") {
                        (MANUAL, "rebuild")
                    } else {
                        (MANUAL, "cache")
                    }
                }
                _ => (LOCKED, "unknown"),
            }
        };
        result.policy = policy;
        result.reason = reason;
        Some(result)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn rules() -> Rules {
        Rules {
            now: 1_900_000_000,
            uid: 501,
            pins: ["/test/caches/pinned".into()].into(),
            active: ["running".into()].into(),
        }
    }
    fn root(source: Source) -> Scope {
        rules().root(&Root {
            path: "/Test/Caches".to_string(),
            source,
            optional: false,
            categories: None,
        })
    }
    fn record(age: i64) -> libc::stat {
        // No actual file is opened.
        let mut f: libc::stat = unsafe { std::mem::zeroed() };
        f.st_uid = 501;
        f.st_nlink = 1;
        f.st_mtime = rules().now - age * DAY;
        f
    }
    #[test]
    fn negative_evidence_wins() {
        let r = rules();
        let cache = root(Source::Cache);
        for name in [
            "Pinned",
            "Running",
            "Backup",
            "Library.photoslibrary",
            "Service Worker",
            "Keychains",
            ".git",
            "Approved",
            "CloudStorage",
            "Extensions",
        ] {
            let dir = r.descend(&cache, name);
            assert_eq!(
                r.file(&dir, "test.tmp", &record(100)).unwrap().policy,
                LOCKED,
                "{name}"
            );
        }
        for file in [
            "session.db",
            "login-token.cache",
            "ssh.key",
            "cli.lock",
            ".env",
            "cache.sqlite-wal",
            "report.pdf",
            "safe.tmp.download",
        ] {
            assert_eq!(
                r.file(&cache, file, &record(100)).unwrap().policy,
                LOCKED,
                "{file}"
            );
        }
        let mut f = record(100);
        f.st_nlink = 2;
        assert_eq!(r.file(&cache, "old.tmp", &f).unwrap().policy, LOCKED);
        f.st_nlink = 1;
        f.st_uid = 0;
        assert_eq!(r.file(&cache, "old.tmp", &f).unwrap().policy, LOCKED);
    }

    #[test]
    fn boundaries_and_expensive_rebuilds() {
        let r = rules();
        for (source, filename, days, policy) in [
            (Source::Logs, "app.log", 29, MANUAL),
            (Source::Logs, "app.log", 30, SUGGEST),
            (Source::Cache, "expired.cache", 14, SUGGEST),
            (Source::Cache, "new.cache", 0, LOCKED),
            (Source::Browser, "cached.cache", 90, MANUAL),
            (Source::Developer, "cli.crate", 30, MANUAL),
            (Source::Agent, "data.tmp", 90, MANUAL),
            (Source::Session, "file.log", 365, LOCKED),
            (Source::Installers, "tools.dmg", 14, MANUAL),
            (Source::Analysis, "movie.mov", 0, MANUAL),
            (Source::Models, "blob", 90, LOCKED),
            (Source::Backups, "old.cache", 360, LOCKED),
        ] {
            assert_eq!(
                r.file(&root(source), filename, &record(days))
                    .unwrap()
                    .policy,
                policy
            );
        }
        assert!(r
            .file(&root(Source::Installers), "tools.pkg", &record(13))
            .is_none());
        assert!(r
            .file(&root(Source::Installers), "private.zip", &record(365))
            .is_none());
    }

    #[test]
    fn project_is_inventory_only() {
        let r = rules();
        let repo = root(Source::Project);
        assert!(r.file(&repo, "main.rs", &record(100)).is_none());
        let output = r.descend(&repo, "target");
        assert_eq!(
            r.file(&output, "release.tmp", &record(100)).unwrap().policy,
            LOCKED
        );
        let analysis = r.descend(&root(Source::Analysis), "Service Worker");
        assert_eq!(
            r.file(&analysis, "video.mp4", &record(100)).unwrap().policy,
            LOCKED
        );
    }

    #[test]
    fn category_uses_direct_child_not_arbitrary_descendant() {
        let r = rules();
        let owner = r.descend(&root(Source::Cache), "App");
        assert_eq!(r.descend(&owner, "Google").category, "cache");
        assert_eq!(
            r.descend(&root(Source::Cache), "com.google.Chrome")
                .category,
            "browser"
        );
    }
}
