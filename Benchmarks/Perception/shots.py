"""Eight fixed, previously unpublished framing / lighting setups per natural scene."""
import argparse
import os
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[2]
# Camera position, target, vertical FOV, sun elevation and azimuth, cloud cover, time, EV.
SHOTS = {
    'alpine': [
        ((-1140, 3210, 4950), (250, 2500, -300), 37, 15, 86, .37, 83, -.4),
        ((2850, 3570, 4360), (140, 2730, 0), 33, 24, 318, .28, 12, -.6),
        ((380, 2800, 4580), (-770, 2970, 0), 30, 6, 61, .44, 29, -.24),
        ((-2540, 3350, 3800), (120, 2580, 0), 42, 33, 290, .34, 51, -.64),
        ((530, 3250, 4320), (900, 2600, -400), 38, 11, 110, .39, 400, -.3),
        ((-3580, 3030, 2590), (0, 2850, 20), 35, 18, 146, .32, 19, -.42),
        ((2110, 3810, 3010), (550, 2480, 0), 49, 40, 44, .31, 205, -.65),
        ((-490, 2680, 3910), (300, 2850, -330), 32, 8, 300, .32, 9, -.26),
    ],
    'cumulus': [
        ((340, 1720, 260), (-1080, 1840, -640), 48, 28, 140, .39, 18, -.57),
        ((370, 2180, 60), (-380, 1970, -1250), 46, 18, 100, .48, 3, -.45),
        ((-580, 1990, 0), (-1860, 1760, 390), 56, 42, 258, .52, 72, -.82),
        ((2200, 2140, 2600), (2030, 1850, 40), 39, 15, 114, .5, 116, -.5),
        ((30, 1560, 900), (-940, 1910, 0), 52, 38, 56, .32, 13, -.56),
        ((-610, 2330, 920), (470, 1900, -500), 54, 55, 196, .55, 8, -.7),
        ((110, 1980, 410), (-1200, 2010, -150), 41, 8, 192, .36, 40, -.35),
        ((-1070, 2090, 550), (-2230, 1850, -400), 46, 25, 270, .42, 34, -.79),
    ],
    'meadow': [
        (None, (-7, 8, -27), 49, 28, 115, .42, 3, -.21),
        (None, (13, 9, -24), 42, 14, 298, .36, 43, -.15),
        (None, (-20, 10, -22), 43, 7, 314, .34, 26, .04),
        (None, (5, 8, -24), 53, 35, 152, .39, 1, -.31),
        (None, (-8, 7, -16), 40, 48, 50, .46, 9, -.38),
        (None, (19, 8, -25), 48, 16, 149, .54, 16, -.08),
        (None, (0, 10, -25), 57, 18, 80, .32, 80, -.24),
        (None, (-4, 8, -24), 32, 12, 116, .41, 9, -.07),
    ],
    'lagoon': [
        ((0, 2.6, 3), (2, 0, -4), 51, 39, 90, .21, 14, -.19),
        ((1, 1.4, 5), (0, 0, -7), 45, 47, 135, .31, 5, -.18),
        ((-3, 2.9, 3), (-1, 0, -1), 47, 54, 23, .23, 7, -.31),
        ((4, 4.5, 4), (1, 0, -3), 57, 31, 210, .22, 23, -.16),
        ((-4, 1.2, 4), (0, 0, -5), 39, 19, 104, .26, 41, -.12),
        ((-1, 3.2, 5), (-1, 0, 3), 49, 50, 300, .3, 15, -.3),
        ((2, 2.1, 6), (4, 0, -3), 58, 36, 78, .32, 13, -.19),
        ((2, 1.6, 4), (-2, 0, -5), 44, 32, 125, .26, 21, -.15),
    ],
    'gravel': [
        ((.1, .93, 2.37), (0, 0, 1.91), 35, 44, 216, None, 0, -.19),
        ((-.85, .65, 2.8), (-.47, 0, 2.2), 50, 25, 74, None, 0, -.08),
        ((-.6, .9, 2.26), (-.57, 0, 2.11), 42, 28, 306, None, 0, -.12),
        ((.25, .6, 2.6), (0, 0, 1.84), 43, 37, 116, None, 0, -.31),
        ((.7, .92, 2.4), (.5, 0, 2.05), 55, 17, 165, None, 0, .03),
        ((-.24, .72, 2.7), (0, 0, 2.3), 50, 34, 80, None, 0, -.26),
        ((.55, .47, 2.1), (.48, 0, 1.8), 47, 30, 37, None, 0, -.23),
        ((.07, .85, 1.79), (0, 0, 1.38), 52, 43, 240, None, 0, -.31),
    ],
}

def render(folder):
    executable = Path(os.getenv('RENDER_BIN', ROOT / '.build/release/render'))
    for index in range(8):
        for scene, settings in SHOTS.items():
            eye, target, fov, sun, azimuth, clouds, time, ev = settings[index]
            name = f'{scene}-{index + 1:02d}'
            target_dir = folder / name
            file = target_dir / f'{scene}-pt-256.png'
            if file.exists():
                continue
            command = [executable, scene, '--size', '1280x720', '--quality', 'high', '--samples',
                       '256', '--depth', '8', '--time', str(time), '--output', target_dir,
                       '--target', ','.join(map(str, target)), '--fov', str(fov),
                       '--sun', str(sun), '--azimuth', str(azimuth), '--exposure', str(ev)]
            if eye is not None:
                command += ['--eye', ','.join(map(str, eye))]
            if clouds is not None:
                command += ['--clouds', str(clouds)]
            print(name, flush=True)
            subprocess.run(command, check=True)
            if not file.exists():
                raise RuntimeError(file)

if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('folder', type=Path)
    render(parser.parse_args().folder.resolve())
