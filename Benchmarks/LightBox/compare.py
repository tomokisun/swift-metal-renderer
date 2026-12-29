"""Rebuild the independent reference, render five seeds and report paired errors and warm wall time."""
import json
import os
from pathlib import Path
import re
import sys
import statistics
import subprocess
import numpy as np
from measure import load

root = Path(__file__).resolve().parents[2]
variant = os.getenv("LIGHTBENCH_VARIANT","diffuse")
assert variant in ("diffuse","glass","metal","outdoor")
output = root / ".build" / "lightbox-comparison" / variant
output.mkdir(parents=True, exist_ok=True)
samples = [16, 64, 256]
seeds = [271, 617, 1291, 2663, 5009]
ref_count = 16384 if variant == "diffuse" else 8192
blender = os.getenv("BLENDER", "/Applications/Blender.app/Contents/MacOS/Blender")
subprocess.run(["swift","build","-c","release","--product","LightBench"], cwd=root, check=True)
path = subprocess.check_output(["swift","build","-c","release","--show-bin-path"],cwd=root,text=True).strip()
commands = {
    "cycles": [blender, "--background", "--factory-startup", "--disable-autoexec", "--python-exit-code", "1",
               "--python", str(root / "Benchmarks/LightBox/cycles.py"), "--"],
    "swift": [str(Path(path) / "LightBench")],
}

def render(engine, seed, counts):
    folder = output / str(seed)
    folder.mkdir(exist_ok=True)
    command = commands[engine]+[str(folder)]+list(map(str,counts))
    log = folder / (engine + ".txt")
    for attempt in range(2):
        with log.open("w") as stream:
            run = subprocess.run(command,env=dict(os.environ,LIGHTBENCH_SEED=str(seed)),cwd=root,
                                 stdout=stream,stderr=subprocess.STDOUT)
        if run.returncode == 0:
            break
        if attempt or run.returncode != -6 or engine != "cycles":
            run.check_returncode()
        print("Cycles aborted before completion. Retrying the entire seed once.",flush=True)
        log.rename(log.with_suffix(".failed.txt"))
    times = re.findall(r"_FRAME (\d+) wall_s ([\d.]+)",log.read_text())
    print(engine,seed,times,flush=True)
    assert len(times) == len(counts)
    return [(int(n),load(folder / f"{engine}-{n}.pfm"),float(t)) for n,t in times]

if "--reuse-reference" in sys.argv:
    reference = load(output / "1048573" / f"cycles-{ref_count}.pfm")
else:
    reference = render("cycles", 1048573, [ref_count])[0][1]
rows = []
for i,seed in enumerate(seeds):
    for engine in (["swift","cycles"] if i%2 else ["cycles","swift"]):
        for count,image,seconds in render(engine,seed,samples):
            delta = image-reference
            rows.append(dict(engine=engine, seed=seed, samples=count, wall_s=seconds,
                             mean_rgb=image.mean(axis=(0,1)).tolist(),
                             rmse=float(np.sqrt((delta**2).mean())),mae=float(np.abs(delta).mean()),
                             p95=float(np.percentile(np.abs(delta),95))))
(output / "runs.json").write_text(json.dumps(rows,indent=2)+"\n")
for n in samples:
    for name in commands:
        group = [r for r in rows if r["samples"]==n and r["engine"]==name]
        print(n,name,{k:round(statistics.median(r[k] for r in group),7) for k in ("rmse","mae","p95","wall_s")})
