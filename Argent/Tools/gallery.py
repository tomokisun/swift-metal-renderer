"""Build an offline review page. Optionally bundle compact viewing copies."""

import argparse
import csv
import json
import os
import shutil
import subprocess
import tempfile
import zipfile
from pathlib import Path

TOOLS = Path(__file__).resolve().parent
PACKAGE = TOOLS.parent


def size(p):
    n = p.stat().st_size
    if n < 100_000:
        return f"{n / 1000:.1f} KB"
    if n < 1e9:
        return f"{n / 1_000_000:.1f} MB"
    return f"{n / 1e9:.2f} GB"


def thumbnail(source, target, width):
    if target.exists() and target.stat().st_mtime >= source.stat().st_mtime:
        return
    with tempfile.TemporaryDirectory(dir=target.parent) as temp:
        dst = Path(temp) / "preview.jpg"
        subprocess.run(
            [
                "ffmpeg",
                "-nostdin",
                "-hide_banner",
                "-v",
                "error",
                "-xerror",
                "-i",
                str(source),
                "-frames:v",
                "1",
                "-vf",
                f"scale={width}:-2:flags=lanczos,format=yuvj444p",
                "-q:v",
                "2",
                str(dst),
            ],
            check=True,
        )
        os.replace(dst, target)


def pictures(base, media, available, show_iphone):
    shots = json.loads((TOOLS / "Portfolio.json").read_text())
    records = PACKAGE / "Docs/Metrics"
    key = "studio-" if (records / "studio-stills.csv").is_file() else ""
    with (records / (key + "motion.csv")).open() as f:
        motion = {r["shot"]: r for r in csv.DictReader(f)}
    with (records / (key + "stills.csv")).open() as f:
        stills = {r["shot"]: r for r in csv.DictReader(f)}
    for row in shots:
        name, shot = row["name"], row["subject"]
        png = base / "Gallery" / (name + ".png")
        exr = png.with_suffix(".exr")
        ios = base / "iPhone" / (shot + ".png")
        if available and not (png.is_file() and exr.is_file() and (not show_iphone or ios.is_file())):
            continue
        for kind, dim in (("thumb", 320), ("screen", 1920)):
            thumbnail(png, media / (name + "-" + kind + ".jpg"), dim)
        opts = dict(zip(row["args"][::2], row["args"][1::2]))
        yield {
            "id": name,
            "title": row["title"],
            "subject": shot,
            "w": row["width"],
            "h": row["height"],
            "budget": row["spp"],
            "focal": opts["--focal"],
            "focus": opts["--focus"],
            "stop": opts["--stop"],
            "process": opts["--process"],
            "objective": opts.get("--objective", "thin"),
            "pilot": int(opts.get("--pilot", "0")),
            "fps": motion[shot]["presented_fps"],
            "seconds": round(float(stills[shot]["total_ms"]) / 1000, 2),
            "png": size(png),
            "exr": size(exr),
            "ios": size(ios) if show_iphone else None,
            "screen": size(media / f"{name}-screen.jpg"),
        }


def movies(base, media, available):
    for name, title, poster, n, note in [
        ("Argent", "朝の支度", "Morning", 624, "卓上の光と素材をたどる8カット。"),
        ("Night", "夜の窓", "Night", 120, "6枚構成の撮影レンズで、ピントを前玉からボディへ送ります。"),
        (
            "Rain",
            "雨の窓",
            "RainWindow",
            96,
            "車と雨粒が動く4秒間。1フレームを11時点に分け、合計528サンプルを積算しました。",
        ),
    ]:
        files = []
        for suffix, label in [
            ("-4K.mp4", "4K MP4"),
            ("-4444.mov", "ProRes 4444"),
            ("-1080p.mp4", "1080p MP4"),
        ]:
            filename = base / (name + suffix)
            if filename.is_file():
                files.append({"file": filename.name, "label": label, "size": size(filename)})
            elif not available and not suffix.startswith("-1080"):
                raise FileNotFoundError(filename)
        picture = "Glass-" + poster + ".jpg" if name == "Rain" else poster + "-screen.jpg"
        if files and (media / picture).is_file():
            yield {"title": title, "blurb": note, "poster": "Views/" + picture, "count": n, "files": files}
        elif files and not available:
            raise FileNotFoundError(media / picture)


def plates(base, media, show_phone):
    recipes = json.loads((TOOLS / "Glass.json").read_text()) + json.loads((TOOLS / "Rain.json").read_text())
    for row in recipes:
        name = row["name"]
        png = base / "Light" / (name + ".png")
        exr = png.with_suffix(".exr")
        if not (png.is_file() and exr.is_file()):
            continue
        screen = media / f"Glass-{name}.jpg"
        thumbnail(png, screen, 1920)
        shot = row["subject"]
        device = base / "iPhone" / (shot + ".png")
        present = show_phone and name not in ("DryWindow", "Neutral") and device.is_file()
        yield (
            name,
            {
                "id": name,
                "title": row["title"],
                "png": size(png),
                "exr": size(exr),
                "screen": size(screen),
                "subject": shot,
                "ios": size(device) if present else None,
            },
        )


