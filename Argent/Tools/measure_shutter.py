"""Read three developments of a single exposure and an independent high-sample comparison."""

import argparse
import csv
import json
from pathlib import Path

import numpy as np
from PIL import Image


def photo(path):
    with Image.open(path) as file:
        return np.asarray(file.convert("RGB"), dtype=np.float64)


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("trial", type=Path)
    p.add_argument("reference", type=Path)
    p.add_argument("table", type=Path)
    p.add_argument("--frame", type=int, default=35)
    opts = p.parse_args()
    a, b = (
        json.loads((directory / "Argent.json").read_text()) for directory in [opts.trial, opts.reference]
    )
    n, m = (config.pop("paths")[0] for config in (a, b))
    if a.pop("pathSeed") == b.pop("pathSeed") or n >= m or a != b:
        raise ValueError("Expected independent path sets of the same scene and a larger reference budget")
    name = f"frame-{opts.frame:04}.png"
    ref = photo(opts.reference / ("raw-" + name))
    # Flag the upper quintile of local luminance gradients in the independent reference.
    dy, dx = np.gradient(ref @ [0.2126, 0.7152, 0.0722])
    gradient = np.hypot(dx, dy)
    high = gradient >= np.quantile(gradient, 0.80)
    with opts.table.open("w", newline="") as out:
        w = csv.writer(out, lineterminator="\n")
        w.writerow(
            [
                "filter",
                "frame",
                "width",
                "height",
                "samples",
                "referenceSamples",
                "region",
                "pixels",
                "rmse",
                "mae",
                "p95",
            ]
        )
        for label, prefix in [("none", "raw-"), ("regular", "base-"), ("adaptive", "")]:
            rendered = photo(opts.trial / (prefix + name))
            difference = np.abs(rendered - ref)
            for region, mask in [("all", np.ones_like(high)), ("low", ~high), ("high", high)]:
                d = difference[mask]
                data = [np.mean(d * d) ** 0.5, d.mean(), np.quantile(d, 0.95)]
                row = [label, opts.frame, a["width"], a["height"], n, m, region, int(mask.sum())]
                print(*row, *[round(float(e), 4) for e in data])
                w.writerow(row + [round(float(e), 6) for e in data])


if __name__ == "__main__":
    main()
