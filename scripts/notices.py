#!/usr/bin/env python3
"""Collect license texts from the exact dependencies resolved in Cargo.lock."""
import json
from pathlib import Path
import subprocess
import sys

root = Path(__file__).resolve().parents[1]
metadata = json.loads(subprocess.check_output(
    ["cargo", "metadata", "--format-version", "1", "--locked", "--offline"], cwd=root/"Engine"))
lines = ["CleanupView 0.1.0", (root/"LICENSE").read_text().strip(), "Third-party notices"]
for package in sorted(metadata["packages"], key=lambda p: p["name"]):
    if package["source"] is None:
        continue
    folder = Path(package["manifest_path"]).parent
    ident = f'{package["name"]} {package["version"]}'
    if "MIT" in package["license"]:
        license_file = folder / "LICENSE-MIT"
        if not license_file.exists():
            license_file = folder / "LICENSE"
    elif package["license"] == "Zlib":
        license_file = folder / "LICENSE"
    else:
        raise ValueError(f"Review license for {ident}")
    lines += [ident, license_file.read_text().strip()]
    if "Unicode-3.0" in package["license"]:
        lines.append((folder / "LICENSE-UNICODE").read_text().strip())

output = root/"App"/"Notices.txt"
result = "\n\n".join(lines) + "\n"
if "--check" in sys.argv:
    if output.read_text() != result:
        raise SystemExit("Regenerate third-party notices with scripts/notices.py")
else:
    output.write_text(result)
