#!/usr/bin/env python3
"""Measure a packaged worker against files generated inside a private temporary directory."""
import argparse
import json
import os
from pathlib import Path
import resource
import sqlite3
import statistics
import subprocess
import tempfile
import time


def execute(tool, root, database, check_cancel=False, startup=False):
    request = dict(database=str(database), active=[], pins=[], roots=[
        dict(path=str(root), source="startupDisk" if startup else "analysis", optional=False)
    ])
    if startup:
        request["home"] = str(root / "Users" / "Tester")
        request.update(interactive=True, profile=not check_cancel)
    t0 = time.perf_counter()
    first = last = None
    branch, entered, returned = None, None, None
    times = {}
    before = resource.getrusage(resource.RUSAGE_CHILDREN)
    with subprocess.Popen([str(tool)], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE if startup else None, text=True) as child:
        child.stdin.write(json.dumps(request) + "\n")
        child.stdin.flush()
        if not startup:
            child.stdin.close()

        def navigate(key):
            try:
                child.stdin.write(f"{key}\n")
                child.stdin.flush()
            except BrokenPipeError:
                # Very small fixtures can finish before a reply is requested.
                pass

        for line in child.stdout:
            pulse = json.loads(line)
            now = time.perf_counter()
            if first is None and pulse["totals"]["files"] > 0:
                first = now - t0
                if check_cancel:
                    t1 = time.perf_counter()
                    child.terminate()
                    assert child.wait(timeout=3) < 0, "worker exited before cancellation"
                    return time.perf_counter() - t1
            frame = pulse.get("live")
            if startup and not check_cancel and frame and frame["items"] and not pulse["indexing"]:
                assert len(frame["items"]) <= 100 and len(frame["largest"]) <= 50
                if branch is None and frame["id"] == 1:
                    branch = next((row["id"] for row in frame["items"] if row["name"] == "Users"), None)
                    if branch:
                        times["root_visible_ms"] = round(1000 * (now - t0), 2)
                        entered = now
                        navigate(branch)
                elif entered and not returned and frame["id"] == branch:
                    assert frame["path"] == str(root / "Users")
                    times["enter_ms"] = round(1000 * (now - entered), 2)
                    returned = now
                    navigate(1)
                elif returned and frame["id"] == 1 and "back_ms" not in times:
                    times["back_ms"] = round(1000 * (now - returned), 2)
            if pulse.get("spaceReady") and "space_ready_ms" not in times:
                times["space_ready_ms"] = round(1000 * (now - t0), 2)
            if pulse["completed"]:
                last = pulse
        assert child.wait(timeout=5) == 0 and last
        if startup:
            times.update(json.loads(child.stderr.read()))
    elapsed = time.perf_counter() - t0
    after = resource.getrusage(resource.RUSAGE_CHILDREN)
    times["cpu_seconds"] = round(after.ru_utime + after.ru_stime - before.ru_utime - before.ru_stime, 3)
    return first, elapsed, last, times


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--worker", type=Path, default=Path("Engine/target/release/cleanup-scan"))
    parser.add_argument("--files", type=int, default=100_000)
    parser.add_argument("--runs", type=int, default=3)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--ui", type=Path, help="Also exercise the isolated SwiftUI load-test host")
    modes.add_argument("--startup", action="store_true", help="Run the startup disk walker on a synthetic volume only")
    args = parser.parse_args()
    assert args.worker.is_file() and args.files >= 10_000 and 1 <= args.runs <= 10
    with tempfile.TemporaryDirectory(prefix="CleanupViewBench-") as tmp:
        folder = Path(tmp).resolve()
        root = folder / ("Startup" if args.startup else "Files")
        content = root / "Users" / "Tester" / "Documents" if args.startup else root
        content.mkdir(parents=True)
        if args.startup:
            for ignored in ["Volumes/External", "System/Volumes/Data/Users/Tester/Documents"]:
                duplicate = root / ignored
                duplicate.mkdir(parents=True)
                (duplicate / "should-not-count").write_bytes(b"outside the scan")
        payload = b"t" * 4096
        for i in range(args.files):
            if i % 100 == 0:
                directory = content / f"Folder-{i//100}"
                directory.mkdir()
            (directory / f"File-{i}.log").write_bytes(payload)

        firsts, completions, sizes, profiles = [], [], [], []
        for n in range(args.runs):
            database = folder / f"bench-{n}.db"
            first, elapsed, pulse, metrics = execute(args.worker.resolve(), root, database, startup=args.startup)
            profiles.append(metrics)
            assert pulse["totals"]["files"] == args.files
            assert pulse["totals"]["logical"] == args.files * 4096 and pulse["failures"] == 0
            firsts.append(first)
            completions.append(elapsed)
            sizes.append(database.stat().st_size)
            db = sqlite3.connect(f"file:{database}?mode=ro", uri=True)
            if not args.startup:
                assert db.execute("SELECT files FROM nodes WHERE parent=0").fetchone()[0] == args.files
            else:
                space = database.with_suffix(".space.sqlite")
                sizes[-1] += space.stat().st_size
                with sqlite3.connect(f"file:{space}?mode=ro", uri=True) as summary:
                    assert summary.execute("SELECT files FROM folders WHERE parent=0").fetchone()[0] == args.files
                summary.close()
                assert pulse["spaceReady"] and not pulse["detailUnavailable"]
                assert db.execute("SELECT count(*) FROM nodes WHERE policy>0").fetchone()[0] == args.files
                assert db.execute("SELECT count(*) FROM nodes WHERE picked=1").fetchone()[0] == 0
                assert db.execute("""SELECT count(*) FROM nodes WHERE policy>0 AND
                    (dev IS NULL OR inode IS NULL OR changed IS NULL OR nanos IS NULL)""").fetchone()[0] == 0
                assert db.execute("SELECT count(*) FROM nodes WHERE folder=0 AND last!=id").fetchone()[0] == 0
                assert pulse["omitted"] == 3
            db.close()
        cancel = execute(args.worker.resolve(), root, folder / "cancel.db", check_cancel=True, startup=args.startup)
        report = dict(mode="synthetic startup disk" if args.startup else "folder", files=args.files, logical_bytes=args.files*4096, directories=pulse["directories"],
                      runs=args.runs, first_progress_ms=round(1000*statistics.median(firsts),2),
                      median_seconds=round(statistics.median(completions),3),
                      all_seconds=[round(v,3) for v in completions],
                      max_rss_bytes=resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss,
                      index_bytes=max(sizes), cancel_ms=round(cancel*1000,2), profiles=profiles)
        print(json.dumps(report,indent=2), flush=True)
        if args.ui:
            subprocess.run([str(args.ui.resolve()), str(root), str(args.files)], check=True, timeout=120)


if __name__ == "__main__":
    main()
