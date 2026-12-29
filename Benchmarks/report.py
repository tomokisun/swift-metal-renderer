"""Create an offline results viewer. Only CG images and aggregate scores go into this file."""
import base64
import csv
from pathlib import Path
import json
import statistics
import sys

root = Path(__file__).resolve().parents[1]
results = root / "Benchmarks/Results"
tests = root / ".build/observer"
device = results / "iPhone15Pro"
names = {"alpine":"雪山","lagoon":"浅瀬","cumulus":"積雲","meadow":"草原","gravel":"砂利","armillary":"天球儀","impact":"衝突"}
cases = ["10段 × 1列","4段 × 64列","ずらし積み","隙間落下","回転落下"]

def rows(path):
    with path.open() as stream:
        return list(csv.DictReader(stream))

def read(path):
    return json.loads(path.read_text())

def encoded(file):
    mime = "jpeg" if file.suffix==".jpg" else "png"
    return "data:image/"+mime+";base64,"+base64.b64encode(file.read_bytes()).decode()

def cg(study, shot):
    folder = tests / study
    key, = [x for x in read(folder/"key.json") if x["shot"]==shot]
    side = "a" if key["correct"]=="b" else "b"
    return encoded(folder/"Deck"/(key["id"]+"-"+side+".jpg"))

def comparison():
    pairs=[]
    for name,shot in [("砂利","gravel-01"),("積雲","cumulus-02"),("浅瀬","lagoon-04"),("草原","meadow-03"),("雪山","alpine-01")]:
        pairs.append([name,"初回","改良版",cg("study",shot),cg("study-v2",shot)])
    pairs.append(["ピント","ピンホール","50 mm・F2.8",cg("neutral","gravel-lens-02"),cg("optical","gravel-lens-02")])
    pairs.append(["シャッター","瞬間露光","1/48 秒",*[encoded(root/f"Previews/shutter-{a}/impact-motion-192.png") for a in [0,180]]])
    return pairs

def throughput(labels, scene):
    elapsed=0
    count=0
    for label in labels:
        row,=[x for x in read(device/(label+".json"))["render"] if x["scene"]==scene]
        stamps=sorted(a["displayed"] for a in row["frames"] if a["displayed"]>0)
        elapsed+=stamps[-1]-stamps[0]
        count+=len(stamps)-1
    return round(count/elapsed,2)

def graphics():
    allrows=rows(device/"frames.csv")
    def gpu(name,s):
        item,=[x for x in allrows if x["run"]==name and x["scene"]==s]
        return [round(float(item[k]),2) for k in ["gpuP50","gpuP95"]]
    return [[names[s],throughput(["cinema-raster","final-raster-reverse"],s),
             throughput(["sharp-live-warm","sharp-live-reverse"],s),
             gpu("cinema-serial-raster",s),gpu("final-serial-live",s),gpu("final-serial-still",s)] for s in names]

def physics():
    phone=rows(device/"physics.csv")
    mac=rows(results/"Physics-macOS.csv")+rows(results/"Physics-macOS-repeat.csv")
    data=[]
    for label,item in zip(cases,phone):
        def med(engine):
            return statistics.median(float(x["us"]) for x in mac if x["fixture"]==item["fixture"] and x["engine"]==engine)
        data.append([label,[float(item["swiftMedianUS"]),float(item["rapierMedianUS"])],[med("swift"),med("rapier")]])
    return data

def perception():
    group=results/"Perception-optical"
    human=rows(group/"human-summary.csv")
    machine=rows(group/"scores.csv")
    data=[]
    for row in human:
        scene=row["scene"]
        data.append([names[scene],int(row["photoChosen"]),*[sum(int(x["hit"]) for x in machine if
            x["scene"]==scene and x["observer"].startswith(m)) for m in ["openai","google"]]])
    return data

if __name__=="__main__":
    if len(sys.argv)>1:
        tests=Path(sys.argv[1])
    output=root/"Products/Report.html"
    output.parent.mkdir(exist_ok=True)
    content=Path(__file__).with_name("report.html.in").read_text()
    for key, data in [("PAIRS",comparison()),("RATES",graphics()),("DYNAMICS",physics()),("CHOICE",perception())]:
        content=content.replace("{{"+key+"}}",json.dumps(data,ensure_ascii=False,separators=(",",":")))
    assert "{{" not in content
    output.write_text(content)
    print(output,output.stat().st_size)
