"""Compare equal-budget offline samplers against one independent 32-bit EXR.

Runs only the local Swift executable. NumPy reads raw BGR scanlines from
the uncompressed, single-part FLOAT output that Argent writes.
"""

import argparse
import csv
import struct
import subprocess
from pathlib import Path

import numpy as np


def pixels(path, width, height):
    data = path.read_bytes()
    if struct.unpack_from("<II", data, 0) != (20_000_630, 2):
        raise ValueError("Expected a single-part scanline EXR")
    offset = 8
    while data[offset]:
        key_end = data.index(0, offset)
        name = data[offset:key_end]
        type_end = data.index(0, key_end + 1)
        length = struct.unpack_from("<I", data, type_end + 1)[0]
        offset = type_end + 5
        if name == b"compression" and data[offset] != 0:
            raise ValueError("Unexpected compression")
        if name == b"channels":
            channels = [struct.unpack_from("<2sI", data, offset + 18 * i) for i in range(3)]
            if channels != [(b"B\0", 2), (b"G\0", 2), (b"R\0", 2)]:
                raise ValueError("Expected B,G,R FLOAT")
        offset += length
    table = np.frombuffer(data, "<u8", count=height, offset=offset + 1)
    image = np.empty((height, width, 3), np.float64)
    for y, location in enumerate(table):
        start = int(location)
        if struct.unpack_from("<II", data, start) != (y, width * 12):
            raise ValueError("Scanline order or width mismatch")
        image[y] = np.frombuffer(data, "<f4", count=width * 3, offset=start + 8).reshape(3, width)[::-1].T
    if not np.isfinite(image).all():
        raise ValueError("Non-finite radiance")
    return image


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--runner", type=Path, default=Path(".build/release/argent"))
    parser.add_argument("--reuse", action="store_true")
    parser.add_argument(
        "--subject", choices=["desk", "crema", "citrus", "catalogue", "front"], default="desk"
    )
    parser.add_argument("--reference", type=int, default=16_384)
    args = parser.parse_args()
    args.output.mkdir(exist_ok=True, parents=True)
    w, h = 640, 432

    def frame(name, spp, seed, pilot=None):
        png = args.output / (name + ".png")
        exr = png.with_suffix(".exr")
        cmd = [
            str(args.runner),
            args.subject,
            "--width",
            str(w),
            "--height",
            str(h),
            "--spp",
            str(spp),
            "--depth",
            "16",
            "--seed",
            str(seed),
            "--no-filter",
            "--float-exr",
            "--out",
            str(png),
        ]
        if pilot is not None:
            cmd += ["--pilot", str(pilot)]
        if not args.reuse or not exr.exists():
            subprocess.run(cmd, check=True)
        return pixels(exr, w, h)

    truth = frame("reference", args.reference, 1251379)
    with (args.output / "Sampling.csv").open("w", newline="") as out:
        writer = csv.writer(out, lineterminator="\n")
        writer.writerow(
            [
                "scene",
                "width",
                "height",
                "refSPP",
                "method",
                "budgetSPP",
                "pilot",
                "seed",
                "RMSE",
                "MAE",
                "p99_abs",
                "meanR",
                "meanG",
                "meanB",
            ]
        )
        for variant, pilot in [("uniform", None), ("adaptive", 32)]:
            values = []
            for seed in (91, 241, 656):
                rendered = frame(f"{variant}-{seed}", 256, seed, pilot)
                error = rendered - truth
                rms = float(np.sqrt(np.mean(error**2)))
                values.append(rms)
                writer.writerow(
                    [
                        args.subject,
                        w,
                        h,
                        args.reference,
                        variant,
                        256,
                        pilot or 0,
                        seed,
                        rms,
                        float(np.mean(np.abs(error))),
                        float(np.quantile(np.abs(error), 0.99)),
                        *rendered.mean(axis=(0, 1)),
                    ]
                )
            print(variant, "median linear RGB RMSE", float(np.median(values)), flush=True)


if __name__ == "__main__":
    main()
