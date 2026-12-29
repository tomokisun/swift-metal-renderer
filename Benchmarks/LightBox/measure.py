"""Measure linear radiance. Do not rescale, align, tonemap or clip either renderer."""
from pathlib import Path
import numpy as np
import sys

def load(path):
    with path.open("rb") as f:
        assert f.readline().strip() == b"PF"
        width,height = map(int,f.readline().split())
        assert float(f.readline()) == -1
        values = np.fromfile(f,dtype="<f4").reshape(height,width,3)
        assert np.isfinite(values).all()
        return values[::-1].astype(np.float64)

if __name__ == "__main__":
    folder = Path(sys.argv[1]) if len(sys.argv)>1 else Path(".build/lightbox")
    reference = load(folder/("cycles-%s.pfm" % (sys.argv[2] if len(sys.argv)>2 else "4096")))
    print("Reference RGB", reference.mean(axis=(0,1)))
    print("Image                             MAE      RMSE      relL2    p95(|error|)  mean RGB")
    for path in sorted(folder.glob("*.pfm")):
        values = load(path)
        err = values - reference
        mae = np.abs(err).mean()
        mse = (err**2).mean()
        rel = np.sqrt(mse/(reference**2).mean())
        percentile = np.percentile(np.abs(err),95)
        print(f"{path.stem:28} {mae:9.6f} {np.sqrt(mse):9.6f} {rel:9.6f}   {percentile:9.6f}    {values.mean(axis=(0,1))}")
