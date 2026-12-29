"""Rendering QA. No photographs are written or used by the renderer."""

import argparse
import csv
import random
from pathlib import Path

import numpy as np
from photo_observer import PROMPTS, summarize
from PIL import Image, ImageOps


def statistics(file):
    with Image.open(file) as im:
        rgb = np.asarray(ImageOps.exif_transpose(im).convert("RGB"), np.float32) / 255
    # Shape-independent fractions and quantiles. Measure the whole frame.
    luma = rgb @ np.array([0.2126, 0.7152, 0.0722], np.float32)
    chroma = rgb.max(axis=2) - rgb.min(axis=2)
    return [
        float(luma.mean()),
        float(np.quantile(luma, 0.05)),
        float(np.quantile(luma, 0.95)),
        float(chroma.mean()),
        float((luma > 0.95).mean()),
        float((luma < 0.06).mean()),
    ]


def study(rows, cgFolder, photoFolder, models, results):
    import torch
    from transformers import AutoModel, AutoProcessor

    torch.set_num_threads(4)

    def pair(r):
        return cgFolder / (r["render"] + ".png"), photoFolder / (r["id"] + ".jpg")

    files = [f for r in rows for f in pair(r)]
    random.Random(90264).shuffle(files)
    for net in ["clip", "siglip"]:
        model = AutoModel.from_pretrained(models / net, local_files_only=True, weights_only=True)
        proc = AutoProcessor.from_pretrained(models / net, local_files_only=True, use_fast=False)
        model.eval()
        output = []
        with torch.inference_mode():
            for fraction in [1, 0.66, 0.33]:
                scores = {}
                for start in range(0, len(files), 6):
                    group = files[start : start + 6]
                    views = []
                    for path in group:
                        with Image.open(path) as image:
                            # Use model inputs at different fields of view, without
                            # retaining or returning any processed picture.
                            pixels = ImageOps.exif_transpose(image).convert("RGB")
                            x, y = pixels.size
                            u, v = int(x * (1 - fraction) / 2), int(y * (1 - fraction) / 2)
                            views.append(pixels.crop((u, v, x - u, y - v)))
                    q = proc(
                        text=list(PROMPTS),
                        images=views,
                        return_tensors="pt",
                        padding="max_length",
                        truncation=True,
                    )
                    raw = model(**q).logits_per_image
                    margin = (raw[:, 0::2] - raw[:, 1::2]).mean(dim=1)
                    scores.update(zip(group, margin.tolist()))
                for subject in sorted({r["subject"] for r in rows}):
                    items = [
                        {"subject": subject, "photo": scores[pair(r)[1]], "cg": scores[pair(r)[0]]}
                        for r in rows
                        if r["subject"] == subject
                    ]
                    n = len(items)
                    successes = sum(item["photo"] > item["cg"] for item in items)
                    gap = np.median([i["photo"] - i["cg"] for i in items])
                    output.append([net, subject, fraction, n, successes, float(gap)])
                    summarize(f"{net}/{subject}/{fraction}", items)
        with (results / (net + "-detail.csv")).open("w", newline="") as f:
            w = csv.writer(f)
            w.writerow(["model", "subject", "widthFraction", "pairs", "correct", "medianLogitMargin"])
            w.writerows(output)


def main():
    p = argparse.ArgumentParser(description=__doc__)
    for name in ["table", "cg", "photo", "models", "output"]:
        p.add_argument(name, type=Path)
    args = p.parse_args()
    with args.table.open() as f:
        rows = list(csv.DictReader(f))
    args.output.mkdir(exist_ok=True, parents=True)
    with (args.output / "tone.csv").open("w", newline="") as out:
        writer = csv.writer(out)
        writer.writerow(
            [
                "subject",
                "kind",
                "n",
                "meanLuma",
                "p05",
                "p95",
                "rgbRange",
                "highlightFraction",
                "shadowFraction",
            ]
        )
        for subject in ["camera", "coffee"]:
            subset = [r for r in rows if r["subject"] == subject]
            for key, folder, ext in [("render", args.cg, ".png"), ("id", args.photo, ".jpg")]:
                items = [statistics(folder / (r[key] + ext)) for r in subset]
                writer.writerow(
                    [
                        subject,
                        "CG" if key == "render" else "photo",
                        len(items),
                        *np.round(np.median(items, axis=0), 5),
                    ]
                )
    study(rows, args.cg, args.photo, args.models, args.output)


if __name__ == "__main__":
    main()
