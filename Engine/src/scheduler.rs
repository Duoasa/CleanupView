//! A fixed worker pool with a bounded queue of independent subtrees. Workers
//! always retain their own depth-first path when the queue has enough work.
//! The writer is not one of these threads, so it can keep draining batches.
use crate::fs::Id;
use crate::rules::Scope;
use std::collections::VecDeque;
use std::io::{self, BufRead, Read};
use std::sync::atomic::{AtomicBool, AtomicI64, AtomicUsize, Ordering};
use std::sync::{Arc, Condvar, Mutex};
use std::thread;

pub const ROOT: i64 = 1;
pub const STRIDE: i64 = 1 << 32;
const MAX_WAITING: usize = 512;

pub struct Job {
    pub key: i64,
    pub path: String,
    pub expected: Id,
    pub scope: Scope,
    pub depth: usize,
    pub slow: bool,
}

#[derive(Default)]
struct Queue {
    local: VecDeque<Job>,
    cloud: VecDeque<Job>,
    // This must run after the logical hierarchy so the normal aliases win.
    extra: Option<Job>,
    active: usize,
    active_cloud: usize,
    focus_path: String,
}

pub struct Pool {
    queue: Mutex<Queue>,
    wake: Condvar,
    queued: AtomicUsize,
    next_region: AtomicI64,
    stopped: AtomicBool,
    focus: Arc<AtomicI64>,
    pub size: usize,
}

impl Pool {
    pub fn new(job: Job, interactive: bool, size: usize) -> Self {
        let mut pool = Self::viewer(interactive);
        pool.size = size;
        pool.queued.store(1, Ordering::Relaxed);
        pool.queue.get_mut().unwrap().local.push_back(job);
        pool
    }

    // The incremental path needs the same independent focus channel while
    // files are still being committed, without starting traversal workers.
    pub fn viewer(interactive: bool) -> Self {
        let focus = Arc::new(AtomicI64::new(ROOT));
        if interactive {
            let view = focus.clone();
            // The host closes this pipe on exit. No filesystem paths or
            // operations are accepted from the control stream.
            let _ = thread::Builder::new()
                .name("scan focus".into())
                .spawn(move || {
                    let mut input = io::stdin().lock();
                    let mut line = String::with_capacity(24);
                    loop {
                        line.clear();
                        let Ok(1..=24) = input.by_ref().take(25).read_line(&mut line) else {
                            break;
                        };
                        if let Ok(id @ 1..) = line.trim().parse::<i64>() {
                            view.store(id, Ordering::Relaxed);
                        }
                    }
                });
        }
        Self {
            queue: Mutex::new(Queue::default()),
            wake: Condvar::new(),
            queued: AtomicUsize::new(0),
            next_region: AtomicI64::new(1),
            stopped: AtomicBool::new(false),
            focus,
            size: 0,
        }
    }

    pub fn target(&self) -> i64 {
        self.focus.load(Ordering::Relaxed)
    }

    pub fn prioritize(&self, path: &str) {
        let mut state = self.queue.lock().unwrap();
        if state.focus_path != path {
            state.focus_path.clear();
            state.focus_path.push_str(path);
        }
    }

    pub fn waiting(&self) -> usize {
        self.queued.load(Ordering::Relaxed)
    }

    // Reserve space before publishing the parent edge to the writer. A
    // receiving thread can never close a child before its parent knows of it.
    pub fn reserve(&self, urgent: bool) -> Option<i64> {
        let limit = if urgent { MAX_WAITING } else { self.size * 3 };
        if self.queued.fetch_add(1, Ordering::Relaxed) >= limit {
            self.queued.fetch_sub(1, Ordering::Relaxed);
            return None;
        }
        self.reserve_region()
    }

    pub fn reserve_extra(&self) -> Option<i64> {
        self.queued.fetch_add(1, Ordering::Relaxed);
        self.reserve_region()
    }

    fn reserve_region(&self) -> Option<i64> {
        let region = self.next_region.fetch_add(1, Ordering::Relaxed);
        if region >= i32::MAX as i64 {
            self.queued.fetch_sub(1, Ordering::Relaxed);
            return None;
        }
        Some(region * STRIDE + 1)
    }

