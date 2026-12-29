"""Summarize raw Metal presentation callbacks and matched CPU measurements."""
import argparse
import csv
import json
import math
from pathlib import Path
import statistics as stats

ROOT = Path(__file__).resolve().parents[1] / "Results"

def percentile(data, fraction):
    return sorted(data)[max(0, math.ceil(fraction * len(data)) - 1)]

def save(path, values):
    with path.open("w", newline="") as output:
        writer = csv.DictWriter(output, fieldnames=values[0], lineterminator="\n")
        writer.writeheader()
        writer.writerows(values)

def render(name, data, result):
    for case in data["render"]:
        frames = case["frames"]
        times = sorted(f["displayed"] for f in frames if f["displayed"] > 0)
        assert len(times) >= 2 and times[-1] > times[0]
        intervals = [(b-a)*1000 for a,b in zip(times, times[1:])]
        gpu = [f["gpuMS"] for f in frames]
        assert all(math.isfinite(t) and t > 0 for t in gpu)
        fps = (len(times)-1) / (times[-1]-times[0])
        serial = data.get("serial", "serial" in name)
        result.append(dict(run=name, mode=data["mode"], scene=case["scene"],
            width=case["width"], height=case["height"], rayScale=case["traceScale"], serial=int(serial),
            film=data.get("filmResponse","off"), warmup=case["warmup"], measured=len(frames),
            dropped=len(frames)-len(times), fps=round(fps,3), gpuP50=round(stats.median(gpu),4),
            gpuP95=round(percentile(gpu,.95),4), presentedP50=round(stats.median(intervals),4),
            presentedP95=round(percentile(intervals,.95),4), longestInterval=round(max(intervals),4),
            startThermal=case["thermalBefore"], endThermal=case["thermalAfter"]))

def physics(rows):
    output = []
    for case in dict.fromkeys(row["fixture"] for row in rows):
        trials = [t for t in rows if t["fixture"] == case]
        assert sum(t["swiftFirst"] for t in trials) * 2 == len(trials)
        swift, rust = [[t[engine]["microseconds"] for t in trials] for engine in ("swift","rapier")]
        assert all(math.isfinite(x) and x>0 for x in swift+rust)
        output.append(dict(fixture=case, count=len(trials), faster=sum(s<r for s,r in zip(swift,rust)),
            swiftMedianUS=round(stats.median(swift),4), rapierMedianUS=round(stats.median(rust),4),
            swiftP95US=round(percentile(swift,.95),4), rapierP95US=round(percentile(rust,.95),4),
            speedup=round(stats.median(rust)/stats.median(swift),4),
            swiftHeightMM=round(max(t["swift"]["height"] for t in trials)*1000,6),
            rapierHeightMM=round(max(t["rapier"]["height"] for t in trials)*1000,6),
            swiftSecondary=max(t["swift"]["secondary"] for t in trials),
            rapierSecondary=max(t["rapier"]["secondary"] for t in trials)))
    return output

def main(folder):
    graphics, cpu = [], []
    devices = set()
    for source in sorted(folder.glob("*.json")):
        data = json.loads(source.read_text())
        assert data["finished"] and not data.get("error")
        devices.add((data["os"], data["gpu"], data["lowPower"]))
        render(source.stem, data, graphics)
        cpu.extend(data["physics"])
    assert len(devices)==1
    print(*devices.pop())
    if graphics:
        save(folder/"frames.csv", graphics)
        print(len(graphics), "scenes,", sum(g["measured"] for g in graphics), "frames")
        for row in graphics:
            if row["serial"] or row["mode"] != "live":
                continue
            print(row["run"],row["scene"],row["fps"],"fps")
    if cpu:
        save(folder/"physics.csv", physics(cpu))
        for r in physics(cpu):
            print(r["fixture"],r["swiftMedianUS"],r["rapierMedianUS"],r["speedup"])

if __name__=="__main__":
    p=argparse.ArgumentParser()
    p.add_argument("folder",type=Path,nargs="?",default=ROOT/"iPhone15Pro")
    main(p.parse_args().folder)
