#!/usr/bin/env python3
"""Create a source distribution from an explicit list of public inputs."""
from pathlib import Path
import zipfile

root = Path(__file__).resolve().parents[1]
files = {root / p for p in [
    "README.md", "LICENSE", ".gitignore", "Package.swift", "App/Notices.txt",
    "Engine/Cargo.toml", "Engine/Cargo.lock", "CleanupView.xcodeproj/project.pbxproj",
    "CleanupView.xcodeproj/xcshareddata/xcschemes/CleanupView.xcscheme",
]}
for pattern in ("App/*.swift", "Sources/CleanupKit/*.swift", "Engine/src/*.rs",
                "Tests/CleanupKitTests/*.swift", "Tests/Smoke/*.swift",
                "scripts/*.py", "scripts/*.sh", "Docs/*.md"):
    files.update(root.glob(pattern))

archive = root / "dist" / "CleanupView-0.1.0-source.zip"
archive.parent.mkdir(exist_ok=True)
for path in files:
    if not path.is_file() or path.resolve() != path:
        raise ValueError("Missing file or symlink: " + str(path))
    if str(Path.home()).encode() in path.read_bytes():
        raise ValueError("Found a local home path: " + str(path))

with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED) as output:
    for path in sorted(files):
        output.write(path, Path("CleanupView-0.1.0") / path.relative_to(root))
with zipfile.ZipFile(archive) as z:
    assert len(z.namelist()) == len(files) and z.testzip() is None
print(archive, len(files), "files")
