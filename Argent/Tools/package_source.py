"""Archive only versionable source, the Xcode project, and verification records."""

import argparse
import os
import tempfile
import zipfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
roots = ("Sources", "App", "Tools", "Docs", "Tests", "Examples", "Argent.xcodeproj")
ignore = {
    ".DS_Store",
    ".build",
    "build",
    "DerivedData",
    "__pycache__",
    ".ruff_cache",
    "xcuserdata",
    ".swiftpm",
    ".git",
    ".env",
}
files = [".gitignore", ".swift-format", ".clang-format", "Package.swift", "README.md", "project.yml"]
for directory in roots:
    for item in (root / directory).rglob("*"):
        relative = item.relative_to(root)
        if set(relative.parts) & ignore or not item.is_file() or item.suffix in {".pyc", ".xcuserstate"}:
            continue
        if item.is_symlink():
            raise ValueError(f"Unexpected link {relative}")
        if item.suffix.lower() in {
            ".jpg",
            ".jpeg",
            ".heic",
            ".tif",
            ".mov",
            ".mp4",
            ".exr",
            ".pth",
            ".safetensors",
            ".mobileprovision",
            ".p12",
            ".key",
        }:
            raise ValueError(f"Unexpected media or private file {relative}")
        if item.suffix.lower() == ".png" and "AppIcon.appiconset" not in relative.parts:
            raise ValueError(f"Unexpected picture {relative}")
        files.append(str(relative))


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("archive", type=Path)
    args = ap.parse_args()
    if args.archive.suffix != ".zip":
        raise ValueError("Supply a .zip path")
    args.archive.parent.mkdir(exist_ok=True, parents=True)
    with tempfile.TemporaryDirectory(dir=args.archive.parent) as temp:
        target = Path(temp) / "source.zip"
        with zipfile.ZipFile(target, "x", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as archive:
            for name in sorted(files):
                archive.write(root / name, "Argent/" + name)
        with zipfile.ZipFile(target) as archive:
            bad = archive.testzip()
            if bad:
                raise ValueError("CRC mismatch in " + bad)
            print(f"{len(archive.namelist())} files")
        os.replace(target, args.archive)


if __name__ == "__main__":
    main()
