"""Score the linear, synthetic bands against separate Cornell CCD measurements.

This evaluation writes only numeric summaries. No measured frame is provided
to the renderer. Coordinates below are for geometric registration after rendering.
"""

import argparse
import csv
import io
import subprocess
import zipfile
from pathlib import Path

import numpy as np
from box_measurements import checked
from PIL import Image
from scipy.io import loadmat
from scipy.ndimage import map_coordinates

BANDS = range(400, 701, 50)
WAVES = np.arange(400, 701, 4)
# Measured room corners on the 550 nm plate, and their 3D positions on
# the public apparatus. All other plates use this same affine registration.
ROOM = np.array(
    [
        [552.8, 0, 0, 197, 890],
        [0, 0, 0, 939, 883],
        [0, 548.8, 0, 937, 155],
        [556, 548.8, 0, 195, 151],
        [549.6, 0, 559.2, 310, 771],
        [0, 0, 559.2, 835, 768],
        [0, 548.8, 559.2, 834, 251],
        [556, 548.8, 559.2, 308, 249],
    ]
)
# Check only. The objects' projected corners never participate in registration.
BLOCKS = np.array(
    [
        [423, 330, 247, 400, 451],
        [265, 330, 296, 581, 451],
        [472, 330, 406, 366, 455],
        [423, 0, 247, 405, 827],
        [130, 165, 65, 761, 657],
        [82, 165, 225, 795, 639],
        [240, 165, 272, 613, 636],
        [290, 165, 114, 558, 654],
        [290, 0, 114, 559, 858],
        [130, 0, 65, 762, 867],
    ]
)
# Fixed regions on a 512×512 sensor, exclusive upper bounds. Only the
# white reference is used for exposure normalization.
WHITE = (240, 149, 272, 173)
PATCHES = {
    "red": (49, 161, 79, 340),
    "green": (436, 161, 464, 340),
    "rearLeft": (116, 128, 150, 194),
    "rearRight": (332, 128, 390, 194),
    "rearBelow": (301, 224, 386, 310),
    "rearLeftShadow": (103, 253, 124, 389),
    "ceilingLeft": (104, 48, 182, 78),
    "ceilingRight": (325, 48, 393, 78),
    "shortFront": (270, 355, 363, 453),
    "shortSide": (384, 352, 391, 426),
    "mirrorOpen": (164, 228, 247, 305),
    "mirrorShort": (202, 349, 233, 412),
    "floorLeft": (87, 439, 126, 463),
    "floorFront": (170, 456, 229, 472),
    "floorRight": (407, 439, 445, 461),
}


def project(points):
    pixels = 256 + (np.array([278, 273]) - points[:, :2]) * (512 * 55 / 25) / (1350 + points[:, 2, None])
    return np.column_stack((pixels, np.ones(len(points))))


def registration():
    transform = np.linalg.lstsq(project(ROOM), ROOM[:, 3:], rcond=None)[0]
    for name, points in [("room", ROOM), ("held-out blocks", BLOCKS)]:
        offset = project(points) @ transform - points[:, 3:]
        print(name, "RMS reprojection, CCD pixels", np.mean(np.sum(offset**2, axis=1)) ** 0.5)
    y, x = np.mgrid[:512, :512]
    xy = np.stack((x + 0.5, y + 0.5, np.ones_like(x)), axis=-1) @ transform
    return (xy[:, :, 1] - 0.5, xy[:, :, 0] - 0.5)


def readings(folder):
    x = registration()
    result = []
    with zipfile.ZipFile(checked(folder, "calibrated.zip")) as files:
        for nm in BANDS:
            with Image.open(io.BytesIO(files.read(f"{nm}nm.tif"))) as im:
                a = np.asarray(im)
            if a.shape != (1024, 1280) or a.dtype != np.uint16:
                raise ValueError("Unexpected CCD data")
            result.append(map_coordinates(a.astype(np.float64), x, order=1))
    return np.stack(result)


