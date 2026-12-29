"""Fresh camera positions reserved for the repeat observer test. No model selection."""
from pathlib import Path
import argparse
import math
import subprocess
import os

# Eye, target, lens (mm), f-number, focus (m), sun elevation and azimuth, time, EV.
SETUPS = {
    "alpine": [
        ((2100,3150,4540), (340,2680,0), 35, 8, 4750, 18, 23, 77, -.16),
        ((-810,2920,4240), (0,3020,0), 50, 8, 4200, 5.8, 82, 37, .08),
        ((-1960,2810,4710), (570,2700,0), 35, 11, 5200, 12, 339, 147, -.18),
        ((2610,2840,4200), (290,3220,0), 50, 8, 4400, 32, 291, 13, -.44),
    ],
    "cumulus": [
        ((560,2130,730), (-1120,1940,-850), 35, 5.6, 2000, 11, 164, 27, -.34),
        ((-1200,2110,780), (-450,1620,-1200), 24, 6.3, 3000, 43, 88, 42, -.58),
        ((590,1820,330), (-790,1860,-450), 50, 8, 1800, 30, 42, 17, -.65),
        ((-335,2200,140), (-490,1780,-1240), 35, 8, 1650, 55, 260, 60, -.7),
    ],
    "lagoon": [
        ((-2.4,1.75,5.2), (1.8,0,-7.6), 35, 6.3, 8, 43, 215, 9.2, -.19),
        ((0.7,3.8,4.8), (-0.6,0,1.5), 24, 5.6, 5, 49, 71, 3.61, -.23),
        ((-1.6,2.6,1.2), (-2,0,-0.9), 35, 8, 4, 37, 189, 27.05, -.15),
        ((2.2,1.1,4), (0.3,0,-6), 24, 5.6, 9, 18, 283, 12.7, -.08),
    ],
    "gravel": [
        ((.5,1.19,2.16), (.35,0,2.025), 35, 6.3, 1.2, 28, 64, 3.1, -.26),
        ((.11,.43,2.17), (-.12,0,1.82), 50, 2.8, .59, 22, 219, .6, -.13),
        ((-.52,.74,1.93), (-.3,0,1.48), 35, 5.6, .90, 53, 307, 4.2, -.32),
        ((-.15,.67,3.0), (.12,0,2.03), 85, 4.5, 1.13, 19, 116, .5, .10),
    ],
    "meadow": [
        ((.8,6.18,4), (4,7,-31), 24, 6.3, 14, 20, 258, 2, .05),
        ((-.4,6.8,6), (-10,10,-36), 35, 5.6, 40, 35, 85, 21, -.26),
        ((1.6,6.3,5), (21,6.8,-26), 24, 8, 24, 8, 320, 33, -.05),
        ((-.6,6.12,4.1), (-16,9,-20), 35, 8, 26, 29, 144, 6, -.13),
    ],
}

def capture(folder, control):
    executable = Path(os.getenv("RENDER_BIN", Path(__file__).resolve().parents[2]/".build/release/render"))
    for topic, views in SETUPS.items():
        for index,(eye,target,focal,stop,focus,alt,az,t,ev) in enumerate(views):
            output = folder / f"{topic}-lens-{index+1:02d}"
            if (output / f"{topic}-motion-256.png").exists():
                continue
            common = [executable, topic,
                "--size","1280x720","--samples","256","--depth","8","--quality","high",
                "--eye",",".join(map(str,eye)), "--target",",".join(map(str,target)),
                "--exposure",str(ev),"--sun",str(alt),"--azimuth",str(az),"--time",str(t),"--output",output]
            if control:
                # Match the gate angle, including close-focus extension. Same models,
                # geometry, sun, time, number of paths and time bins, pinhole capture.
                fov = 2*math.degrees(math.atan((18*720/1280) * (1-focal/(1000*focus)) / focal))
                settings = ["--fov",str(fov),"--shutter-angle","0","--intervals","8","--neutral"]
            else:
                settings = ["--lens",str(focal),"--f-stop",str(stop),"--focus",str(focus),
                            "--handheld","0.38","--fps","24","--shutter-angle","180","--intervals","8"]
            subprocess.run(common+settings,check=True)

if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("folder",type=Path)
    parser.add_argument("--control",action="store_true")
    args = parser.parse_args()
    capture(args.folder.resolve(), args.control)
