"""Prepare private, local two-alternative trials, never a rendering input.

Both sides undergo the same display preparation. Use an output directory
outside any published site, source bundle or product gallery.
"""

import argparse
import csv
import hashlib
import io
import json
import os
import tempfile
import uuid
from pathlib import Path
from urllib.parse import urlsplit

from PIL import Image, ImageCms, ImageOps

HERE = Path(__file__).resolve().parent
DOCS = HERE.parent / "Docs" / "Study"


def read(path):
    with path.open() as f:
        return list(csv.DictReader(f))


def local_plate(src, folder):
    # Tag-free, identical encoding and aspect ratio remove filename, format,
    # margins, and resolution as direct cues in the displayed test.
    with Image.open(src) as data:
        im = ImageOps.exif_transpose(data)
        profile = im.info.get("icc_profile")
        if profile:
            im = ImageCms.profileToProfile(
                im,
                ImageCms.ImageCmsProfile(io.BytesIO(profile)),
                ImageCms.createProfile("sRGB"),
                outputMode="RGB",
            )
        else:
            im = im.convert("RGB")
        sample = ImageOps.fit(im, (672, 504), method=Image.Resampling.LANCZOS, centering=(0.5, 0.5))
        name = uuid.uuid4().hex + ".jpg"
        sample.save(folder / name, "JPEG", quality=94, subsampling=0, exif=b"", icc_profile=None)
        return "Plates/" + name


def prepare(source, captures, drops, root):
    plates = root / "Plates"
    plates.mkdir()
    rows = []
    for pairs, rendered in [(DOCS / "Pairs.csv", captures), (DOCS / "Rain/Pairs.csv", drops)]:
        for item in read(pairs):
            photo = source / (item["id"] + ".jpg")
            cg = rendered / (item["render"] + ".png")
            if hashlib.sha256(photo.read_bytes()).hexdigest() != item["sha256"]:
                raise ValueError("The reference has changed: " + item["id"])
            if urlsplit(item["page"]).hostname != "commons.wikimedia.org":
                raise ValueError("Check attribution link")
            if urlsplit(item["license_page"]).hostname != "creativecommons.org":
                raise ValueError("Check license link")
            entry = {
                k: item[k]
                for k in ("id", "author", "title", "page", "license", "license_page", "subject", "render")
            }
            entry["image"] = local_plate(photo, plates)
            entry["synthetic"] = local_plate(cg, plates)
            entry["renderSHA256"] = hashlib.sha256(cg.read_bytes()).hexdigest()
            rows.append(entry)
    if len({r["id"] for r in rows}) != 61 or len(rows) != 61:
        raise ValueError("Expected 61 distinct references")
    changes = "中央を4:3で切り出し、672 × 504画素のsRGB JPEGで評価用に保存しました。"
    with (root / "Credits.txt").open("w") as f:
        f.write("Wikimedia Commons\n" + changes + "\n")
        for r in rows:
            f.write(
                "\n"
                + "\n".join(r[k] for k in ("title", "author", "page", "license", "license_page"))
                + "\n"
            )
    payload = json.dumps(rows, ensure_ascii=False, separators=(",", ":")).replace("<", r"\u003c")
    text = (HERE / "Trial.html").read_text().replace("/*LOCAL_TRIAL*/", payload)
    (root / "Index.html").write_text(text)


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("photos", type=Path)
    ap.add_argument("camera_coffee", type=Path)
    ap.add_argument("rain", type=Path)
    ap.add_argument("output", type=Path)
    args = ap.parse_args()
    if args.output.exists():
        raise FileExistsError("Choose a fresh private folder.")
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=args.output.parent) as temp:
        folder = Path(temp) / "Private"
        folder.mkdir(mode=0o700)
        prepare(args.photos, args.camera_coffee, args.rain, folder)
        os.rename(folder, args.output)
    print(args.output / "Index.html")


if __name__ == "__main__":
    main()
