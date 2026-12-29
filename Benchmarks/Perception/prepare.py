"""Build a counterbalanced, content-only 2AFC test set. Requires Python 3.11+."""
import argparse
import csv
import hashlib
import json
from pathlib import Path
import random
import subprocess
import time
import urllib.request

HERE = Path(__file__).resolve().parent

def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()

def prepare(assets, renders, study, seed, optical=False):
    deck = study / "Deck"
    deck.mkdir(parents=True, exist_ok=True)
    normalizer = study / "normalize"
    subprocess.run(["swiftc", "-O", HERE / "Normalize.swift", "-o", normalizer], check=True)
    sourcesFile = HERE / ("Additional.csv" if optical else "Photographs.csv")
    photos = list(csv.DictReader(sourcesFile.open()))
    assert len(photos) == len({r["sha256"] for r in photos}) == (20 if optical else 40)
    if optical:
        initial = list(csv.DictReader((HERE / "Photographs.csv").open()))
        assert not ({r["sha256"] for r in initial} & {r["sha256"] for r in photos})
    rng = random.Random(seed)
    key, pairs, inputs = [], [], []
    for topic in sorted({item["scene"] for item in photos}):
        sources = [item for item in photos if item["scene"] == topic]
        assert len(sources) == (4 if optical else 8)
        sides = list("aabb" if optical else "aaaabbbb")
        rng.shuffle(sides)
        for row, correct in zip(sources, sides):
            source = assets / (row["id"] + ".jpg")
            if not source.is_file():
                source.parent.mkdir(exist_ok=True, parents=True)
                if not row["url"].startswith("https://upload.wikimedia.org/"):
                    raise ValueError("Expected Wikimedia source")
                request = urllib.request.Request(row["url"], headers={
                    "User-Agent": "MetalRendererPhotoBenchmark/1.0 (https://github.com/tomokisun; local image quality comparison)"})
                with urllib.request.urlopen(request, timeout=60) as result:
                    source.write_bytes(result.read())
                time.sleep(1.5)
            if digest(source) != row["sha256"]:
                raise RuntimeError("Photo changed since evaluation: " + row["page"])
            shot = row["shot"]
            method = "motion" if optical else "pt"
            cg = renders / shot / f"{topic}-{method}-256.png"
            trial = f"{rng.getrandbits(96):024x}"
            pair = dict(id=trial,a=trial+"-a.jpg",b=trial+"-b.jpg")
            for side in ("a","b"):
                inputs.extend([source if side == correct else cg, deck / pair[side]])
            key.append(dict(id=trial,scene=topic,photo=row["id"],shot=shot,correct=correct))
            pairs.append(pair)
    rng.shuffle(pairs)
    subprocess.run([normalizer, *inputs], check=True)
    (deck / "pairs.json").write_text(json.dumps(pairs,indent=2)+"\n")
    (study / "key.json").write_text(json.dumps(key,indent=2)+"\n")
    manifest = {path.name:digest(path) for path in sorted(deck.iterdir()) if path.suffix in [".jpg",".json"]}
    (study / "hashes.json").write_text(json.dumps(manifest,indent=2)+"\n")
    (study / "sources.csv").write_bytes(sourcesFile.read_bytes())
    print(f"{len(pairs)} trials, {len(inputs)//2} stimuli, seed {seed}")

if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("assets",type=Path)
    parser.add_argument("renders",type=Path)
    parser.add_argument("study",type=Path)
    parser.add_argument("--seed",type=int,default=2026122901)
    parser.add_argument("--optical",action="store_true")
    args = parser.parse_args()
    prepare(args.assets.resolve(), args.renders.resolve(), args.study.resolve(), args.seed, args.optical)
