"""Restage the existing matched views under a second set and print each twice."""

import argparse
import shlex
import subprocess
from pathlib import Path

p = argparse.ArgumentParser(description=__doc__)
p.add_argument("output", type=Path)
p.add_argument("--runner", type=Path, default=Path(".build/release/argent"))
p.add_argument("--spp", type=int, default=576)
p.add_argument(
    "--compare-lenses",
    action="store_true",
    help="Use the same sets and detector, varying the taking lens only.",
)
args = p.parse_args()
methods = ["thin", "compound"] if args.compare_lenses else ["film", "bayer"]
for method in methods:
    (args.output / method).mkdir(parents=True, exist_ok=True)

# Copy the original optics. Background, styling and light are allowed to change.
defaults = {
    "body": ["112,134,222", "1,39,12", "42", "11", "224", "0"],
    "rangefinder": ["-103,123,279", "0,39,16", "46", "10", "265", "0"],
    "desk": ["147,186,404", "4,29,21", "59", "10", "417", "0"],
    "coffee": ["156,311,375", "6,31,1", "58", "9", "457", "0"],
    "porcelain": ["156,311,375", "6,31,1", "58", "9", "457", "0"],
    "crema": ["56,293,143", "0,61,0", "58", "8", "270", "0"],
}

for line in Path(__file__).with_name("study_frames.sh").read_text().splitlines():
    if not line.startswith(("expose camera", "expose coffee")):
        continue
    _, name, old, *rest = shlex.split(line)
    subject = "catalogue" if name.startswith("camera") else "bistro"
    options = []
    for key, value in zip(["eye", "aim", "focal", "stop", "focus", "roll"], defaults[old]):
        flag = "--" + key
        options.extend([flag, rest[rest.index(flag) + 1] if flag in rest else value])
    if "--espresso" in rest:
        options.append("--espresso")
    if "--pour" in rest:
        options.extend(["--pour", rest[rest.index("--pour") + 1]])
    common = [
        str(args.runner),
        subject,
        "--light",
        "window",
        "--width",
        "1080",
        "--height",
        "810",
        "--spp",
        str(args.spp),
        "--pilot",
        "40",
        "--depth",
        "18",
        "--process",
        "bayer",
        *options,
    ]
    if args.compare_lenses:
        # Fix the selection rule before evaluating any scores.
        focal = float(options[options.index("--focal") + 1])
        focus = float(options[options.index("--focus") + 1])
        design = "wide" if focal < 45 else ("macro" if focus / focal < 5.2 else "standard")
        for method in methods:
            out = args.output / method / (name + ".png")
            if out.is_file():
                continue
            lens = design if method == "compound" else "thin"
            print(name, method, lens, flush=True)
            subprocess.run([*common, "--objective", lens, "--out", str(out)], check=True)
    else:
        out = args.output / "bayer" / (name + ".png")
        other = args.output / "film" / out.name
        if out.is_file() and other.is_file():
            continue
        subprocess.run([*common, "--paired", "--out", str(out)], check=True)
        out.with_suffix(".film.png").replace(other)
