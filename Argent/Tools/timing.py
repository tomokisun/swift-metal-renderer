"""Summarize the viewer's own, local Metal presentation and command timings."""

import argparse
import csv
import json
import sys
from itertools import pairwise
from math import ceil
from pathlib import Path
from statistics import median


def measurements(raw):
    for run in raw:
        frames = run["frames"]
        shown = sorted(frame["presentedMS"] for frame in frames if frame["presentedMS"] > 0)
        if len(shown) < 2:
            raise ValueError("Need a visible window and at least two displayed drawables")
        if [frame["samples"] for frame in frames] != sorted({frame["samples"] for frame in frames}):
            raise ValueError("Submission order mismatch")
        if frames[-1]["samples"] != run["targetSamples"]:
            raise ValueError("Incomplete trial")
        gaps = sorted(y - x for x, y in pairwise(shown))
        gpu = [entry["gpuMS"] for entry in frames]
        warm = gpu[8:] if len(gpu) > 12 else gpu
        size = f"{run['width']}x{run['height']}"
        grid = f"{run['integratedWidth']}x{run['integratedHeight']}" if "integratedWidth" in run else size
        fps = (len(shown) - 1) * 1000 / (shown[-1] - shown[0])
        yield [
            run["shot"],
            run.get("mode", "accumulation"),
            run["triangles"],
            size,
            grid,
            run["targetSamples"],
            len(frames),
            len(shown),
            round(run["prepareMS"], 1),
            round(shown[0], 1),
            round(run["wallMS"], 1),
            round(fps, 2),
            round(median(gaps), 2),
            round(gaps[ceil(len(gaps) * 0.95) - 1], 2),
            round(median(warm), 2),
            run["thermalStart"],
            run["thermalEnd"],
        ]


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("path", type=Path)
    args = ap.parse_args()
    writer = csv.writer(sys.stdout, lineterminator="\n")
    writer.writerow(
        [
            "shot",
            "mode",
            "triangles",
            "display",
            "integrated",
            "target",
            "submitted",
            "displayed",
            "prepared_ms",
            "first_presented_ms",
            "total_ms",
            "presented_fps",
            "median_interval_ms",
            "p95_interval_ms",
            "median_gpu_ms_after8",
            "start",
            "end",
        ]
    )
    writer.writerows(measurements(json.loads(args.path.read_text())))


if __name__ == "__main__":
    main()
