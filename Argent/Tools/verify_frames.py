"""Verify the PNG sequence before encoding, optionally measuring every frame.

The structural check uses only Python's standard library. For a pixel audit,
install NumPy and Pillow. An isolated-line candidate may be a real highlight.
"""

import argparse
import csv
import json
import struct
from pathlib import Path


def structure(folder, last=None):
    spec = json.loads((folder / "Argent.json").read_text())
    ends = []
    for frames in spec["frames"]:
        ends.append((ends[-1] if ends else 0) + frames)
    size = (spec["width"], spec["height"])
    count = ends[-1] if last is None else min(last + 1, ends[-1])
    paths = []
    for i in range(count):
        path = folder / f"frame-{i:04}.png"
        with path.open("rb") as image:
            header = image.read(24)
            image.seek(-12, 2)
            end = image.read(12)
        if header[:8] != b"\x89PNG\r\n\x1a\n" or end != b"\0\0\0\0IEND\xaeB\x60\x82":
            raise ValueError(f"Incomplete {path}")
        if struct.unpack(">II", header[16:24]) != size:
            raise ValueError(f"Dimensions changed at {path}")
        paths.append(path)
    if last is None and len(list(folder.glob("frame-*.png"))) != count:
        raise ValueError("Unexpected frame files")
    return paths, ends, spec


def metrics(paths, ends, output):
    import numpy as np
    from PIL import Image

    previous = None
    old_mean = 0.0
    with output.open("w", newline="") as file:
        writer = csv.writer(file, lineterminator="\n")
        writer.writerow(["frame", "take", "mean", "sd", "clipped", "luma_delta", "mae", "line_candidates"])
        for i, path in enumerate(paths):
            with Image.open(path) as image:
                rgb = np.asarray(image)[:, :, :3]
            h, w, _ = rgb.shape
            if previous is not None and i not in ends and np.array_equal(rgb, previous):
                raise ValueError(f"Duplicated frame {path}")
            take = 1 + sum(i >= b for b in ends)
            # Only screen for a whole SIMD group dropping a channel on a
            # single row. Edges at genuine horizontal details are checked by eye.
            candidates = 0
            for y in range(1, h - 1, 192):
                strip = rgb[y - 1 : min(h, y + 193), : w // 32 * 32, :].astype(np.int16)
                a, b = strip[:-2] - strip[1:-1], strip[2:] - strip[1:-1]
                e = np.maximum(np.minimum(a, b), np.minimum(-a, -b))
                lanes = e.reshape(len(e), w // 32, 32, 3)
                candidates += np.count_nonzero((lanes > 22).sum(axis=2).max(axis=2) >= 25)
            subset = rgb[::3, ::3].astype(np.float32)
            luma = subset @ np.array([0.2126, 0.7152, 0.0722], np.float32)
            delta = mae = ""
            if previous is not None and i not in ends:
                mae = round(float(np.abs(subset - previous[::3, ::3]).mean()), 5)
                delta = round(float(luma.mean() - old_mean), 5)
            old_mean = luma.mean()
            if np.std(luma) < 0.01:
                raise ValueError(f"Empty image {path}")
            writer.writerow(
                [
                    i,
                    take,
                    round(float(old_mean), 6),
                    round(float(luma.std()), 6),
                    round(float((luma >= 254).mean()), 8),
                    delta,
                    mae,
                    candidates,
                ]
            )
            if candidates:
                print("Inspect", path.name, candidates, "groups", flush=True)
            previous = rgb
            if (i + 1) % 24 == 0:
                file.flush()
                print("Decoded", i + 1, flush=True)


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("folder", type=Path)
    p.add_argument("--last", type=int)
    p.add_argument("--metrics", type=Path)
    args = p.parse_args()
    paths, ends, spec = structure(args.folder, args.last)
    if args.metrics:
        metrics(paths, ends, args.metrics)
    print(len(paths), spec["width"], spec["height"], spec["fps"])


if __name__ == "__main__":
    main()
