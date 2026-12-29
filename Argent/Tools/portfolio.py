"""Rebuild full-resolution photographs. The only image source is the native executable."""

import argparse
import json
import os
import subprocess
import time
from pathlib import Path

p = argparse.ArgumentParser(description=__doc__)
p.add_argument("output", type=Path)
p.add_argument("--only", nargs="+")
p.add_argument("--runner", type=Path)
clients = p.add_mutually_exclusive_group()
clients.add_argument("--rain", action="store_true", help="Build the window comparison")
clients.add_argument("--glass", action="store_true", help="Render the independent Examples/Glass set")
args = p.parse_args()
args.output.mkdir(parents=True, exist_ok=True)
recipe = "Rain.json" if args.rain else "Glass.json" if args.glass else "Portfolio.json"
default = (
    "Examples/Window/.build/release/RainWindow"
    if args.rain
    else "Examples/Glass/.build/release/Glass"
    if args.glass
    else ".build/release/argent"
)
runner = args.runner or Path(default)
shots = json.loads(Path(__file__).with_name(recipe).read_text())
chosen = set(args.only) if args.only else {row["name"] for row in shots}
if not chosen.issubset({row["name"] for row in shots}):
    raise SystemExit("Unknown shot name")
for shot in shots:
    name = shot["name"]
    if name not in chosen:
        continue
    base = args.output / name
    if base.with_suffix(".png").is_file() and base.with_suffix(".exr").is_file():
        print("Already rendered", name, flush=True)
        continue
    print("Rendering", name, flush=True)
    start = time.monotonic()
    temp = args.output / (".drawing-" + name + ".png")
    if base.with_suffix(".png").exists() or base.with_suffix(".exr").exists():
        raise FileExistsError(f"One file in the pair already exists: {name}")
    common = ["--width", str(shot["width"]), "--spp", str(shot["spp"]), *shot["args"], "--exr"]
    if args.rain:
        command = [str(runner), str(temp), "--height", str(shot["height"]), *common]
    elif args.glass:
        command = [
            str(runner),
            str(temp),
            "--shot",
            shot["subject"],
            *common,
            "--resolution",
            str(shot["resolution"]),
            "--photons",
            str(shot["photons"]),
        ]
    else:
        command = [
            str(runner),
            shot["subject"],
            "--height",
            str(shot["height"]),
            *common,
            "--out",
            str(temp),
        ]
    subprocess.run(command, check=True)
    for extension in [".exr", ".png"]:
        source = temp.with_suffix(extension)
        target = base.with_suffix(extension)
        if target.exists():
            raise FileExistsError(target)
        os.replace(source, target)
    print("Completed", name, "in", round(time.monotonic() - start, 1), "sec", flush=True)
