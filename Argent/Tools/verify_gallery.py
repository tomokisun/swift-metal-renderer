"""Validate original photographs and their half-float companions without retouching."""

import argparse
import csv
import hashlib
import json
import struct
import subprocess
from pathlib import Path

import numpy as np
from PIL import Image


def sha(path):
    with path.open("rb") as file:
        return hashlib.file_digest(file, "sha256").hexdigest()


def verify(path, w, h):
    cmd = [
        "ffprobe",
        "-hide_banner",
        "-v",
        "error",
        "-show_entries",
        "stream=width,height,pix_fmt,color_transfer",
        "-of",
        "json",
        str(path),
    ]
    (fields,) = json.loads(subprocess.check_output(cmd))["streams"]
    if (fields["width"], fields["height"]) != (w, h):
        raise ValueError(f"Dimensions do not match: {path.name}")
    subprocess.run(
        ["ffmpeg", "-nostdin", "-v", "error", "-xerror", "-i", str(path), "-f", "null", "-"], check=True
    )
    return fields


def raw_range(path, w, h):
    with path.open("rb") as stream:
        magic, version = struct.unpack("<II", stream.read(8))
        if magic != 20_000_630 or version != 2:
            raise ValueError("Not a single-part scanline EXR")

        def read_name():
            out = bytearray()
            while True:
                b = stream.read(1)
                if not b:
                    raise EOFError()
                if b == b"\x00":
                    return out.decode("ascii")
                out += b

        while field := read_name():
            read_name()
            (count,) = struct.unpack("<I", stream.read(4))
            value = stream.read(count)
            if field == "compression" and value != bytes([0]):
                raise ValueError("Expected raw scanlines")
            if field == "channels":
                for k, band in enumerate([b"B\0", b"G\0", b"R\0"]):
                    if struct.unpack_from("<2sI", value, 18 * k) != (band, 1):
                        raise ValueError("Expected BGR HALF")
        offsets = struct.unpack(f"<{h}Q", stream.read(8 * h))
        peak = minimum = None
        for row, target in enumerate(offsets):
            if stream.tell() != target:
                raise ValueError("Missing scanline")
            y, size = struct.unpack("<II", stream.read(8))
            if y != row or size != w * 6:
                raise ValueError("Stale scanline")
            f = np.frombuffer(stream.read(size), "<f2", count=w * 3).astype(np.float32)
            if not np.isfinite(f).all():
                raise ValueError("Non-finite radiance")
            peak = f.max() if peak is None else max(peak, f.max())
            minimum = f.min() if minimum is None else min(minimum, f.min())
        if minimum < 0 or peak < 0.1 or stream.read(1):
            raise ValueError("Unexpected exposure data")
        return float(minimum), float(peak)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("--existing", action="store_true")
    parser.add_argument("--table", type=Path)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--glass", action="store_true")
    modes.add_argument("--rain", action="store_true")
    args = parser.parse_args()
    shots = json.loads(
        Path(__file__)
        .with_name("Rain.json" if args.rain else "Glass.json" if args.glass else "Portfolio.json")
        .read_text()
    )
    rows = []
    for shot in shots:
        name = shot["name"]
        png = args.directory / (name + ".png")
        exr = args.directory / (name + ".exr")
        if args.existing and not png.exists() and not exr.exists():
            continue
        w, h = shot["width"], shot["height"]
        photo = verify(png, w, h)
        raw = verify(exr, w, h)
        if photo["color_transfer"] != "iec61966-2-1" or raw["color_transfer"] != "linear":
            raise ValueError(f"Incorrect transfer {name}")
        with Image.open(png) as im:
            if im.mode == "RGBA" and im.getextrema()[3] != (255, 255):
                raise ValueError(f"Unexpected transparency {name}")
        lo, hi = raw_range(exr, w, h)
        rows.append(
            [name, w, h, shot["spp"], lo, hi, png.stat().st_size, exr.stat().st_size, sha(png), sha(exr)]
        )
        print(f"Verified {name} | {w} x {h} | linear peak {hi:.4f}", flush=True)
    if not rows:
        raise ValueError("No photographs")
    if args.table:
        with args.table.open("w", newline="") as out:
            writer = csv.writer(out, lineterminator="\n")
            writer.writerow(
                [
                    "image",
                    "width",
                    "height",
                    "sppBudget",
                    "min",
                    "max",
                    "pngBytes",
                    "exrBytes",
                    "pngSha256",
                    "exrSha256",
                ]
            )
            writer.writerows(rows)


if __name__ == "__main__":
    main()