    pub fn push(&self, job: Job, extra: bool) {
        let mut state = self.queue.lock().unwrap();
        if extra {
            state.extra = Some(job);
        } else if job.slow {
            state.cloud.push_back(job);
        } else if job.depth <= 4
            && matches!(
                job.path.rsplit('/').next(),
                Some(
                    "Users"
                        | "Library"
                        | "Caches"
                        | "Application Support"
                        | "Developer"
                        | "Documents"
                )
            )
        {
            // Begin wide branches while other walkers still have local
            // work. An explicit user focus still wins in pick().
            state.local.push_front(job);
        } else {
            state.local.push_back(job);
        }
        self.wake.notify_one();
    }

    fn pick(jobs: &mut VecDeque<Job>, id: i64, path: &str) -> Option<Job> {
        if id != ROOT && !jobs.is_empty() {
            if let Some(index) = jobs.iter().position(|j| {
                j.key == id
                    || (!path.is_empty()
                        && j.path
                            .strip_prefix(path)
                            .is_some_and(|s| s.starts_with('/')))
            }) {
                return jobs.remove(index);
            }
        }
        jobs.pop_front()
    }

    pub fn take(&self) -> Option<Job> {
        let mut state = self.queue.lock().unwrap();
        loop {
            if self.stopped() {
                return None;
            }
            let Queue {
                local,
                cloud,
                extra,
                active,
                active_cloud,
                focus_path,
            } = &mut *state;
            // Leave at least one thread for local work. Once local work has
            // drained, allow a small number of additional cloud jobs.
            let allowance = if local.is_empty() {
                self.size.saturating_sub(1).clamp(1, 3)
            } else {
                1
            };
            let target = self.target();
            let job = if !cloud.is_empty()
                && *active_cloud < allowance
                && (target == ROOT || !local.iter().any(|job| job.key == target))
            {
                Self::pick(cloud, target, focus_path)
            } else {
                Self::pick(local, target, focus_path)
            };
            let job = job.or_else(|| if *active == 0 { extra.take() } else { None });
            if let Some(job) = job {
                self.queued.fetch_sub(1, Ordering::Relaxed);
                *active += 1;
                if job.slow {
                    *active_cloud += 1;
                }
                return Some(job);
            }
            if *active == 0 {
                return None;
            }
            state = self.wake.wait(state).unwrap();
        }
    }

    pub fn finish(&self, slow: bool) {
        let mut state = self.queue.lock().unwrap();
        state.active -= 1;
        if slow {
            state.active_cloud -= 1;
        }
        if state.active == 0 || slow {
            self.wake.notify_all();
        }
    }

    pub fn stopped(&self) -> bool {
        self.stopped.load(Ordering::Relaxed)
    }

    pub fn abort(&self) {
        let _guard = self.queue.lock().unwrap_or_else(|e| e.into_inner());
        self.stopped.store(true, Ordering::Relaxed);
        self.wake.notify_all();
    }
}

fn concurrency(cpus: usize, reduced_load: bool) -> usize {
    // Directory enumeration and openat contend for the same filesystem
    // once the pool is wide. Leave CPU time for the two database owners.
    let normal = (cpus / 2).clamp(1, 6);
    if reduced_load {
        normal.div_ceil(2)
    } else {
        normal
    }
}

