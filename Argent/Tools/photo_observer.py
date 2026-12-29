"""Offline, two-alternative photo-recognition check.

Use separate reference and render folders. The image encoders receive RGB pixels
with EXIF orientation respected. No filename, credit, class, or metadata enters
inference. No model output is ever used to generate or retouch a frame.
"""

import argparse
import csv
import hashlib
import math
import random
from pathlib import Path

PROMPTS = (
    "a real photograph of a physical object",
    "a computer generated 3D rendering of an object",
    "a photo taken with a camera in the real world",
    "a digitally rendered image of a virtual scene",
    "a photograph of an actual still life",
    "a synthetic 3D illustration of a still life",
)


def responses(weights, files):
    import torch
    from PIL import Image, ImageOps
    from transformers import AutoModel, AutoProcessor

    model = AutoModel.from_pretrained(weights, local_files_only=True, weights_only=True)
    processor = AutoProcessor.from_pretrained(weights, local_files_only=True, use_fast=False)
    model.eval()
    scores = {}
    with torch.inference_mode():
        for start in range(0, len(files), 8):
            paths = files[start : start + 8]
            pixels = []
            for path in paths:
                with Image.open(path) as image:
                    pixels.append(ImageOps.exif_transpose(image).convert("RGB"))
            inputs = processor(
                text=list(PROMPTS),
                images=pixels,
                return_tensors="pt",
                padding="max_length",
                truncation=True,
            )
            logits = model(**inputs).logits_per_image.float()
            margin = (logits[:, 0::2] - logits[:, 1::2]).mean(dim=1)
            scores.update(zip(paths, margin.tolist()))
    return scores


def interval(k, n):
    # Descriptive Wilson intervals for the paired decisions. No iid-population claim.
    z = 1.95996
    p = k / n
    m = 1 + z * z / n
    a = p + z * z / (2 * n)
    d = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n))
    return (a - d) / m, (a + d) / m


def summarize(kind, rows):
    n = len(rows)
    higher = sum(row["photo"] > row["cg"] for row in rows)
    ties = sum(row["photo"] == row["cg"] for row in rows)
    lo, hi = interval(higher, n)
    # Compare all scores within a subject, never a camera to a cup.
    same = [(l["photo"], r["cg"]) for l in rows for r in rows if l["subject"] == r["subject"]]
    rank = sum((x > y) + 0.5 * (x == y) for x, y in same) / len(same)
    print(
        f"{kind}: {higher}/{n} actual photos ranked higher; ties={ties}; "
        f"Wilson interval {lo:.3f}–{hi:.3f}; within-class AUC {rank:.4f}"
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("pair_table", type=Path)
    parser.add_argument("renders", type=Path)
    parser.add_argument("photos", type=Path)
    parser.add_argument("weights", type=Path, help="Local checkpoint folder with clip/ and siglip/")
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    import torch

    torch.set_num_threads(4)
    with args.pair_table.open() as f:
        pairs = list(csv.DictReader(f))
    if not pairs:
        raise ValueError("Empty table")
    inputs = []
    for row in pairs:
        photo = args.photos / (row["id"] + ".jpg")
        if hashlib.sha256(photo.read_bytes()).hexdigest() != row["sha256"]:
            raise ValueError(f"Changed image {photo.name}")
        inputs.extend([args.renders / (row["render"] + ".png"), photo])
    if len(set(inputs)) != len(inputs):
        raise ValueError("Duplicate file")
    random.Random(40572).shuffle(inputs)
    args.output.mkdir(exist_ok=True, parents=True)
    for network in ["clip", "siglip"]:
        result = responses(args.weights / network, inputs)
        lines = []
        for row in pairs:
            real = result[args.photos / (row["id"] + ".jpg")]
            cg = result[args.renders / (row["render"] + ".png")]
            lines.append(
                {
                    "subject": row["subject"],
                    "render": row["render"],
                    "id": row["id"],
                    "photo": real,
                    "cg": cg,
                }
            )
        for group in sorted({p["subject"] for p in pairs}):
            summarize(network + "/" + group, [line for line in lines if line["subject"] == group])
        summarize(network + "/all", lines)
        with (args.output / (network + ".csv")).open("w", newline="") as f:
            writer = csv.DictWriter(f, fieldnames=lines[0].keys())
            writer.writeheader()
            writer.writerows(lines)


if __name__ == "__main__":
    main()
