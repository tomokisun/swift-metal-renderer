#!/bin/bash
# Deliver only frames rendered by Argent. No sound, frame interpolation or
# synthetic motion. Convert the sRGB transfer curve before tagging Rec.709.
set -euo pipefail
folder="${1:?Frame directory}"
movie="${2:?Output .mp4 or .mov}"
width="${3:-}"
tools="$(cd "$(dirname "$0")" && pwd)"
read -r count x y fps < <(python3 "$tools/verify_frames.py" "$folder")
if [[ -n "$width" && ( ! "$width" =~ ^[0-9]+$ || "$width" -gt "$x" || "$width" -lt 2 ) ]]; then
    echo "Provide an even width no larger than the source." >&2
    exit 1
fi
width="${width:-$x}"
if (( width%2 != 0 )); then
    echo "The width must be even." >&2
    exit 1
fi
filter="scale=w=$width:h=-2:out_color_matrix=bt709:out_range=tv:flags=lanczos+accurate_rnd+full_chroma_int,format=yuv444p12le"
filter+=",colorspace=iall=bt709:itrc=srgb:irange=tv:all=bt709:range=tv:format=yuv444p10"
case "$movie" in
    *.mp4)
        filter+=",format=yuv420p"
        codec=(-c:v libx264 -preset slow -crf 14 -g 48 -movflags +faststart+write_colr)
        ;;
    *.mov)
        codec=(-c:v prores_ks -profile:v 4 -alpha_bits 0 -pix_fmt yuv444p10le -movflags +write_colr)
        ;;
    *)
        echo "Use .mp4 for H.264 or .mov for ProRes 4444." >&2
        exit 1
        ;;
esac
if [[ -e "$movie" ]]; then echo "Output exists: $movie" >&2; exit 1; fi
part="$movie.part.${movie##*.}"
ffmpeg -nostdin -hide_banner -loglevel error -xerror -n -framerate "$fps" -start_number 0 \
    -i "$folder/frame-%04d.png" -frames:v "$count" -an -vf "$filter" \
    -color_primaries bt709 -color_trc bt709 -colorspace bt709 "${codec[@]}" "$part"
actual="$(ffprobe -v error -select_streams v:0 -show_entries stream=nb_frames -of csv=p=0 "$part")"
[[ "$actual" = "$count" ]]
ffmpeg -nostdin -v error -xerror -i "$part" -f null -
mv -n "$part" "$movie"
