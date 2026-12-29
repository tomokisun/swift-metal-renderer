"""Reverse every image pair and its ordering, then check observer symmetry."""
from pathlib import Path
import argparse
import json
from observe import MODELS, assess


def check(study, models, original, output):
    path = study / "Deck"
    deck = study / "Reversed"
    deck.mkdir(exist_ok=True)
    output.mkdir(parents=True, exist_ok=True)
    for file in path.glob("*.jpg"):
        link = deck / file.name
        if not link.exists():
            link.symlink_to(file.resolve())
    order = json.loads((path / "pairs.json").read_text())
    trials = [dict(id=item["id"], a=item["b"], b=item["a"]) for item in reversed(order)]
    (deck / "pairs.json").write_text(json.dumps(trials))
    for name in MODELS:
        initial = json.loads((original / (name + ".json")).read_text())
        swapped = assess(name, models, deck, False)
        (output / (name + ".json")).write_text(json.dumps(swapped, indent=2) + "\n")
        a, b = ({r["id"]:r for r in report["trials"]} for report in [initial, swapped])
        assert a.keys() == b.keys()
        assert all(b[i]["answer"] != a[i]["answer"] for i in a)
        error = max(abs(b[i]["gap"] + a[i]["gap"]) for i in a)
        print(name, len(a), "reversed decisions, maximum absolute sum of margins", error)


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    for param in ["study","models","original","output"]:
        p.add_argument(param,type=Path)
    args = p.parse_args()
    check(args.study, args.models, args.original, args.output)
