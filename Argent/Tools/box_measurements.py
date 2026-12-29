"""Prepare the independent calibration bench. No photographic pixels are read here."""

import argparse
import hashlib
import re
import subprocess
import tempfile
from pathlib import Path

import numpy as np
from scipy.io import loadmat

# Public scientific data from https://bowers.cornell.edu/computer-graphics/data
ARCHIVE = "https://web.archive.org/web/"
BOX = "www.graphics.cornell.edu/online/box/"
SPECTRA = "www.graphics.cornell.edu/online/measurements/"
FILES = {
    "cie.csv": (
        "https://files.cie.co.at/Publications-datasets/CIE_xyz_1931_2deg.csv",
        "fa663e3535a7e0763a745993a1f0a192eb0275ac46ad2d1befd7626841e713c1",
    ),
    "measured.html": (
        "20240128054929id_/https://" + BOX + "data.html",
        "260e474b14d52b51f0697f5a34057e7a876747d4d862c9dc56ea50d012c8095d",
    ),
    "boxsource.mat": (
        "20230523123315id_/http://" + SPECTRA + "source-spectra/boxsource.mat",
        "d48989001fab14903cc174807a70dc678b86573f0833bc48c8ecfedb86619a1e",
    ),
    "filters.mat": (
        "20250119221505id_/https://" + SPECTRA + "filter-spectra/filters.mat",
        "dd03d7042cbc5c76d172ccf4f30273b73c4c11a7a9cde9ea9a5dcb4c0290861b",
    ),
    "lens.mat": (
        "20250119225527id_/https://" + SPECTRA + "filter-spectra/lens.mat",
        "f3dbed079b516ce4c14911f2e69212fdd77ae074f9f1cdf066bf5cff798e82f0",
    ),
    "camera.mat": (
        "20170614000426id_/http://" + SPECTRA + "sensors/camera.mat",
        "0eff3b97c930e187d2ee3cf601bea709e48802f4760cdfa6e3a17607d18753bd",
    ),
    "calibrated.zip": (
        "20230512133426id_/https://" + BOX + "box_tiff.zip",
        "a5b440d692bbc4d215fbf6c793e01eb0c2a40ecd63fef9b8b862a85a05d33b9f",
    ),
}


def checked(folder, name, fetch=False):
    path = folder / name
    source, expected = FILES[name]
    url = source if source.startswith("https://") else ARCHIVE + source
    if fetch and not path.exists():
        with tempfile.TemporaryDirectory(dir=folder) as scratch:
            new = Path(scratch) / name
            subprocess.run(
                [
                    "curl",
                    "--proto",
                    "=https",
                    "--retry",
                    "2",
                    "--max-time",
                    "900",
                    "-fLsS",
                    url,
                    "-o",
                    str(new),
                ],
                check=True,
            )
            if hashlib.sha256(new.read_bytes()).hexdigest() != expected:
                raise ValueError(f"Data changed in archive: {name}")
            new.replace(path)
    if hashlib.sha256(path.read_bytes()).hexdigest() != expected:
        raise ValueError(f"Data changed: {name}")
    return path


def prepare(folder, fetch=False):
    html = checked(folder, "measured.html", fetch).read_text(encoding="latin-1")
    rows = re.findall(
        r"<tr><td>([0-9]{3})</td><td>([.0-9]+)</td><td>([.0-9]+)</td><td>([.0-9]+)</td></tr>", html
    )
    data = np.asarray(rows, np.float64)
    assert data.shape == (76, 4) and np.array_equal(data[:, 0], np.arange(400, 701, 4))
    lamp = loadmat(checked(folder, "boxsource.mat", fetch))
    light = np.interp(data[:, 0], lamp["wavelen"].ravel(), lamp["source"].ravel())
    with (folder / "TestLamp.csv").open("w") as out:
        out.write("nm,white,green,red,source\n")
        for (wave, w, g, r), strength in zip(rows, light):
            out.write(f"{wave},{w},{g},{r},{strength:.8f}\n")


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("directory", type=Path)
    p.add_argument("--fetch", action="store_true", help="Access archived Cornell measurements")
    p.add_argument(
        "--references", action="store_true", help="Also check/download the separate CCD references"
    )
    p.add_argument(
        "--cie", action="store_true", help="Check the CIE 1931 color-matching table for printing"
    )
    a = p.parse_args()
    a.directory.mkdir(exist_ok=True, parents=True)
    prepare(a.directory, a.fetch)
    if a.references:
        for name in ("camera.mat", "filters.mat", "lens.mat", "calibrated.zip"):
            checked(a.directory, name, a.fetch)
    if a.cie:
        checked(a.directory, "cie.csv", a.fetch)


if __name__ == "__main__":
    main()
