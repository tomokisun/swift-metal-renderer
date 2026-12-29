"""Check each encoded frame, presentation time and transfer back to display RGB."""

import argparse
import csv
import hashlib
import json
import math
import statistics
import subprocess
import tempfile
from fractions import Fraction
from pathlib import Path

from verify_frames import structure


def probe(path, count, fps, size):
    tracks = json.loads(
        subprocess.check_output(["ffprobe", "-v", "error", "-show_streams", "-of", "json", str(path)])
    )["streams"]
    if len(tracks) != 1 or tracks[0]["codec_type"] != "video":
        raise ValueError(f"Expected one silent video stream in {path.name}")
    video = tracks[0]
    if (int(video["nb_frames"]), Fraction(video["avg_frame_rate"])) != (count, fps):
        raise ValueError("Frame count or rate changed")
    if (video["width"], video["height"]) != size or abs(float(video["duration"]) - count / fps) > 0.0001:
        raise ValueError("Unexpected geometry or duration")
    if [video.get(n) for n in ("color_range", "color_primaries", "color_space", "color_transfer")] != [
        "tv"
    ] + ["bt709"] * 3:
        raise ValueError("Unexpected color signaling")
    if path.suffix == ".mov":
        if video["codec_tag_string"] != "ap4h" or video["profile"] != "4444":
            raise ValueError("Expected ProRes 4444")
    elif video["codec_name"] != "h264" or video["pix_fmt"] != "yuv420p":
        raise ValueError("Expected H.264 4:2:0")
    frames = json.loads(
        subprocess.check_output(
            [
                "ffprobe",
                "-v",
                "error",
                "-select_streams",
                "v:0",
                "-show_entries",
                "frame=best_effort_timestamp_time",
                "-of",
                "json",
                str(path),
            ]
        )
    )["frames"]
    if len(frames) != count:
        raise ValueError("Incorrect number of decoded frames")
    for i, f in enumerate(frames):
        if abs(float(f["best_effort_timestamp_time"]) - i / fps) > 0.00001:
            raise ValueError(f"Time discontinuity at frame {i}")


def parse(source, key):
    result = []
    for line in source.read_text().splitlines():
        fields = dict(entry.split(":", 1) for entry in line.split() if ":" in entry)
        if int(fields["n"]) != len(result) + 1:
            raise ValueError("Inconsistent statistics")
        result.append(float(fields[key]))
    return result


def compare(folder, movie, fps, count, resize):
    before = f"scale={resize}:-2:flags=lanczos+accurate_rnd," if resize else ""
    filters = (
        f"[0:v]{before}format=gbrp,split[ref1][ref2];"
        "[1:v]colorspace=iall=bt709:irange=tv:all=bt709:trc=srgb:range=tv:format=yuv444p12,"
        "scale=in_color_matrix=bt709:in_range=tv:out_range=pc:flags=bicubic+accurate_rnd+full_chroma_int,"
        "format=gbrp,split[a][b];"
        "[a][ref1]psnr=stats_file=psnr.txt:shortest=1:repeatlast=0[o1];"
        "[b][ref2]ssim=stats_file=ssim.txt:shortest=1:repeatlast=0[o2]"
    )
    with tempfile.TemporaryDirectory() as tmp:
        subprocess.run(
            [
                "ffmpeg",
                "-nostdin",
                "-v",
                "error",
                "-xerror",
                "-framerate",
                str(fps),
                "-start_number",
                "0",
                "-i",
                str(folder / "frame-%04d.png"),
                "-i",
                str(movie),
                "-filter_complex_threads",
                "4",
                "-filter_complex",
                filters,
                "-map",
                "[o1]",
                "-map",
                "[o2]",
                "-f",
                "null",
                "-",
            ],
            cwd=tmp,
            check=True,
        )
        psnr = parse(Path(tmp) / "psnr.txt", "psnr_avg")
        ssim = parse(Path(tmp) / "ssim.txt", "All")
    if len(psnr) != count or len(ssim) != count:
        raise ValueError("Missing measurements")
    if any(math.isnan(p) for p in psnr) or not all(map(math.isfinite, ssim)):
        raise ValueError("Invalid frame measurements")
    return psnr, ssim


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("frames", type=Path)
    parser.add_argument("movie", type=Path)
    parser.add_argument("report", type=Path)
    parser.add_argument("--width", type=int, help="Only for a downsampled viewing copy")
    args = parser.parse_args()
    folder, movie = args.frames.resolve(), args.movie.resolve()
    images, _, spec = structure(folder)
    width, height = spec["width"], spec["height"]
    if args.width is not None:
        if not 2 <= args.width <= width or args.width % 2:
            raise ValueError("Output width must be even and at most that of the frames")
        height = 2 * round(height * args.width / (2 * width))
        width = args.width
    fps, count = spec["fps"], len(images)
    probe(movie, count, fps, (width, height))
    p, s = compare(folder, movie, fps, count, args.width)
    args.report.mkdir(parents=True, exist_ok=True)
    with (args.report / (movie.stem + ".csv")).open("w", newline="") as fp:
        w = csv.writer(fp, lineterminator="\n")
        w.writerow(["frame", "psnrRGB", "ssimRGB"])
        for i in range(count):
            w.writerow([i, p[i], s[i]])
    mean = statistics.mean(10 ** (-db / 10) for db in p)
    with movie.open("rb") as f:
        fingerprint = hashlib.file_digest(f, "sha256").hexdigest()
    final = {
        "file": movie.name,
        "sha256": fingerprint,
        "width": width,
        "height": height,
        "fps": fps,
        "frames": count,
        "duration": count / fps,
        "bytes": movie.stat().st_size,
        "audio": False,
        "psnrRGB": round(-10 * math.log10(mean), 3) if mean > 0 else None,
        "ssimRGB": round(statistics.mean(s), 6),
        "lowestPSNR": min(p),
        "lowestSSIM": min(s),
    }
    (args.report / (movie.stem + ".json")).write_text(json.dumps(final, indent=2) + "\n")
    print(f"{movie.name} {count} frames {count / fps:.3f}s {final['psnrRGB']} dB, SSIM {final['ssimRGB']}")


if __name__ == "__main__":
    main()