def calibrations(base):
    directory = base / "Bench"
    if not (directory / "CCD.csv").is_file() or not (directory / "Regions.csv").is_file():
        return
    with (directory / "CCD.csv").open() as fp:
        rows = list(csv.DictReader(fp))
    for name, description in [("Matte", "白い拡散面"), ("Mirror", "鏡面"), ("Paint", "鏡面と塗料の光沢")]:
        scores = [float(r["relativeL2"]) for r in rows if r["block"] == name.lower()]
        if len(scores) == 7 and (directory / (name + ".png")).is_file():
            yield {
                "id": name,
                "title": description,
                "l2": f"{min(scores) * 100:.1f}〜{max(scores) * 100:.1f}%",
            }


def html(data):
    template = (TOOLS / "Review.html").read_text()
    payload = json.dumps(data, ensure_ascii=False, separators=(",", ":"))
    return template.replace("/*ARGENT_DATA*/", payload.replace("</", r"<\/"))


def compact(base, data, archive):
    members = {"Views/Aperture.png"}
    for item in data["stills"]:
        members.update({"Views/" + item["id"] + suffix + ".jpg" for suffix in ["-screen", "-thumb"]})
        if item["ios"]:
            members.add("iPhone/" + item["subject"] + ".png")
    for name in data["lights"]:
        members.add("Views/Glass-" + name + ".jpg")
        item = data["lights"][name]
        if item["ios"]:
            members.add("iPhone/" + item["subject"] + ".png")
    for image in data["bench"]:
        members.update({"Bench/" + image["id"] + ".png", "Bench/CCD.csv", "Bench/Regions.csv"})
    for p in data["packages"]:
        members.add(p["file"])
    films = []
    for m in data["movies"]:
        clips = [c for c in m["files"] if c["file"].endswith("-1080p.mp4")]
        if not clips:
            raise FileNotFoundError(f"Create a 1080p copy for {m['title']} before archiving.")
        members.add(clips[0]["file"])
        films.append(dict(m, files=clips))
    portable = dict(data, compact=True, movies=films)
    archive.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=archive.parent) as temp:
        target = Path(temp) / "browse.zip"
        with zipfile.ZipFile(target, "x", compression=zipfile.ZIP_STORED) as out:
            out.writestr("Argent/Index.html", html(portable), compress_type=zipfile.ZIP_DEFLATED)
            for filename in sorted(members):
                out.write(base / filename, "Argent/" + filename)
        with zipfile.ZipFile(target) as out:
            bad = out.testzip()
            if bad:
                raise ValueError(bad)
        os.replace(target, archive)


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("folder", type=Path)
    p.add_argument("--mac-only", action="store_true", help="Omit the optional iPhone comparison")
    p.add_argument("--available", action="store_true", help="Show only material already rendered")
    p.add_argument(
        "--compact", type=Path, help="Also build a viewer ZIP with 1080p films and screen-sized JPEGs"
    )
    args = p.parse_args()
    base = args.folder.resolve()
    media = base / "Views"
    media.mkdir(parents=True, exist_ok=True)
    gallery = list(pictures(base, media, args.available, not args.mac_only))
    if not gallery:
        raise SystemExit("No complete images available")
    shutil.copyfile(PACKAGE / "App/Assets.xcassets/AppIcon.appiconset/Icon-128.png", media / "Aperture.png")
    packages = []
    for name, label in [
        ("Argent-Studio-macOS.zip", "Mac アプリ"),
        ("Argent-Source.zip", "Swift ソース一式"),
        ("Argent-Captures.zip", "撮影時のソース"),
    ]:
        if (base / name).is_file():
            packages.append({"file": name, "label": label, "size": size(base / name)})
    lights = dict(plates(base, media, not args.mac_only))
    data = {
        "stills": gallery,
        "movies": list(movies(base, media, args.available)),
        "lights": lights,
        "bench": list(calibrations(base)),
        "packages": packages,
        "compact": False,
    }
    path = base / "Index.html"
    with tempfile.TemporaryDirectory(dir=base) as temp:
        tmp = Path(temp) / "Index.html"
        tmp.write_text(html(data))
        os.replace(tmp, path)
    if args.compact:
        if args.compact.suffix.lower() != ".zip" or args.compact.name in {p["file"] for p in packages}:
            raise ValueError("Use a dedicated .zip path.")
        compact(base, data, args.compact)
    print(
        f"{len(gallery)} image sets, {len(data['movies'])} movies, "
        f"{len(data['lights'])} optical plates, {len(data['bench'])} calibration plates"
    )


if __name__ == "__main__":
    main()