// Each walker holds one descriptor per active level. Respect a constrained
// hard limit, adjusting only this disposable process's soft budget if allowed.
pub fn worker_count(reduced_load: bool) -> usize {
    let cpus = thread::available_parallelism().map_or(4, |v| v.get());
    let target = concurrency(cpus, reduced_load);
    let mut limit = libc::rlimit {
        rlim_cur: 0,
        rlim_max: 0,
    };
    if unsafe { libc::getrlimit(libc::RLIMIT_NOFILE, &mut limit) } != 0 {
        return 1;
    }
    let desired = ((target * 164 + 32) as u64).min(limit.rlim_max);
    if limit.rlim_cur < desired {
        let raised = libc::rlimit {
            rlim_cur: desired,
            rlim_max: limit.rlim_max,
        };
        if unsafe { libc::setrlimit(libc::RLIMIT_NOFILE, &raised) } == 0 {
            limit = raised;
        }
    }
    ((limit.rlim_cur.saturating_sub(32) / 164) as usize).clamp(1, target)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::rules::{Rules, Source};
    use crate::Root;

    fn job(key: i64, path: &str, slow: bool) -> Job {
        let scope = Rules {
            uid: 1,
            now: 0,
            pins: Default::default(),
            active: Default::default(),
        }
        .root(&Root {
            path: path.to_owned(),
            source: Source::StartupDisk,
            optional: false,
            categories: None,
        });
        Job {
            key,
            path: path.to_owned(),
            expected: (0, 0),
            scope,
            depth: 0,
            slow,
        }
    }

    #[test]
    fn worker_budget_leaves_room_for_the_host() {
        for (cpus, normal, reduced) in [
            (1, 1, 1),
            (4, 2, 1),
            (8, 4, 2),
            (12, 6, 3),
            (12, 6, 3),
            (20, 6, 3),
            (64, 6, 3),
        ] {
            assert_eq!(concurrency(cpus, false), normal);
            assert_eq!(concurrency(cpus, true), reduced);
        }
    }

    #[test]
    fn bounded_reservations_do_not_consume_or_reuse_regions() {
        let pool = Pool::new(job(ROOT, "/", false), false, 2);
        assert_eq!(pool.take().unwrap().key, ROOT);
        for i in 1..=MAX_WAITING {
            if i > 6 {
                assert_eq!(pool.reserve(false), None);
            }
            assert_eq!(pool.reserve(i > 6), Some(i as i64 * STRIDE + 1));
        }
        assert_eq!(pool.reserve(true), None);
        assert_eq!(pool.waiting(), MAX_WAITING);
        pool.abort();
        assert!(pool.take().is_none());
    }

    #[test]
    fn large_roots_start_early_and_focus_still_wins() {
        let pool = Pool::new(job(ROOT, "/", false), false, 4);
        pool.take().unwrap();
        for path in ["/Small", "/Users", "/Other", "/Users/me/Library/Developer"] {
            let mut entry = job(pool.reserve(true).unwrap(), path, false);
            entry.depth = path.matches('/').count();
            pool.push(entry, false);
        }
        pool.finish(false);
        pool.focus.store(STRIDE + 1, Ordering::Relaxed);
        assert_eq!(pool.take().unwrap().path, "/Small");
        pool.focus.store(ROOT, Ordering::Relaxed);
        assert_eq!(pool.take().unwrap().path, "/Users/me/Library/Developer");
        assert_eq!(pool.take().unwrap().path, "/Users");
        assert_eq!(pool.take().unwrap().path, "/Other");
    }

    #[test]
    fn focused_descendants_do_not_match_another_directory_prefix() {
        let mut items = VecDeque::from([
            job(2, "/Users-elsewhere", false),
            job(3, "/Users/One", false),
            job(4, "/Users/Two", false),
        ]);
        assert_eq!(Pool::pick(&mut items, 7, "/Users").unwrap().key, 3);
        assert_eq!(Pool::pick(&mut items, 4, "").unwrap().key, 4);
        assert_eq!(Pool::pick(&mut items, ROOT, "").unwrap().key, 2);
    }

    #[test]
    fn a_cloud_job_cannot_block_local_work_or_start_data_early() {
        let pool = Pool::new(job(ROOT, "/", false), false, 2);
        pool.take().unwrap();
        for path in ["/CloudStorage", "/OneDrive", "/Users"] {
            let id = pool.reserve(true).unwrap();
            pool.push(job(id, path, path != "/Users"), false);
        }
        pool.push(
            job(pool.reserve_extra().unwrap(), "/System/Volumes/Data", false),
            true,
        );
        pool.finish(false);
        assert!(pool.take().unwrap().slow);
        assert_eq!(pool.take().unwrap().path, "/Users");
        pool.finish(false);
        pool.finish(true);
        assert_eq!(pool.take().unwrap().path, "/OneDrive");
        pool.finish(true);
        assert_eq!(pool.take().unwrap().path, "/System/Volumes/Data");
        pool.finish(false);
        assert!(pool.take().is_none());
    }
}
