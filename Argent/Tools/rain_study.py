"""Reproduce the rain study. No reference photograph is read or supplied to the renderer."""

import argparse
import csv
import hashlib
import json
import os
import subprocess
import tempfile
from pathlib import Path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--runner", type=Path, default=Path("Examples/Window/.build/release/RainWindow"))
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    group = Path(__file__).resolve().parents[1] / "Docs" / "Study" / "Rain"
    plan = json.loads((group / "Plan.json").read_text())
    with tempfile.TemporaryDirectory(dir=args.output) as temp:
        for frame in plan:
            name = frame["render"] + ".png"
            dest = args.output / name
            if dest.exists():
                continue
            scratch = Path(temp) / name
            print("Rendering", name, flush=True)
            flags = ["--width", "1080", "--height", "810", "--spp", "576"]
            for key, value in frame["settings"].items():
                flags.extend(["--" + key, str(value)])
            subprocess.run([args.runner, scratch, *flags], check=True)
            os.replace(scratch, dest)
    with (args.output / "Renders.csv").open("w", newline="") as fp:
        writer = csv.writer(fp, lineterminator="\n")
        writer.writerow(["render", "sha256"])
        for frame in plan:
            p = args.output / (frame["render"] + ".png")
            writer.writerow([frame["render"], hashlib.sha256(p.read_bytes()).hexdigest()])


if __name__ == "__main__":
    main()
