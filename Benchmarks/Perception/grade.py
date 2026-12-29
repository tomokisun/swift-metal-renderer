"""Score completed, anonymous responses against the key, never during a trial."""
import argparse
import csv
import json
import math
from pathlib import Path

def statistics(successes, n):
    # Descriptive Wilson interval. Same-scene views are correlated.
    z = 1.959963984540054
    p = successes / n
    center = (p + z*z/(2*n)) / (1 + z*z/n)
    d = z*math.sqrt(p*(1-p)/n + z*z/(4*n*n)) / (1 + z*z/n)
    return f"{successes}/{n} ({p:.1%}, Wilson 95% {center-d:.1%}–{center+d:.1%})"

def grade(key, answers):
    expected = {x["id"]: x for x in key}
    observed = {x["id"]: x for x in answers["trials"]}
    if len(key) != len(expected) or len(observed) != len(answers["trials"]) or observed.keys() != expected.keys():
        raise ValueError("Trial count or IDs differ")
    records = []
    for identifier, trial in expected.items():
        answer = observed[identifier]
        if answer["answer"] not in ("a","b"):
            raise ValueError("Invalid response")
        records.append({"observer":answers["observer"], "id": identifier, "scene":trial["scene"],
                        "shot":trial["shot"], "photo":trial["photo"], "correct":trial["correct"],
                        "answer":answer["answer"], "hit":int(trial["correct"] == answer["answer"]),
                        "logitGap":answer.get("gap", "")})
    print(answers["observer"], statistics(sum(x["hit"] for x in records),len(records)))
    for name in sorted(set(x["scene"] for x in records)):
        group = [x for x in records if x["scene"] == name]
        print(" ", name, str(sum(x["hit"] for x in group)) + "/" + str(len(group)))
    return records

if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("key",type=Path)
    p.add_argument("results",type=Path,nargs="+")
    p.add_argument("--csv",type=Path)
    args = p.parse_args()
    key = json.loads(args.key.read_text())
    rows = []
    for file in args.results:
        rows.extend(grade(key, json.loads(file.read_text())))
    if args.csv:
        with args.csv.open("w",newline="") as stream:
            writer = csv.DictWriter(stream,fieldnames=rows[0],lineterminator="\n")
            writer.writeheader()
            writer.writerows(rows)