def sensitivity(folder):
    # Counts per unit energy include the photons-per-joule factor proportional
    # to wavelength. All constant gains disappear on normalization.
    def at(data, key, x="wavelen"):
        return np.interp(WAVES, data[x].ravel(), data[key].ravel())

    camera = loadmat(checked(folder, "camera.mat"))
    lens = loadmat(checked(folder, "lens.mat"))
    filters = loadmat(checked(folder, "filters.mat"))
    w = WAVES * at(lens, "lens") * at(camera, "response", "wavelen_cam")
    w[[0, -1]] *= 0.5
    s = np.stack([w * at(filters, f"F{n}") for n in range(1, 8)])
    return s / s.sum(axis=1)[:, None]


def synthetic(folder, matrix):
    result = np.zeros((matrix.shape[0], 512, 512))
    for k, wave in enumerate(WAVES[::3]):
        data = subprocess.check_output(
            [
                "ffmpeg",
                "-nostdin",
                "-v",
                "error",
                "-xerror",
                "-i",
                str(folder / f"bands-{wave}.exr"),
                "-f",
                "rawvideo",
                "-pix_fmt",
                "gbrpf32le",
                "-",
            ]
        )
        bands = np.frombuffer(data, "<f4").reshape((3, -1))[[2, 0, 1]]
        if not np.isfinite(bands).all() or np.min(bands) < 0:
            raise ValueError(f"Invalid bands around {wave} nm")
        weights = matrix[:, 3 * k : 3 * k + 3]
        result += (weights @ bands[: weights.shape[1]]).reshape(result.shape)
    return result


def region(stack, r):
    x1, y1, x2, y2 = r
    return stack[:, y1:y2, x1:x2].mean(axis=(1, 2))


def measure(photo, render, treatment, overall, details):
    white = region(photo, WHITE)
    target = region(render, WHITE)
    a = photo / white[:, None, None]
    b = render / target[:, None, None]
    valid = np.zeros(a.shape[1:], bool)
    valid[41:469, 40:472] = True
    valid[49:80, 197:317] = False  # exclude the physical light source and its edge
    ap = np.stack([region(a, p) for p in PATCHES.values()], axis=1)
    bp = np.stack([region(b, p) for p in PATCHES.values()], axis=1)
    for i, nm in enumerate(BANDS):
        x = a[i, valid]
        y = b[i, valid]
        difference = np.abs(y - x)
        rms = (difference**2).mean() ** 0.5
        relative = rms / np.mean(x**2) ** 0.5
        corr = np.corrcoef(x, y)[0, 1]
        patch_error = np.abs(ap[i] - bp[i])
        overall.append(
            [
                treatment,
                nm,
                int(valid.sum()),
                white[i],
                target[i],
                rms,
                relative,
                np.mean(difference),
                np.quantile(difference, 0.95),
                corr,
                np.mean(patch_error),
            ]
        )
        for j, name in enumerate(PATCHES):
            details.append([treatment, nm, name, ap[i, j], bp[i, j], bp[i, j] - ap[i, j]])
        print(
            f"{treatment} {nm}: normalized RMSE {rms:.4f}  relative L2 {relative:.4f}  "
            f"correlation {corr:.4f}  patch MAE {patch_error.mean():.4f}"
        )


def store(path, fields, records):
    with path.open("w", newline="") as out:
        w = csv.writer(out, lineterminator="\n")
        w.writerow(fields.split())
        for row in records:
            w.writerow([f"{v:.8f}" if isinstance(v, (float, np.floating)) else v for v in row])


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("measurements", type=Path)
    ap.add_argument("mirror", type=Path)
    ap.add_argument("matte", type=Path)
    ap.add_argument("output", type=Path)
    ap.add_argument("--paint", type=Path, help="Additional uncalibrated dielectric control")
    args = ap.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    measured = readings(args.measurements)
    weight = sensitivity(args.measurements)
    overall, details = [], []
    treatments = [("mirror", args.mirror), ("matte", args.matte)]
    if args.paint is not None:
        treatments.append(("paint", args.paint))
    for name, location in treatments:
        if (location / "Exposure.csv").read_text().split(",")[0] != name:
            raise ValueError("Check synthetic frame order")
        measure(measured, synthetic(location, weight), name, overall, details)
    store(
        args.output / "CCD.csv",
        "block filterNM pixels whiteCCD whiteCG rmse relativeL2 mae p95 correlation patchMAE",
        overall,
    )
    store(args.output / "Regions.csv", "block filterNM region relativeCCD relativeCG error", details)


if __name__ == "__main__":
    main()
