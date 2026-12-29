"""Balanced launch order. Each executable measures five fresh worlds per scenario."""
from collections import Counter
import argparse
import csv
from pathlib import Path
import statistics
import subprocess


def measure(executable):
    output = subprocess.check_output([executable], text=True)
    samples = [line.split() for line in output.splitlines() if line.startswith(("stack_", "oblique_"))]
    cases = Counter(row[0] for row in samples)
    if len(cases) != 5 or set(cases.values()) != {5}:
        raise ValueError("Incomplete timing data")
    return output, samples


def compare(swift, rapier, directory, runs):
    if runs < 2 or runs % 2:
        raise ValueError("An even number of runs is required")
    directory.mkdir(exist_ok=True, parents=True)
    rows = []
    programs = {"swift":swift, "rapier":rapier}
    for executable in programs.values():
        measure(executable)  # prime both binaries before recording results
    for run in range(runs):
        order = ["swift","rapier"] if run % 2 == 0 else ["rapier","swift"]
        for name in order:
            log, samples = measure(programs[name])
            if run == 0:
                (directory / (name + ".txt")).write_text(log)
            counter = Counter()
            for case, height, secondary, micros in samples:
                rows.append(dict(fixture=case, run=run, first=order[0], engine=name,
                                 trial=counter[case], height=height, secondary=secondary, us=micros))
                counter[case] += 1
    with (directory / "timings.csv").open("w",newline="") as stream:
        writer = csv.DictWriter(stream,fieldnames=rows[0],lineterminator="\n")
        writer.writeheader()
        writer.writerows(rows)
    for fixture in dict.fromkeys(row["fixture"] for row in rows):
        current = [row for row in rows if row["fixture"] == fixture]
        times = [statistics.median(float(row["us"]) for row in current if row["engine"] == name)
                 for name in programs]
        print(f"{fixture:36s} {times[0]:8.3f} / {times[1]:8.3f} µs     {times[1]/times[0]:.2f}×")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("swift",type=Path)
    parser.add_argument("rapier",type=Path)
    parser.add_argument("directory",type=Path)
    parser.add_argument("--runs",type=int,default=6)
    args = parser.parse_args()
    compare(args.swift, args.rapier, args.directory, args.runs)
